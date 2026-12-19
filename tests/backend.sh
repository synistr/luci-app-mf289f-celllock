#!/bin/bash
# Host-side tests. No modem, network requests or root permissions required.
set -eu
cd "$(dirname "$0")/.."
# shellcheck source=root/usr/libexec/mf289f-celllock/worker
. root/usr/libexec/mf289f-celllock/worker
run=$(mktemp -d)
trap 'rm -rf "$run"' EXIT
journal=$run/journal

eq() { [[ $1 == "$2" ]] || { echo "got '$1', expected '$2' at ${BASH_LINENO[0]}" >&2; exit 1; }; }
reject() { if "$@"; then echo "unexpected success at ${BASH_LINENO[0]}" >&2; exit 1; fi; }

eq "$(encode 0 0)" 0100000000
eq "$(encode 65535 503)" 01f701ffff
reject encode 65536 0
reject encode 123 504
reject encode -1 1
reject encode 10.1 1
reject encode 100 03
reject encode '1+1' 2
reject valid_list 02c900220b
reject valid_list 01f8010000
eq "$(cell_json 01c900220b)" '{"earfcn":2850,"pci":201}'
eq "$(cell_json 00)" null
frame=011b00800307020100d7000f000204000000000010050001c900220b
eq "$(parse_reply "$frame" 07 d700)" 01c900220b
parse_reply 011300800307020100af00070002040000000000 07 af00
reject parse_reply "$frame" 08 d700
reject parse_reply "$frame" 07 af00
reject parse_reply "${frame%??}" 07 d700
reject parse_reply "${frame/100500/100600}" 07 d700
reject parse_reply "${frame/0204000000/0204000100}" 07 d700
reject serving_cell 'ERROR'
pcell=$(serving_cell '+ZCELLINFO: 10000, 210, Unknown Band, 9460')
eq "$pcell" 01d200f424
raw='+ZCAINFO: 210, 28, 1, 9460, 10.0; 110, 2, 1, 100, 20.0; 170, 1, 20, 6300, 10.0;'
eq "$(carriers "$raw" "$pcell")" '{"earfcn":9460,"pci":210,"band":28,"mhz":10.0},{"earfcn":100,"pci":110,"band":1,"mhz":20.0}'
eq "$(carriers "$raw" 01c900220b)" ''
echo "PASS  NAS frames, cell ranges, unknown band, CA states"

(
    # Capture the actual wire bytes in an ordinary file. Stub the response
    # only, so changes to the MF289F-specific NAS messages fail this test.
    QMI=$run/request-frame
    same_binding() { :; }
    same_usb() { :; }
    network_status() { :; }
    timeout() { echo "$response"; }
    hexdump() { cat; }
    frame_is() {
        local expected=$1
        shift
        : > "$QMI"
        nas_raw_on_cid 7 "$@" >/dev/null
        eq "$(od -An -tx1 -v "$QMI" | tr -d ' \n')" "$expected"
    }
    response=011300800307020100af00070002040000000000
    frame_is 011400000307000100af00080001050001c900220b af00 01c900220b
    frame_is 011000000307000100af00040001010000 af00 00
    response=$frame
    frame_is 010c00000307000100d7000000 d700
    response=0113008003070201003300070002040000000000
    frame_is 011b0000030700010033000f00150800c50008882000000017010000 3300 c500088820000000
    response=011e008003070201003400120002040000000000150800c100088820000000
    frame_is 010c0000030700010034000000 3400
)
echo "PASS  MF289F NAS cell lock, unlock, temporary band and readback bytes"

(
    at() { [[ $1 == 'AT+CGMR' ]] && printf '%s\n' "$reply"; }
    reply=$'AT+CGMR\n\n'"$FW"$'\nOK'
    eq "$(modem_firmware)" "$FW"
    reply='+CGMR: "OTHER_B06-1.0"'
    eq "$(modem_firmware)" OTHER_B06-1.0
    for reply in '' OK ERROR '+CME ERROR: 13' 'BAD"1' 'A1 B2' $'A1\nB2' $'A1\nERROR'; do
        reject modem_firmware
    done
    at() { echo "$FW"; return 1; }
    reject modem_firmware
)
echo "PASS  firmware query, echo, quoted revision, ambiguous and failed replies"

