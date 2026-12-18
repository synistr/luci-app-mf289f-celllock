#!/bin/bash
# Real resolver and lifecycle guards against a synthetic USB tree. No physical I/O.
set -eu
cd "$(dirname "$0")/.."
. root/usr/libexec/mf289f-celllock/worker
. tests/usb-fixture.sh
run=$(mktemp -d)
trap 'rm -rf "$run"' EXIT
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
at() {
    echo "$TTY $1" >> "$run/probes"
    [[ $TTY == /dev/ttyUSB7 && $1 == 'AT+CGMR' ]] && echo "$FW"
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
eq "$(sort -u "$run/probes")" "/dev/ttyUSB7 AT+CGMR"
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
