#!/bin/bash
# Real resolver and lifecycle guards against a synthetic USB tree. No physical I/O.
set -eu
cd "$(dirname "$0")/.."
. root/usr/libexec/mf289f-celllock/worker
. tests/usb-fixture.sh
run=$(mktemp -d)
trap 'rm -rf "$run"' EXIT
FW=BD_VDFDEMF289F1V1.0.0B05
sys=$run/sys board_file=$run/board_name journal=$run/state
echo zte,mf289f > "$board_file"
make_usb "$sys/devices/2-1" cdc-wdm3 cell3 6
make_mux cell3 data4
make_usb "$sys/devices/1-2" cdc-wdm0 wwan0 0
echo 1234 > "$sys/devices/1-2/idVendor"

eq() { [[ $1 == "$2" ]] || { echo "got '$1', expected '$2' at ${BASH_LINENO[0]}" >&2; exit 1; }; }
reject() { if "$@"; then echo "unexpected success at ${BASH_LINENO[0]}" >&2; exit 1; fi; }
blocked() { reason=''; reject discover; eq "$reason" "$1"; }
char_device() { [[ -d $sys/class/tty/${1##*/} || -d $sys/class/usbmisc/${1##*/} ]]; }
profile=mobile_WAN other=0 pin='' port_pin='' physical='' mock_node=/dev/cdc-wdm3 spare_node=/dev/cdc-wdm0
uci() {
    [[ $1 == -q ]]
    case "$2/$3" in
        'show/network')
            echo "network.home.proto='static'"
            echo "network.disabled.proto='qmi'"
            echo "network.wrong_type.proto='qmi'"
            echo "network.bad:name.proto='qmi'"
            [[ -z $profile ]] || echo "network.$profile.proto='qmi'"
            if (( other )); then echo "network.spare.proto='qmi'"; fi ;;
        get/network.wrong_type) echo device ;;
        get/network.disabled.disabled) echo 1 ;;
        get/network.*.disabled) return 1 ;;
        get/network.*.proto) echo qmi ;;
        get/network.*.devpath) echo "$physical" ;;
        get/network.spare.device) echo "$spare_node" ;;
        get/network.*.device) echo "$mock_node" ;;
        get/network.*) echo interface ;;
        get/mf289f_celllock.modem.interface) echo "$pin" ;;
        get/mf289f_celllock.modem.at_port) echo "$port_pin" ;;
        *) return 1 ;;
    esac
}
state_up=true fake_pending=false data_dev=data4 fake_proto=qmi
ubus() {
    [[ $* == "-t 3 call network.interface.$profile status" ]] || return 1
    printf '%s\n' "$state_up" "$fake_pending" "$fake_proto" "$data_dev"
}
jsonfilter() { printf '%s\n' "$2"; [[ -n $data_dev ]]; }
(
    # Exercise the real transport guard with a fake serial node. No writes
    # to the host lock directory, tty devices or router configuration.
    discover
    TTY=$run/ttyUSB7 at_lock=$run/at.lock
    touch "$TTY"
    timeout() {
        [[ $* == "-k 1 6 sms_tool -D -d $TTY at AT+ZCELLINFO?" ]] || return 42
        touch "$run/sent"
        printf '%s\r\n' "$answer"
        return "$exit_code"
    }
    probe() {
        local value rc=0
        value=$(at 'AT+ZCELLINFO?') || rc=$?
        eq "$rc/$value" "$1"
    }
    exit_code=0 answer=OK
    # Another process can ignore the advisory lock and use a symlink.
    ln -s "$TTY" "$run/alias"
    exec 4<"$run/alias"
    probe 75/
    [[ ! -e $run/sent ]]
    exec 4<&-
    probe 0/OK
    answer=$'AT+CGMR\r\nOK'
    probe 75/
    answer=$'+ZCELLINFO: 10000, 110, LTE B1, 100\r\n+ZCELLINFO: 10001, 111, LTE B1, 101\r\nOK'
    probe 75/
    answer='+ZCELLINFO: 10000, 110, LTE B1, 100'
    probe 2/
    exit_code=124
    probe 2/
    exit_code=1 answer='ERROR'
    probe 1/ERROR
    answer='+CME ERROR: 10'
    probe '1/+CME ERROR: 10'
)
echo "PASS  port ownership, debug result codes, competing echoes, duplicate and partial data"
(
    # Vendor "$" commands get the same echo and duplicate guards.
    discover
    TTY=$run/ttyUSB7 at_lock=$run/at.lock
    touch "$TTY"
    query='AT$QCRSRP?;$QCRSRQ?'
    timeout() {
        [[ $* == "-k 1 6 sms_tool -D -d $TTY at $query" ]] || return 42
        printf '%s\r\n' "$answer"
    }
    rsrp='$QCRSRP: 290,100,"-097.40"' rsrq='$QCRSRQ: 290,100,"-12.60"'
    answer="$query"$'\r\n'"$rsrp"$'\r\n\r\n'"$rsrq"$'\r\n\r\nOK'
    eq "$(at "$query" | grep -c QCRSR)" 3
    answer="$rsrp"$'\r\n'"$rsrp"$'\r\nOK'
    reject at "$query"
    eq "$(at "$query"; echo $?)" 75
    answer=$'AT$QCSQ\r\n'"$rsrp"$'\r\nOK'
    eq "$(at "$query"; echo $?)" 75
    answer=$'+ZCELLINFO: 10000, 110, LTE B1, 100\r\nOK'
    eq "$(at "$query"; echo $?)" 75
)
echo "PASS  neighbor queries reject foreign echoes, duplicate and unrelated records"