(
    TTY=/dev/ttyUSB7
    cell='+ZCELLINFO: 10000, 210, Unknown Band, 9460'
    reject serving_cell "$cell"$'\n'"$cell"
    reject serving_cell "unrelated $cell"
    at() {
        echo "$1" >> "$run/commands"
        case "$1" in
            'AT+ZCELLINFO?;+ZCAINFO?') echo ERROR; return 1 ;;
            'AT+ZCELLINFO?') printf '%s\n%s\nOK\n' "$1" "$cell" ;;
            'AT+ZCAINFO?') printf '%s\nOK\n' "$raw" ;;
        esac
    }
    sample_cell
    eq "$cell_status/$serving/$ca_raw" "ok/$pcell/$raw"
    sample_cell
    eq "$(wc -l < "$run/commands")" 5
    at() { printf 'AT+ZCELLINFO?\n\nOK\n'; }
    sample_cell
    eq "$cell_status/$serving/$ca_raw" empty//
    at() { printf '%s\n%s\nOK\n' "$cell" "$cell"; }
    sample_cell
    eq "$cell_status/$serving/$ca_raw" invalid//
    at() { echo "$cell"; return 2; }
    sample_cell
    eq "$cell_status/$serving/$ca_raw" timeout//
    at() { echo '+CME ERROR: 13'; return 1; }
    sample_cell
    eq "$cell_status/$serving/$ca_raw/$sim_status" error///failure
    at() { echo "$cell"; echo OK; }
    split_queries=()
    sample_cell
    eq "$cell_status/$serving/$ca_raw" "ok/$pcell/"
)
(
    at() {
        case "$1" in
            'AT+CPIN?')
                if [[ $pin == +CME* ]]; then echo "$pin"; return 1; fi
                printf '%s\n%s\nOK\n' "$1" "$pin" ;;
            'AT+CEREG?') printf '+CEREG: 2, %s,"abcd","00112233",7\nOK\n' "$reg" ;;
        esac
    }
    reg=1
    for pair in '10 missing' '11 pin' '12 puk' '13 failure' '14 busy' '15 failure'; do
        pin="+CME ERROR: ${pair% *}" sim_status=unknown
        diagnose_registration
        eq "$sim_status/$registration" "${pair#* }/unknown"
    done
    pin='+CME ERROR: SIM not inserted' sim_status=unknown
    diagnose_registration
    eq "$sim_status" missing
    for code in PIN PUK; do
        pin="+CPIN: SIM $code" sim_status=unknown
        diagnose_registration
        eq "$sim_status" "${code,,}"
    done
    pin='+CPIN: READY' sim_status=unknown
    for pair in '0 unregistered' '1 home' '2 searching' '3 denied' '4 unknown' '5 roaming' '8 emergency'; do
        reg=${pair% *} registration=unknown
        diagnose_registration
        eq "$sim_status/$registration" "ready/${pair#* }"
    done
)
echo "PASS  split fallback, incomplete and duplicate replies, CME errors, PIN/PUK and LTE registration"

(
    # Reply recorded on the B05 router while locked to B1 PCI 290 (4CA).
    rsrp_reply='$QCRSRP: 290,100,"-097.40",410,100,"-100.20",098,1801,"-099.30",431,9460,"-091.50"'
    rsrq_reply='$QCRSRQ: 290,100,"-12.60",410,100,"-16.90",098,1801,"-08.50",431,9460,"-08.60"'
    eq "$(signal_value '"-097.40"')" -97.40
    eq "$(signal_value '"-08.50"')" -8.50
    eq "$(signal_value '"000"')" 0
    eq "$(signal_value '-0.5')" -0.5
    for value in '"-1000"' '"--97"' '"-97.123"' '"97,1"' '' '"x"'; do reject signal_value "$value"; done
    eq "$(measurement_rows "$rsrp_reply" | head -n 3)" $'100 290 -97.40\n100 410 -100.20\n1801 98 -99.30'
    eq "$(measurement_rows '$QCRSRP: ')" ''
    for record in '$QCRSRP: 290,100' '$QCRSRP: 504,100,"-97"' '$QCRSRP: 290,65536,"-97"' \
        '$QCRSRP: 2900,100,"-97"' '$QCRSRP: 290,100,"-97",' '$QCRSRP: 2a,100,"-97"'; do
        reject measurement_rows "$record"
    done
    TTY=/dev/ttyUSB7
    at() {
        echo "$1" >> "$run/nearby"
        case "$1" in
            'AT$QCRSRP?;$QCRSRQ?')
                [[ $combined == ok ]] || { echo ERROR; return 1; }
                printf '%s\n%s\n\n%s\n\nOK\n' "$1" "$rsrp_reply" "$rsrq_reply" ;;
            'AT$QCRSRP?')
                [[ $single == ok ]] || { echo "$single"; return 1; }
                printf '%s\n%s\n\nOK\n' "$1" "$rsrp_reply" ;;
        esac
    }
    combined=ok single=ok
    sample_neighbors
    eq "$neighbors_json" '{"earfcn":100,"pci":290,"rsrp":-97.40,"rsrq":-12.60},{"earfcn":100,"pci":410,"rsrp":-100.20,"rsrq":-16.90},{"earfcn":1801,"pci":98,"rsrp":-99.30,"rsrq":-8.50},{"earfcn":9460,"pci":431,"rsrp":-91.50,"rsrq":-8.60}'
    # A damaged reply keeps the previous list for the caller to expire.
    rsrp_reply='$QCRSRP: 290,100'
    reject sample_neighbors
    eq "${neighbors_json:0:10}" '{"earfcn":'
    rsrp_reply='$QCRSRP: 290,100,"-097.40",290,100,"-097.40"'
    rsrq_reply='$QCRSRQ: 290,100'
    sample_neighbors
    eq "$neighbors_json" '{"earfcn":100,"pci":290,"rsrp":-97.40,"rsrq":null}'
    at() { printf '%s\nOK\n' "$1"; }
    sample_neighbors
    eq "$neighbors_json" ''
    # Firmware without the combined query falls back to RSRP, then stops asking.
    at() {
        echo "$1" >> "$run/nearby"
        case "$1" in
            'AT$QCRSRP?;$QCRSRQ?') echo ERROR; return 1 ;;
            'AT$QCRSRP?') [[ $single == ok ]] || { echo "$single"; return 1; }; printf '%s\n%s\nOK\n' "$1" "$rsrp_reply" ;;
        esac
    }
    : > "$run/nearby"
    sample_neighbors
    eq "$neighbors_json/${neighbor_queries[$TTY]}" '{"earfcn":100,"pci":290,"rsrp":-97.40,"rsrq":null}/rsrp'
    sample_neighbors
    eq "$(sort -u "$run/nearby")" $'AT$QCRSRP?\nAT$QCRSRP?;$QCRSRQ?'
    single='COMMAND NOT SUPPORT'
    sample_neighbors
    eq "$neighbors_json/${neighbor_queries[$TTY]}" /none
    : > "$run/nearby"
    sample_neighbors
    [[ ! -s $run/nearby ]]
    # A busy port or timeout never changes the query mode.
    neighbor_queries=() single=ok
    at() { return 75; }
    reject sample_neighbors
    at() { return 2; }
    reject sample_neighbors
    eq "${neighbor_queries[$TTY]:-combined}" combined
)
echo "PASS  neighbor RSRP/RSRQ lists, zero padding, damaged and duplicate rows, fallback without Qualcomm queries"