at() {
    echo "$TTY $1" >> "$run/probes"
    [[ $TTY == /dev/ttyUSB7 ]] || return 1
    case "$1" in
        AT+CGMR) echo "$FW" ;;
        'AT+ZCELLINFO?;+ZCAINFO?') printf '+ZCELLINFO: 10000, 110, LTE B1, 100\n+ZCAINFO: 110,1,42,100,20.0\nOK\n' ;;
        *) return 1 ;;
    esac
}
sync() { :; }
clock
ping() { echo "$2" >> "$run/pings"; }
legacy_active() { return 1; }

for profile in wan wwan LTE mobile_WAN; do
    discover
    eq "$iface/$netdev/$usb_id" "$profile/cell3/2-1:19d2:1432"
    eq "$QMI" /dev/cdc-wdm3
    eq "${ports[*]}" '/dev/ttyUSB7 /dev/ttyUSB8'
    identify
    same_binding
    same_usb
    eq "$TTY/$firmware" "/dev/ttyUSB7/$FW"
    reachable
    eq "$(rx_bytes)" 4096
    eq "$l3" data4
done
eq "$(sort -u "$run/pings")" data4
eq "$(sort -u "$run/probes")" $'/dev/ttyUSB7 AT+CGMR\n/dev/ttyUSB7 AT+ZCELLINFO?;+ZCAINFO?'
data_dev=cell3
reachable
eq "$(rx_bytes)" 1024
eq "$(tail -1 "$run/pings")" cell3
data_dev=wwan0
reject reachable
eq "$reason/$l3" wrong_link/
eq "$(wc -l < "$run/pings")" 5
data_dev=data4
echo "PASS  arbitrary QMI names and device numbers, AT association, direct and stacked data paths"

(
    # A perfectly valid firmware revision does not prove that the port can
    # read a serving cell. Ignore an unrelated modem and honor explicit pins.
    at() {
        echo "$TTY $1" >> "$run/ports"
        case "$1" in
            AT+CGMR) printf 'AT+CGMR\n%s\nOK\n' "$FW" ;;
            'AT+ZCELLINFO?;+ZCAINFO?')
                if [[ $TTY == /dev/ttyUSB8 ]]; then
                    printf '%s\n+ZCELLINFO: 10000, 110, LTE B1, 100\n+ZCAINFO: 110,1,42,100,20.0\nOK\n' "$1"
                else echo ERROR; return 1; fi ;;
            'AT+ZCELLINFO?') echo ERROR; return 1 ;;
            *) return 1 ;;
        esac
    }
    discover
    identify /dev/ttyUSB7
    eq "$TTY/$cell_status/$serving" /dev/ttyUSB8/ok/016e006400
    eq "$(carriers "$ca_raw" "$serving")" '{"earfcn":100,"pci":110,"band":1,"mhz":20.0}'
    : > "$run/ports"
    identify /dev/ttyUSB8
    eq "$(wc -l < "$run/ports")" 2
    port_pin=/dev/ttyUSB7
    discover
    : > "$run/ports"
    identify /dev/ttyUSB8
    eq "$TTY/$cell_status/$serving/$ca_raw" /dev/ttyUSB7/error//
    reject grep -q ttyUSB8 "$run/ports"
    at() { return 75; }
    reject identify
    eq "$reason" at_busy
    at() { return 2; }
    reject identify
    eq "$reason" at_timeout
    at() { [[ $1 == AT+CGMR ]] && { echo "$FW"; return 0; }; return 75; }
    reject identify
    eq "$reason" at_busy
)
(
    # No AT or NAS reads while the other cell lock service owns the modem.
    legacy_active() { :; }
    at() { touch "$run/overlap"; }
    read_nas_pair() { touch "$run/overlap"; }
    reject snapshot
    eq "$reason" legacy
    [[ ! -e $run/overlap ]]
)
echo "PASS  verified cell port, pinned offline fallback, busy port, timeout and early legacy guard"