(
    usb_id=2-1:19d2:1432
    for firmware in BD_VDFDEMF289F1V1.0.0B05 BD_DNAFIMF289F1V1.0.0B11; do tested_revision; firmware_allowed; done
    firmware=BD_DNAFIMF289F1V1.0.0B10 allowed_fw='' allowed_usb=''
    reject tested_revision
    reject firmware_allowed
    firmware=BD_DNAFIMF289F1V1.0.0B11 usb_id=2-1:19d2:1433
    reject tested_revision
    reject firmware_allowed
    allowed_fw=$firmware allowed_usb=$usb_id
    firmware_allowed
)
echo "PASS  tested Vodafone B05 and DNA B11 revisions, other revisions and USB layouts need an opt-in"

frame=011e008003070201003400120002040000000000150800c100088820000000
eq "$(parse_reply "$frame" 07 3400)" c100088820000000
reject parse_reply "${frame/150800/150700}" 07 3400
at() { echo '+ZNLOCKBAND: 20880800c1,2000000400380'; }
eq "$(saved_mask)" c100088820000000
eq "$(extra_mask c100088820000000:3)" c500088820000000
eq "$(extra_mask 0100000000000000:3)" 0500000000000000
reject extra_mask ffffffffffffffff:3
reject extra_mask 0000000000000000:3
eq "$(primary_band "$(encode 1200 201)")" 3
eq "$(primary_band "$(encode 1949 201)")" 3
reject primary_band "$(encode 1950 201)"
reject primary_band "$(encode 9920 201)"
eq "$(primary_band "$(encode 38249 201)")" 38
for band in 1 3 7 8 20 28 32 38; do
    original=0100000000000000
    [[ $band == 1 ]] && original=0400000000000000
    value=$(extra_mask "$original:$band")
    has_band "$value" "$band"
    reject extra_mask "$value:$band"
done
eq "$(extra_mask 0100000000000000:28)" 0100000800000000
eq "$(extra_mask 0100000000000000:38)" 0100000020000000
reject extra_mask 0100000000000000:2
reject extra_mask 0100000000000000:08
reject extra_mask '0100000000000000:1+2'
# Exercise the real read-before-write guard with a simulated modem.
(
    base=c100088820000000 policy=c100088820000000:3 target=01c900220b
    lock_modem() { :; }
    serving_cell() { echo "$target"; }
    link_up() { :; }
    reachable() { :; }
    tmp=$base
    nas() {
        case $1 in
            d700) echo "$target" ;;
            3400) echo "$tmp" ;;
            3300) tmp=$2; echo set >> "$run/written" ;;
        esac
    }
    write_mask "$base" c500088820000000
    reject write_mask "$base" ffffffffffffffff
    reachable() { return 1; }
    reject write_mask "$base" c500088820000000
    eq "$(wc -l < "$run/written")" 1
)
echo "PASS  saved and active band masks, B3 guard and readback"