(
    # No real network I/O. Both protocols must follow QMAP and ignore
    # default routes, proxies, DNS names and untrusted command options.
    ping() {
        [[ $1 == -I && $2 == data4 ]] || return 1
        echo "$7" >> "$run/icmp"
        [[ $7 == "$pong" ]]
    }
    curl() {
        echo "$*" >> "$run/tcp"
        [[ $1 == -q && $2 == --interface && $3 == 'if!data4' &&
           $4 == --noproxy && $5 == '*' && ${!#} == "$connected" ]] || return 1
        echo 192.0.2.1
        return 35
    }
    pong=2606:4700:4700::1111 connected=''
    reachable
    [[ ! -e $run/tcp ]]
    pong='' connected='https://1.1.1.1/'
    reachable
    connected='https://[2606:4700:4700::1111]/'
    reachable
    connected=''
    reject reachable
    uci() { [[ $* == '-q get mf289f_celllock.modem.probe' ]] && echo "$config"; }
    for ip in 1.1.1.1 192.0.2.255 2606:4700:4700::1111 ::1 2001:db8:: 1:2:3:4:5:6:7:8; do
        valid_probe_target "$ip"
    done
    for ip in host.example 1.2.3.777 1.2.3.04 -I fe::2::1 ab:cd 1:2:3:4::5:6:7:8; do
        reject valid_probe_target "$ip"
    done
    config='--help host.example'
    load_probe_targets
    eq "${probe_targets[0]}" 1.1.1.1
    config='2001:db8::1 192.0.2.5'
    load_probe_targets
    eq "${probe_targets[*]}" "$config"
    connected='https://[2001:db8::1]/'
    reachable
    config='192.0.2.5'
    load_probe_targets
    reject reachable
    pong=192.0.2.5
    reachable
    data_dev=wwan0
    reject reachable
)
echo "PASS  IPv6 and TCP fallback on the LTE link, configurable numeric targets and total loss"

(
    profile=''
    blocked no_qmi
    profile=wan mock_node=/dev/cdc-wdm42
    blocked no_control
    mock_node=/dev/cdc-wdm0
    blocked wrong_modem
    physical=$sys/devices/2-1
    discover
    eq "$QMI" /dev/cdc-wdm3
    physical=$sys/devices/2-1/2-1:1.3
    discover
    eq "$QMI" /dev/cdc-wdm3
    physical=$sys/devices/missing
    blocked no_control
)
(
    other=1
    discover
    eq "$iface" mobile_WAN
    echo 19d2 > "$sys/devices/1-2/idVendor"
    blocked multiple_qmi
    eq "${interfaces[*]}" 'mobile_WAN spare'
    eq "$QMI$TTY" ''
    pin=mobile_WAN
    discover
    identify
    eq "${#peers[@]}" 0
    spare_node=$mock_node
    # A new profile can appear between a snapshot and a write. The
    # discovered list inside same_binding must be checked before returning.
    reject same_binding
    ubus() { printf '%s\n' true false qmi data4; }
    reject same_binding
    reject same_binding network
    ubus() { printf '%s\n' false true qmi; }
    reject same_binding
    ubus() { printf '%s\n' false false qmi; }
    same_binding
    ubus() { return 1; }
    discover
    eq "${peers[*]}" spare
    reject network_status
    eq "$reason" shared_modem
    ubus() { printf '%s\n' true false qmi data4; }
    reject network_status
    eq "$reason" shared_modem
    port_pin=/dev/ttyUSB1
    blocked missing_port
    reject save_selection spare /dev/ttyUSB7
    port_pin='' pin=gone
    blocked missing_interface
    pin='bad"selection'
    blocked invalid_selection
    [[ $(device_json) != *bad* ]]
)
(
    at() { [[ $TTY == /dev/ttyUSB8 ]] && echo "$FW"; }
    discover
    identify
    eq "$TTY" /dev/ttyUSB8
    discover
    at() { echo "$FW"; }
    identify /dev/ttyUSB8
    eq "$TTY" /dev/ttyUSB8
    at() { [[ $TTY == /dev/ttyUSB8 ]] && echo "$FW"; }
    port_pin=/dev/ttyUSB7
    discover
    reject identify
    eq "$reason" unidentified
)
echo 1234 > "$sys/devices/1-2/idVendor"
echo other > "$board_file"
blocked unsupported
echo zte,mf289f > "$board_file"
echo 'DIAG' > "$sys/devices/2-1/2-1:1.1/interface"
discover
eq "${ports[*]}" /dev/ttyUSB8
reject identify
eq "$reason" unidentified
echo 'GPS' > "$sys/devices/2-1/2-1:1.2/interface"
blocked no_at
rm "$sys/devices/2-1/2-1:1."{1,2}/interface
echo abcd > "$sys/devices/2-1/idProduct"
(
    at() { echo OTHER_12; }
    discover
    reject identify
    eq "$reason" wrong_modem
)
discover
identify
echo 1432 > "$sys/devices/2-1/idProduct"
(
    at() { echo BD_MF286D_B01; }
    discover
    reject identify
    eq "$reason" wrong_modem
)
echo "PASS  missing device, devpath, wrong hardware, ambiguous QMI, invalid overrides and diagnostic ports"

discover
identify
echo 5 > "$sys/devices/2-1/devnum"
reject same_binding
reject same_usb
echo 4 > "$sys/devices/2-1/devnum"
same_binding
save_record managed 00 0122016400 0
owner_usb=''
load_record
eq "$owner_usb" 2-1:19d2:1432
echo 19d2 > "$sys/devices/1-2/idVendor"
mock_node=/dev/cdc-wdm0
blocked modem_changed
mock_node=/dev/cdc-wdm3
discover
identify
save_record idle 00 00 0
echo "PASS  USB re-enumeration invalidates stale requests, recovery stays on the original port"

(
    read_nas_pair() { echo '00 c100088820000000'; }
    snapshot
    publish
    profile=another
    printf 'test %s 100 290 0\n' "$generation" > "$run/request"
    process_request
    eq "$notice/$kind" stale/idle
)
(
    fake_pending=true
    uqmi() { touch "$run/unsafe"; }
    reject nas_pair
    reject nas d700
    reject snapshot
    eq "$reason" network_pending
    fake_pending=false fake_proto=dhcp
    reject snapshot
    eq "$reason" network_unavailable
    ubus() { echo false; }
    reject snapshot
    eq "$reason" network_unavailable
    ubus() { return 1; }
    reject snapshot
    eq "$reason" network_unavailable
    [[ ! -e $run/unsafe ]]
)
echo "PASS  stale action, unknown interface status, no QMI during negotiation"

# Exercise the netifd cancellation and actual rollback path on a stuck trial.
# Files stand in for shared state across the real lock and radio subshells.
(
    journal=$run/recovery
    lock_operations() { :; }
    lock_modem() { same_binding && network_status; }
    clock() { :; }
    sleep() { :; }
    radio() { [[ -e $run/down ]]; }
    wait_camp() { :; }
    ubus() {
        [[ $* == "-t 3 call network.interface.$profile status" ]] || return 1
        if [[ -e $run/down ]]; then printf '%s\n' false false qmi
        else printf '%s\n' "$state_up" "$fake_pending" qmi data4; fi
    }
    timeout() {
        [[ $5 == mobile_WAN ]] || exit 1
        echo "$4 $5" >> "$run/setup"
        case "$4" in
            ifdown) touch "$run/down" ;;
            ifup) rm -f "$run/down" ;;
            *) return 1 ;;
        esac
    }
    nas() {
        [[ -e $run/down ]] || { touch "$run/unsafe"; return 1; }
        case $1 in
            d700) cat "$run/cell" ;;
            af00) echo "$2" > "$run/cell" ;;
            *) return 1 ;;
        esac
    }
    read_nas_pair() { nas d700; }
    discover
    identify
    now=1000 phase=connecting deadline=1075 setup_timeout=1075
    trial_device=$(binding '')
    save_record trial 00 0122016400 0
    echo "$target" > "$run/cell"
    state_up=false fake_pending=true
    tick() { snapshot || :; evaluate; }
    now=1074
    tick
    eq "$phase" connecting
    [[ ! -e $run/setup && ! -e $run/unsafe ]]
    (
        # Refuse a different profile or USB instance, an up link, a second
        # modem manager or a profile added since discovery.
        now=1075
        ( profile=other; tick; eq "$phase" recovery )
        ( trial_device=old; tick; eq "$phase" recovery )
        ( state_up=true; tick; eq "$phase" recovery )
        ( legacy_active() { :; }; tick; eq "$phase" recovery )
        ( pin=$profile other=1 spare_node=$mock_node; reject cancel_setup )
        [[ ! -e $run/setup && ! -e $run/unsafe ]]
    )
    (
        # Stuck teardown never permits NAS and is rate limited.
        timeout() { echo "$4" >> "$run/stuck"; }
        now=1075; tick
        eq "$kind/$phase" trial/recovery
        now=1095; tick
        eq "$(cat "$run/stuck")" $'ifdown\nifup'
        [[ ! -e $run/unsafe ]]
    )
    (
        # A failed modem read after cancellation still restores the interface.
        read_nas_pair() { return 1; }
        now=1075; tick
        eq "$phase/$reason" recovery/unreadable
        eq "$(cat "$run/setup")" $'ifdown mobile_WAN\nifup mobile_WAN'
        [[ ! -e $run/down ]]
        rm "$run/setup"
    )
    (
        phase=starting now=1100
        load_record
        tick
        eq "$trial_iface/$setup_timeout" mobile_WAN/1175
        now=1174; tick
        [[ ! -e $run/setup ]]
    )
    now=1075; tick
    eq "$kind/$phase/$(cat "$run/cell")" idle/ready/00
    eq "$(cat "$run/setup")" $'ifdown mobile_WAN\nifup mobile_WAN'
    [[ ! -e $run/down && ! -e $run/unsafe && ! -e $journal ]]
)
echo "PASS  bounded setup cancellation, peer and USB guards, restart grace and guarded rollback"