# Simulated hardware. Keep the actual journal and decision logic.
now=1000 modem=00 linked=true pending_flag=false fail=0 writes=0 reconnects=0 valid=1 legacy=1
refresh_pause=0 sim_ca='' sim_rx='' ping_count=0
clock() { :; }
sync() { :; }
discover() { (( valid )) || { reason=unsupported; return 1; }; ports=(/dev/ttyUSB1); usb_id=2-1:19d2:1432; }
legacy_active() { (( legacy )); }
network_status() {
    pending_lte=$pending_flag
    [[ $pending_flag == false ]] || { reason=network_pending; return 1; }
    link=$linked
}
rx_bytes() { [[ -n $sim_rx ]] && echo "$sim_rx" || return 1; }
default=c100088820000000 plus=c500088820000000
nv=$default modem_mask=$default net=true awake=true allow_band=true mwrite=0 switches=0
reachable() { ping_count=$((ping_count+1)); [[ $net == true ]]; }
sim_fw=$FW
at() {
    if [[ $1 == 'AT+CGMR' ]]; then echo "$sim_fw"
    elif [[ $awake != true ]]; then return 2
    elif [[ $1 == 'AT+CPIN?' ]]; then echo "${sim_pin:-+CPIN: READY}"
    elif [[ $1 == 'AT+CEREG?' ]]; then echo "${sim_reg:-+CEREG: 0,0}"
    elif [[ $1 == AT+ZCELLINFO* && ${cell_error:-0} == 1 ]]; then echo ERROR; return 1
    elif [[ $1 == *'+ZCAINFO?' && -n $sim_ca ]]; then echo "$sim_ca"
    else echo OK; fi
}
serving_cell() { [[ -n ${camp-$modem} ]] && echo "${camp-$modem}"; }
saved_mask() { echo "$nv"; }
read_nas() { if [[ $1 == d700 ]]; then echo "$modem"; else echo "$modem_mask"; fi; }
read_nas_pair() {
    local cl mask
    cl=$(read_nas d700) || return 1
    mask=$(read_nas 3400) || mask=''
    printf '%s %s\n' "$cl" "$mask"
}
resume_lte() { switches=$((switches+1)); }
reconnect_lte() {
    eq "$modem" "$1"
    reconnects=$((reconnects+1))
    (( fail == 0 ))
}
write_mask() {
    eq "$modem_mask" "$1"
    [[ $allow_band == true ]] || return 1
    modem_mask=$2
    mwrite=$((mwrite+1))
}
change_cell() {
    eq "$modem" "$1"
    if [[ ${3:-} == emergency && ${healed:-0} == 1 ]]; then return 2; fi
    modem=$2
    writes=$((writes+1))
    (( fail == 0 ))
}
tick() { snapshot || :; evaluate; publish; }
act() {
    printf '%s %s %s %s %s\n' "$1" "$generation" "${2:-0}" "${3:-0}" "${4:-0}" > "$run/request"
    process_request
    publish
}
(
    sim_fw=TEST_B06
    tick
    eq "$reason" legacy
    act allow
    eq "$allowed_fw" ''
    legacy=0 valid=0
    tick
    act allow
    eq "$allowed_fw/$reason" /unsupported
    valid=1 sim_fw=ERROR
    tick
    act allow
    eq "$allowed_fw/$reason" /unidentified
    sim_fw=TEST_B06
    ( read_nas() { return 1; }; tick; act allow; eq "$allowed_fw/$reason" /unreadable )
    tick
    eq "$phase/$reason/$firmware" blocked/untested/TEST_B06
    act test 2850 201
    eq "$writes" 0
    key=$generation
    sim_fw=TEST_B07
    act allow
    eq "$allowed_fw/$notice" /stale
    [[ $key != "$generation" ]]
    tick
    act allow
    tick
    eq "$phase/$allowed_fw/$writes" ready/TEST_B07/0
    [[ ! -e $journal ]]
    act test 2850 201
    eq "$kind" trial
    allowed_fw='' phase=starting
    load_record
    tick
    eq "$phase/$allowed_fw/$modem" ready/TEST_B07/00
    act test 2850 201
    tick
    act confirm
    allowed_fw='' phase=starting
    load_record
    tick
    eq "$kind/$phase/$allowed_fw" managed/ready/TEST_B07
    sim_fw=TEST_B08
    tick
    act unlock
    eq "$reason/$modem" untested/01c900220b
    act allow
    allowed_fw='' phase=starting
    load_record
    tick
    eq "$phase/$allowed_fw" ready/TEST_B08
    act unlock
    eq "$kind/$modem" idle/00
    [[ ! -e $journal ]]
    # A different firmware during a pending rollback must be approved separately.
    tick
    act test 2850 201
    sim_fw=TEST_B09 allowed_fw='' phase=starting
    load_record
    tick
    eq "$phase/$reason/$modem" recovery/untested/01c900220b
    act allow
    tick
    eq "$kind/$phase/$modem" idle/ready/00
    [[ ! -e $journal ]]
    echo "managed 00 01c900220b 0 - - fw=ERROR" > "$journal"
    reject load_record
    rm "$journal"
)
echo "PASS  explicit firmware opt-in, stale version, trial recovery, managed restart and unlock"

tick
eq "$phase/$reason" blocked/legacy
act test 2850 201
eq "$writes" 0
legacy=0 valid=0
tick
eq "$phase/$reason" blocked/unsupported
valid=1
(
    journal=$run/sim-health
    tick
    camp=''
    act test 100 290
    eq "$notice/$writes" unavailable/0
    unset camp
    tick
    act test 100 290 3
    tick
    act confirm
    net=false cell_error=1 sim_pin='+CPIN: SIM PIN'
    tick
    now=$((now+200)); tick
    eq "$kind/$sim_status/$lost/$modem_mask" "managed/pin/0/$plus"
    sim_pin='+CPIN: READY' sim_reg='+CEREG: 0,2'
    tick
    eq "$registration/$cell_status/$lost/$nocamp" "searching/error/$now/0"
    now=$((now+90)); tick
    eq "$kind/$nocamp" managed/0
    now=$((now+90)); tick
    eq "$kind/$modem/$notice" idle/00/fallback
)
(
    journal=$run/unknown-cell
    tick
    act test 100 290
    tick
    act confirm
    net=false camp='' sim_reg='+CEREG: 0,5'
    tick
    now=$((now+90)); tick
    eq "$kind/$registration/$nocamp" managed/roaming/0
    act unlock
    eq "$kind/$modem" idle/00
)
echo "PASS  paused recovery on SIM faults, responding modem outage, registration grace and offline unlock"
(
    journal=$run/band-grace
    tick
    act test 100 290 3
    tick
    camp=''
    tick
    eq "$phase/$modem_mask" trial/$plus
    unset camp
    tick
    act confirm
    tick
    eq "$kind/$auto_refresh/$mwrite" managed/0/1
    camp=''
    tick
    eq "$online/$modem_mask/$mwrite" true/$plus/1
    unset camp
    now=$((now+6)); tick
    net=false
    now=$((now+30)); tick
    eq "$online/$modem_mask/$mwrite" false/$plus/1
    net=true
    now=$((now+6)); tick
    eq "$modem_mask/$mwrite/$band_unhealthy_since" "$plus/1/0"
    net=false
    tick
    now=$((now+29)); tick
    eq "$mwrite" 1
    now=$((now+1)); tick
    eq "$modem_mask/$mwrite" "$default/2"
    net=true
    tick
    eq "$modem_mask/$mwrite" "$plus/3"
    camp=$(encode 2850 201)
    tick
    eq "$modem_mask/$mwrite" "$default/4"
)
echo "PASS  transient AT and probe misses keep B3, sustained failures and a different cell release it"
(
    journal=$run/traffic
    tick
    act test 100 290 3
    tick
    act confirm
    sim_rx=1000000 demand=99999
    tick
    net=false
    tick
    eq "$online/$lost" false/$now
    now=$((now+180)) sim_rx=19000000
    tick
    eq "$online/$lost/$kind/$modem_mask/$mwrite" "false/0/managed/$plus/1"
    act test 2850 201
    eq "$notice/$kind" no_internet/managed
    tick
    now=$((now+180)); tick
    eq "$kind/$notice" idle/fallback
)
echo "PASS  flowing LTE data defers automatic release without authorizing an offline trial"
tick
act test 2850 201
eq "$phase/$kind/$modem" connecting/trial/01c900220b
tick
eq "$phase/$deadline" trial/1030
now=1030
tick
eq "$phase/$kind/$modem/$notice" ready/idle/00/expired
[[ ! -e $journal ]]
echo "PASS  no competing service, wrong device, unconfirmed trial expires"

tick
act test 2850 201
tick
key=$generation
act confirm
eq "$kind/$modem" managed/01c900220b
tick
act test 9460 210
tick
eq "$phase/$modem" trial/01d200f424
echo "confirm $key 0 0" > "$run/request"
process_request
eq "$kind/$notice" trial/stale
act restore
eq "$kind/$modem" managed/01c900220b
tick
act test 9460 210
kind=idle phase=starting before=00 target=00 prior=0 deadline=0
load_record
tick
eq "$kind/$modem" managed/01c900220b
echo "PASS  confirmation, stale browser, manual rollback, restart recovery"

tick
linked=false
tick
now=$((now+179))
tick
eq "$kind/$modem" managed/01c900220b
now=$((now+1))
tick
eq "$kind/$modem/$notice" idle/00/fallback
linked=true
tick
act test 2850 201
linked=false
now=$((now+91))
tick
eq "$kind/$modem/$notice" idle/00/failed
linked=true
tick
act test 2850 201
tick
act confirm
act unlock
eq "$kind/$modem/$notice" idle/00/cleared
echo "PASS  managed link loss, failed reconnect, explicit unlock"

# The old four-field journal still works, including an already locked cell.
tick
modem=$(encode 100 290)
echo "managed 00 $modem 0" > "$journal"
load_record
tick
eq "$policy/$kind" -/managed
old_writes=$writes
act test 100 290 3
tick
eq "$phase/$modem_mask/$nv" trial/$plus/$default
act confirm
eq "$kind/$policy/$writes" managed/$default:3/$old_writes
kind=idle policy=- phase=starting
load_record
modem_mask=$default
tick
eq "$kind/$modem_mask" managed/$plus
act test 2850 201 3
eq "$modem_mask" "$default"
tick
eq "$modem_mask" "$plus"
act restore
tick
eq "$kind/$target/$modem_mask" managed/0122016400/$plus
camp=$(encode 1650 123)
tick
eq "$modem_mask" "$default"
unset camp
tick
eq "$modem_mask" "$plus"
act test 100 290 0
tick
eq "$modem_mask" "$default"
act restore
tick
eq "$modem_mask" "$plus"
# A different modem_mask belongs to the other user/tool.
modem_mask=8100088820000000
tick
eq "$modem_mask/$band_error" 8100088820000000/true
modem_mask=$plus
modem=00
tick
eq "$kind/$modem_mask/$notice" idle/$default/changed
echo "PASS  migration, no-reconnect B3, reboot, rollback, unsafe primary, external masks and unlock"