# Only return the allocated NAS ID, even on a failed exchange.
(
    uqmi() { echo "$*" >> "$run/ids"; echo 13; }
    nas_raw_on_cid() { return 1; }
    reject nas_pair
    eq "$(wc -l < "$run/ids")" 2
    grep -q 'nas,13 --release-client-id nas' "$run/ids"
)

# No radio or lock change if netifd never finishes going down.
lock_modem() { same_binding && network_status; }
nas() { echo "$1" >> "$run/nas"; echo 0122016400; }
timeout() {
    echo "$4 $5" >> "$run/cycle"
    [[ $4 != ifdown ]] || fake_pending=true
}
sleep() { :; }
radio() { touch "$run/radio"; }
reject change_cell 0122016400 00
eq "$(cat "$run/cycle")" $'ifdown mobile_WAN\nifup mobile_WAN'
eq "$(cat "$run/nas")" d700
[[ ! -e $run/radio ]]
echo "PASS  teardown timeout restores only the selected interface without changing the radio"

timeout() {
    echo "$4 $5" >> "$run/refresh"
    [[ $4 != ifdown ]] || state_up=false
}
radio() { echo "$1" >> "$run/radio"; }
wait_camp() { :; }
reconnect_lte 0122016400
eq "$(cat "$run/refresh")" $'ifdown mobile_WAN\nifup mobile_WAN'
eq "$(cat "$run/radio")" $'4\n1'
eq "$(cat "$run/nas")" $'d700\nd700'
echo "PASS  manual reconnect targets the selected interface and preserves the lock"