# A different user may have B28 blocked while B3 is part of their base.
nv=c500088020000000 modem_mask=c500088020000000
tick
act test 100 290 28
tick
eq "$phase/$modem_mask" trial/c500088820000000
act confirm
tick
act unlock
eq "$modem_mask/$nv" c500088020000000/c500088020000000
nv=$default modem_mask=$default
tick
act test 9920 100
eq "$notice/$kind" unsupported_band/idle
act test 100 290 7
eq "$notice/$kind" band_failed/idle
echo "PASS  optional B28 on another profile, unavailable primary, no duplicate bit"

# Test connection loss, including a working interface without a data path.
tick
act test 1200 201 3
eq "$notice/$kind" band_blocked/idle
act test 1500 201 0
eq "$notice/$kind" band_blocked/idle
net=false
act test 100 290 3
eq "$notice/$kind" no_internet/idle
net=true
allow_band=false
act test 100 290 3
tick
eq "$kind/$modem_mask" idle/$default
allow_band=true
tick
act test 100 290 3
net=false
now=$((now+74))
tick
eq "$phase" connecting
now=$((now+1))
tick
eq "$kind/$modem" idle/00
net=true
tick
act test 100 290
camp=''
pending_flag=true
now=$((now+45))
tick
# Must NOT abort while netifd/qmi.sh is still negotiating LTE (pending=true).
eq "$phase/$kind" connecting/trial
pending_flag=false
tick
eq "$kind/$modem" idle/00
unset camp
tick
act test 100 290 3
tick
net=false
tick
tick
eq "$kind/$modem/$modem_mask" idle/00/$default
net=true
tick
modem=$(encode 100 290)
tick
old_writes=$writes
act test 100 290 3
tick
eq "$phase/$modem_mask" trial/$plus
now=$((now+30))
tick
eq "$kind/$modem_mask/$modem/$writes" idle/$default/0122016400/$old_writes
echo "PASS  blocked B3, 75s no internet, pending QMI grace, 45s no cell, dropped connection, 30s takeover"

tick
act test 100 290 3
tick
act confirm
net=false
tick
now=$((now+179))
tick
eq "$kind" managed
now=$((now+1))
healed=1
tick
eq "$kind" managed
healed=0
net=true
tick
net=false
tick
now=$((now+180))
tick
eq "$kind/$modem_mask/$modem/$notice" idle/$default/00/fallback
net=true
tick
act test 100 290 3
tick
act confirm
net=false awake=false
tick
now=$((now+200))
tick
eq "$kind/$modem" managed/0122016400
awake=true camp=''
tick
now=$((now+89))
tick
eq "$kind" managed
now=$((now+1))
tick
eq "$kind/$modem" idle/00
unset camp
net=true
echo "PASS  emergency release after 90s/180s, revived connection and silent modem"

for ((i=0;i<101;i++)); do event testing; done
eq "$(wc -l < "$run/events")" 100
now=$((now+86400))
event online
eq "$(wc -l < "$run/events")" 1
echo "PASS  bounded RAM history and expiry"

tick
fail=1
act test 2850 201
eq "$phase/$reason" recovery/restore_failed
fail=0
tick
eq "$kind/$modem" idle/00
tick
act test 2850 201
modem=01d200f424
tick
eq "$phase/$reason/$modem" recovery/conflict/01d200f424
echo "bad journal" > "$journal"
reject load_record
echo "PASS  failed write, failed recovery, conflicting external lock, damaged journal"

# v0.2.2: pending_lte skips raw QMI reads, idle rx_bytes skips pings, carrier drop tracking,
# manual fast/fallback refresh, and opt-in auto-refresh with backoff and daily cap.
(
    rm -f "$journal"
    kind=idle before=00 target=00 prior=0 policy=- previous_policy=- auto_refresh=0
    phase=ready notice='' reason='' modem=00 nv=$default modem_mask=$default
    net=true linked=true pending_flag=false awake=true fail=0 writes=0 mwrite=0 reconnects=0
    reset_health; reset_ca_track
    sim_ca='+ZCAINFO: 290, 1, 49403, 100, 20.0; 204, 2, 7, 2850, 20.0; 98, 2, 3, 1801, 20.0; 431, 2, 28, 9460, 10.0;'
    sim_rx=1000000
    (
        pending_flag=true current=''
        read_nas_pair() { echo 1 >> "$run/unsafe_read"; }
        tick
        eq "$phase/$reason/$current" blocked/network_pending/
        [[ ! -e $run/unsafe_read ]]
    )
    tick
    act test 100 290 3
    tick
    act confirm
    tick
    eq "$kind/$peak_carriers/$peak_bands/$dropped_bands" "managed/4/1,3,7,28/"

    # A short refresh cannot silently escalate when either mask disappears
    # after the dialog opened, including between submission and execution.
    eq "$offered_refresh" band
    for missing in active saved; do
        (
            key=$generation old_mw=$mwrite
            if [[ $missing == active ]]; then
                read_nas() { [[ $1 == d700 ]] && echo "$modem"; }
            else
                saved_mask() { return 1; }
            fi
            act refresh
            eq "$notice/$reconnects/$mwrite/$offered_refresh" "stale/0/$old_mw/"
            [[ $generation != "$key" ]]
            printf 'refresh %s 0 0 0\n' "$key" > "$run/request"
            process_request
            eq "$notice/$reconnects" stale/0
        )
    done
    (
        allow_band=false
        act refresh
        eq "$notice/$reconnects" band_failed/0
    )
    echo "PASS  refresh confirmation expires on a mask change, no reconnect on read or toggle failure"

    # Verify lte_pending skips raw QMI reads while keeping verified current/active state.
    : > "$run/nas_reads"
    read_nas_pair() { echo 1 >> "$run/nas_reads"; printf '%s %s\n' "$modem" "$modem_mask"; }
    pending_flag=true
    tick
    eq "$(wc -l < "$run/nas_reads")/$current/$active" "0/0122016400/$plus"
    eq "$reason/$modem_mask" "network_pending/$plus"
    pending_flag=false
    tick
    eq "$(wc -l < "$run/nas_reads")" 1

    # Verify idle rx_bytes growth skips redundant ICMP pings when UI demand is inactive.
    demand=0
    last_ping=$now
    ping_count=0
    sim_rx=1010000
    now=$((now+30))
    tick
    eq "$ping_count/$online" "0/true"
    (
        net=false sim_rx=1200000
        act test 2850 201
        eq "$kind/$notice/$ping_count" managed/no_internet/1
    )
    # When UI demand IS active, always do a live ping.
    demand=$((now+20))
    sim_rx=1020000
    tick
    eq "$ping_count/$online" "1/true"
    demand=0

    # Idle SCells in state=1 (configured, deactivated) must NOT count as a carrier drop.
    sim_ca='+ZCAINFO: 290, 1, 49403, 100, 20.0; 204, 1, 7, 2850, 20.0; 98, 1, 3, 1801, 20.0; 431, 1, 28, 9460, 10.0;'
    tick
    eq "$dropped_bands/$ca_degraded_since/$peak_carriers" "/0/4"

    # Carrier B7 actually deconfigured (DECONF slot with state=0/width 255) -> dropped_bands=7; ca_drop event after 60s.
    sim_ca='+ZCAINFO: 290, 1, 49403, 100, 20.0; 65535, 0, 7, 2850, 255.0; 98, 2, 3, 1801, 20.0; 431, 2, 28, 9460, 10.0;'
    tick
    eq "$dropped_bands/$ca_drop_logged" "7/false"
    now=$((now+60))
    tick
    eq "$dropped_bands/$ca_drop_logged" "7/true"
    grep -q ' ca_drop ' "$run/events"

    # Manual fast refresh via temporary band (0x0033 toggle plus -> base -> plus).
    old_mw=$mwrite old_rc=$reconnects
    act refresh
    eq "$notice/$reconnects" "refreshed/$old_rc"
    eq "$((mwrite - old_mw))" 2
    eq "$modem_mask" "$plus"
    grep -q ' ca_refresh ' "$run/events"

    # Opt-in auto-refresh persists in journal (ar=1) and survives reload.
    act autorefresh 1
    eq "$auto_refresh/$notice" "1/auto_refresh_on"
    grep -q ' ar=1' "$journal"
    auto_refresh=0 kind=idle
    load_record
    eq "$auto_refresh/$kind" "1/managed"

    # An unconfirmed new policy cannot discard the previous opt-in, even
    # when the worker restarts with a bandless trial in the journal.
    for action in restore restart confirm; do
        (
            journal=$run/opt-in-$action
            tick
            act test 2850 201
            tick
            eq "$phase/$policy/$offered_refresh" trial/-/
            case $action in
                restart) phase=starting auto_refresh=0; load_record; tick ;;
                *) act "$action" ;;
            esac
            tick
            if [[ $action == confirm ]]; then
                eq "$target/$policy/$auto_refresh" "01c900220b/-/0"
                ! grep -q ' ar=1' "$journal"
            else
                eq "$target/$policy/$auto_refresh/$modem_mask" "0122016400/$default:3/1/$plus"
                grep -q ' ar=1' "$journal"
            fi
        )
    done
    echo "PASS  rollback restores auto-refresh after a bandless trial and a restart"

    # Auto-refresh waits for backoff (900s) AND active download (>= 2 MiB).
    tick
    now=$((now+900))
    (
        sim_rx=''
        reject ca_traffic_ok
        sim_rx=100
        reject ca_traffic_ok
        eq "$ca_rx_start" 100
        sim_rx=2097252
        ca_traffic_ok
    )
    sim_rx=1500000   # only ~0.5 MiB -> must NOT trigger
    old_mw=$mwrite
    tick
    eq "$((mwrite - old_mw))" 0
    (
        sim_ca='' sim_rx=4000000
        tick
        eq "$ca_attempts/$ca_day_count/$mwrite" "0/0/$old_mw"
    )
    sim_rx=4000000   # > 2 MiB -> triggers 1st auto-refresh
    tick
    eq "$((mwrite - old_mw))" 2
    eq "$ca_attempts/$ca_day_count" "1/1"
    grep -q ' ca_auto_refresh ' "$run/events"

    # Backoff escalated to 3600s -> must NOT trigger at +900s.
    now=$((now+900))
    sim_rx=8000000
    old_mw=$mwrite
    tick
    eq "$((mwrite - old_mw))" 0
    # Triggers at +3600s total.
    now=$((now+2700))
    sim_rx=12000000
    tick
    eq "$((mwrite - old_mw))" 2
    eq "$ca_attempts/$ca_day_count" "2/2"

    # Carriers return -> resets backoff and logs ca_restored.
    sim_ca='+ZCAINFO: 290, 1, 49403, 100, 20.0; 204, 2, 7, 2850, 20.0; 98, 2, 3, 1801, 20.0; 431, 2, 28, 9460, 10.0;'
    tick
    eq "$dropped_bands/$ca_attempts/$ca_degraded_since" "/0/0"
    grep -q ' ca_restored ' "$run/events"

    # Without temporary band: auto-refresh rejected, manual refresh uses fallback reconnect_lte.
    act unlock
    tick
    act test 100 290 0
    tick
    act confirm
    tick
    act autorefresh 1
    eq "$auto_refresh/$notice" "0/unavailable"
    eq "$offered_refresh" reconnect
    reject do_refresh band 1
    old_rc=$reconnects
    act refresh
    eq "$notice/$((reconnects - old_rc))" "refreshed/1"
    grep -q ' ca_reconnect ' "$run/events"

    # An opt-in without a current or previously confirmed band is invalid.
    echo "managed 00 0122016400 0 - - ar=1" > "$journal"
    reject load_record
    echo "trial 00 0122016400 0 - - ar=1" > "$journal"
    reject load_record
    # Never authorize pending setup cancellation from a malformed record.
    for opts in 'setup=wan' 'usb=2-1:19d2:1432 setup=../bad' 'usb=2-1:19d2:1432 setup=wan setup=LTE'; do
        echo "trial 00 0122016400 0 - - $opts" > "$journal"
        reject load_record
    done
    echo "trial 0122016400 0122016400 1 - - usb=2-1:19d2:1432 setup=wan" > "$journal"
    reject load_record
    rm -f "$journal"
)
echo "PASS  v0.2.2 pending-QMI guard, idle rx check, CA drop tracking, fast/fallback refresh, auto-refresh backoff"

(
    # Neighbor lists are display-only: no queries without a viewer, no new
    # generation for new measurements, and no stale list after 30 seconds.
    legacy=0 valid=1 sim_fw=BD_DNAFIMF289F1V1.0.0B11 modem=00 phase=starting kind=idle
    queries=0
    sample_neighbors() { queries=$((queries + 1)); neighbors_json="{\"earfcn\":100,\"pci\":$((290 + queries)),\"rsrp\":-97.4,\"rsrq\":null}"; }
    identify() { TTY=/dev/ttyUSB1 firmware=$sim_fw cell_status=ok serving=0122016400; }
    demand=0 now=5000
    tick
    eq "$phase/$reason" ready/
    watch_neighbors
    publish
    eq "$queries" 0
    grep -q '"neighbors":\[\]' "$run/snapshot"
    demand=$((now + 20))
    watch_neighbors
    publish
    key=$generation
    grep -q '"neighbors":\[{"earfcn":100,"pci":291,' "$run/snapshot"
    now=$((now + 3))
    watch_neighbors
    eq "$queries" 1
    now=$((now + 3))
    watch_neighbors
    publish
    eq "$queries/$generation" "2/$key"
    grep -q '"pci":292,' "$run/snapshot"
    now=$((now + 31))
    demand=0
    watch_neighbors
    publish
    grep -q '"neighbors":\[\]' "$run/snapshot"
    report=$(jsonfilter -s "$(cut -d ' ' -f5- "$run/snapshot")" -e '@.diagnostics' 2>/dev/null) ||
        report=$(sed 's/.*"diagnostics":\({[^}]*}\).*/\1/' "$run/snapshot")
    [[ $report == *'"firmwareClass":"tested"'* && $report != *pci* && $report != *earfcn* ]]
    # A tested revision needs no opt-in token in the recovery record.
    act test 100 290 0
    eq "$kind" trial
    [[ $(<"$journal") != *fw=* ]]
    act restore
    rm -f "$journal"
)
echo "PASS  neighbor queries only while viewed, unchanged generation, expiry and DNA B11 without an opt-in"
