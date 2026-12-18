# Bash library for the integrated MF289F modem.
# Raw NAS operations are private to the worker. Hold qmi.lock across each exchange.
QMI=/dev/cdc-wdm0
TTY=/dev/ttyUSB1
FW=BD_VDFDEMF289F1V1.0.0B05

valid_cell() {
    [[ $1 =~ ^(0|[1-9][0-9]{0,4})$ && $2 =~ ^(0|[1-9][0-9]{0,2})$ ]] &&
        (( $1 <= 65535 && $2 <= 503 ))
}

# The B05 NAS list contains the PCI first, then the 16-bit EARFCN.
encode() {
    valid_cell "$1" "$2" || return 1
    printf '01%02x%02x%02x%02x' "$(($2 & 255))" "$(($2 >> 8))" "$(($1 & 255))" "$(($1 >> 8))"
}

valid_list() {
    [[ $1 == 00 ]] || { [[ $1 =~ ^01[0-9a-f]{8}$ ]] && (( 16#${1:4:2}${1:2:2} <= 503 )); }
}

cell_json() {
    if [[ $1 == 01* ]] && valid_list "$1"; then
        printf '{"earfcn":%d,"pci":%d}' "$((16#${1:8:2}${1:6:2}))" "$((16#${1:4:2}${1:2:2}))"
    else
        printf null
    fi
}

# Accept only a complete QMUX response for our own NAS client and transaction.
parse_reply() {
    local h=$1 cid=$2 msg=$3 pos=26 tag n v result='' list='' mask=''
    [[ $h =~ ^[0-9a-f]{40,}$ && $h == 01????8003"$cid"020100"$msg"* ]] || return 1
    (( (16#${h:4:2}${h:2:2} + 1) * 2 == ${#h} &&
        16#${h:24:2}${h:22:2} * 2 + 26 == ${#h} )) || return 1
    while (( pos < ${#h} )); do
        (( pos + 6 <= ${#h} )) || return 1
        tag=${h:pos:2}
        n=$((2 * 16#${h:pos+4:2}${h:pos+2:2}))
        (( pos += 6 ))
        (( pos + n <= ${#h} )) || return 1
        v=${h:pos:n}
        (( pos += n ))
        case "$tag" in
            02) [[ -z $result && $v == 00000000 ]] || return 1; result=$v ;;
            10) [[ -z $list && -n $v ]] || return 1; list=$v ;;
            15) [[ -z $mask && -n $v ]] || return 1; mask=$v ;;
        esac
    done
    [[ -n $result ]] || return 1
    if [[ $msg == d700 ]]; then
        valid_list "$list" || return 1
        printf '%s\n' "$list"
    elif [[ $msg == 3400 ]]; then
        [[ $mask =~ ^[0-9a-f]{16}$ ]] || return 1
        printf '%s\n' "$mask"
    fi
}

nas_raw_on_cid() {
    local cid=$1 msg=$2 value='' id h frame='' i reply
    case "$msg" in
        d700|3400) ;;
        3300)
            [[ ${3:-} =~ ^[0-9a-f]{16}$ ]] || return 1
            # 0x15 is the LTE mask, 0x17=0 limits it to this power cycle.
            value="150800${3}17010000" ;;
        af00)
            valid_list "${3:-}" || return 1
            printf -v value '01%02x00%s' "$((${#3} / 2))" "$3" ;;
        *) return 1 ;;
    esac
    printf -v id '%02x' "$cid"
    printf -v h '01%02x000003%s000100%s%02x00%s' \
        "$((12 + ${#value}/2))" "$id" "$msg" "$((${#value}/2))" "$value"
    for ((i=0; i<${#h}; i+=2)); do frame+="\\x${h:i:2}"; done
    exec 3<>"$QMI" || return 1
    printf '%b' "$frame" >&3 || { exec 3>&-; return 1; }
    for i in 1 2 3; do
        reply=$(timeout -k 1 3 dd bs=8192 count=1 <&3 2>/dev/null | hexdump -v -e '1/1 "%02x"') || { exec 3>&-; return 1; }
        if [[ $reply == 01????8003"$id"020100"$msg"* ]]; then
            exec 3>&-
            parse_reply "$reply" "$id" "$msg"
            return
        fi
    done
    exec 3>&-
    return 1
}

nas() (
    local msg=$1 arg=${2:-} cid
    cid=$(uqmi -t 2500 -d "$QMI" --get-client-id nas) || return 1
    [[ $cid =~ ^[1-9][0-9]{0,2}$ ]] && (( cid < 255 )) || return 1
    trap 'uqmi -t 2500 -d "$QMI" --set-client-id "nas,$cid" --release-client-id nas >/dev/null 2>&1 || :' EXIT
    nas_raw_on_cid "$cid" "$msg" "$arg"
)

# Read both 0x00D7 (cell lock) and 0x0034 (active band mask) using one NAS client ID.
nas_pair() (
    local cid cl mask
    cid=$(uqmi -t 2500 -d "$QMI" --get-client-id nas) || return 1
    [[ $cid =~ ^[1-9][0-9]{0,2}$ ]] && (( cid < 255 )) || return 1
    trap 'uqmi -t 2500 -d "$QMI" --set-client-id "nas,$cid" --release-client-id nas >/dev/null 2>&1 || :' EXIT
    cl=$(nas_raw_on_cid "$cid" d700) || return 1
    mask=$(nas_raw_on_cid "$cid" 3400) || mask=''
    printf '%s %s\n' "$cl" "$mask"
)

# Called only while lte is down and qmi.lock is held. Recovers a leaked NAS CID pool.
ensure_nas_free() {
    local cid i
    cid=$(uqmi -t 2000 -d "$QMI" --get-client-id nas 2>/dev/null) || cid=''
    if [[ $cid =~ ^[1-9][0-9]{0,2}$ ]] && (( cid < 255 )); then
        uqmi -t 2000 -d "$QMI" --set-client-id "nas,$cid" --release-client-id nas >/dev/null 2>&1 || :
        return 0
    fi
    logger -t mf289f-cell-ui 'NAS client pool busy while LTE is down; releasing leaked NAS IDs 1..40'
    for ((i=1; i<=40; i++)); do
        uqmi -t 400 -d "$QMI" --set-client-id "nas,$i" --release-client-id nas >/dev/null 2>&1 || :
    done
}

at() {
    flock -w 4 /var/lock/modem-at.lock timeout -k 1 5 sms_tool -d "$TTY" at "$1" | tr -d '\r'
}

compatible() {
    local usb
    usb=$(readlink -f /sys/class/usbmisc/cdc-wdm0/device/..) || return 1
    [[ $(cat /tmp/sysinfo/board_name 2>/dev/null) == zte,mf289f &&
       -c $QMI && -c $TTY && -n $usb &&
       $(readlink -f /sys/class/tty/ttyUSB1/device) == "$usb"/* &&
       $(readlink -f /sys/class/net/wwan0/device) == "$usb"/* &&
       $(cat "$usb/idVendor") == 19d2 &&
       $(cat "$usb/idProduct") == 1432 ]] || return 1
    [[ $(uci -q get network.lte.proto) == qmi && $(uci -q get network.lte.device) == "$QMI" ]]
}

# Keep the revision a single, unambiguous token in snapshots and recovery records.
valid_firmware() {
    local LC_ALL=C
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._+/-]{0,95}$ && $1 == *[0-9]* ]]
}

modem_firmware() {
    local response line revision=''
    response=$(at 'AT+CGMR') || return 1
    while read -r line; do
        case "$line" in ''|AT+CGMR|OK) continue ;; esac
        if [[ $line =~ ^\+CGMR:[[:space:]]*(.*)$ ]]; then line=${BASH_REMATCH[1]}; fi
        if [[ $line == \"*\" ]]; then line=${line:1:-1}; fi
        [[ -z $revision ]] && valid_firmware "$line" || return 1
        revision=$line
    done <<< "$response"
    [[ -n $revision ]] && printf '%s\n' "$revision"
}

firmware_allowed() {
    [[ -n $firmware && ( $firmware == "$FW" || $firmware == "$allowed_fw" ) ]]
}

legacy_active() {
    [[ -x /etc/init.d/mf289f-celllock ]] && /etc/init.d/mf289f-celllock enabled && return 0
    ! flock -n /var/lock/mf289f-celllock-daemon.lock true
}

lte_status() {
    ubus call network.interface.lte status 2>/dev/null |
        jsonfilter -e '@.up' -e '@.pending' -e '@.l3_device' 2>/dev/null
}

# True while netifd/qmi.sh is actively bringing lte up or tearing it down.
lte_pending() {
    local up pending dev
    { read -r up; read -r pending; read -r dev; } <<< "$(lte_status)"
    [[ $pending == true ]]
}

# Supports both plain raw-ip (wwan0) and QMAP aggregation (rmnet0..N).
lte_dev() {
    local up pending dev
    { read -r up; read -r pending; read -r dev; } <<< "$(lte_status)"
    if [[ $up == true && $pending == false && $dev =~ ^(wwan0|rmnet[0-9]+)$ && -d /sys/class/net/$dev ]]; then
        printf '%s\n' "$dev"
        return 0
    fi
    return 1
}

link_up() {
    lte_dev >/dev/null
}

rx_bytes() {
    local dev
    dev=$(lte_dev 2>/dev/null) || return 1
    [[ -r /sys/class/net/$dev/statistics/rx_bytes ]] || return 1
    cat "/sys/class/net/$dev/statistics/rx_bytes" 2>/dev/null
}

# B28 can appear as "Unknown Band". Compare the numeric pair, not the band label.
serving_cell() {
    local re='\+ZCELLINFO:[[:space:]]*[0-9]+,[[:space:]]*([0-9]+),[^,]*,[[:space:]]*([0-9]+)[[:space:]]*($|OK)'
    [[ $1 =~ $re ]] || return 1
    encode "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
}

# First record: PCI,band,TAC,EARFCN,MHz. Secondary: PCI,state,band,EARFCN,MHz.
# By default excludes configured-but-deactivated (state=1) carriers for the live active view;
# pass "configured" as 3rd arg to include state=1 (idle RRC SCells) for drop detection.
carriers() {
    local raw=$1 serving=$2 mode=${3:-active} row pci second third freq bw band cell out='' idx=0
    local re='^([0-9]+),([0-9]+),([0-9]+),([0-9]+),([0-9]+([.][0-9]+)?)$'
    [[ $raw == *'+ZCAINFO:'* && -n $serving ]] || return 0
    raw=${raw#*+ZCAINFO:}
    raw=${raw//[[:space:]]/}
    local -a rows
    IFS=';' read -ra rows <<<"$raw"
    for row in "${rows[@]}"; do
        [[ $row =~ $re ]] || break
        pci=${BASH_REMATCH[1]} second=${BASH_REMATCH[2]} third=${BASH_REMATCH[3]}
        freq=${BASH_REMATCH[4]} bw=${BASH_REMATCH[5]}
        if (( idx == 0 )); then
            cell=$(encode "$freq" "$pci") || break
            [[ $cell == "$serving" ]] || break
            band=$second
            [[ $band =~ ^[1-9][0-9]{0,2}$ && $bw =~ ^(1[.]4|[1-9][0-9]?([.]0)?)$ ]] || break
        else
            if [[ $mode == configured ]]; then
                [[ $second == 1 || $second == 2 ]] || continue
            else
                [[ $second == 2 ]] || continue
            fi
            cell=$(encode "$freq" "$pci") || continue
            [[ $cell != "$serving" ]] || continue
            band=$third
            [[ $band =~ ^[1-9][0-9]{0,2}$ && $bw =~ ^(1[.]4|[1-9][0-9]?([.]0)?)$ ]] || continue
        fi
        out+="${out:+,}{\"earfcn\":$freq,\"pci\":$pci,\"band\":$band,\"mhz\":$bw}"
        (( ++idx >= 4 )) && break
    done
    printf '%s' "$out"
}

radio() {
    local _
    at "AT+CFUN=$1" >/dev/null || :
    for _ in 1 2 3; do
        sleep 1
        at 'AT+CFUN?' | grep -Eq "^[+]CFUN: *$1[[:space:]]*$" && return 0
    done
    return 1
}

wait_lte_down() {
    local i up pending dev
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        { read -r up; read -r pending; read -r dev; } <<< "$(lte_status)"
        if [[ $up == false && $pending == false ]]; then
            return 0
        fi
        sleep 1
    done
    return 0
}

wait_camp() {
    local i cell
    for i in 1 2 3 4 5 6; do
        sleep 2
        cell=$(at 'AT+ZCELLINFO?') || cell=''
        if serving_cell "$cell" >/dev/null 2>&1; then
            sleep 3
            return 0
        fi
    done
    sleep 3
}

reachable() {
    local dev
    dev=$(lte_dev 2>/dev/null) || dev=wwan0
    ping -I "$dev" -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 ||
        ping -I "$dev" -c 1 -W 2 9.9.9.9 >/dev/null 2>&1
}

# One lock order for cell changes, reconnects and non-disruptive band updates.
# Called in a subshell so descriptors close even on an early return.
lock_modem() {
    exec 7>/var/lock/mf289f-celllock-op.lock || return 1
    flock -w 3 7 || return 1
    exec 8>/var/lock/lte-reconnect.lock || return 1
    flock -w 5 8 || return 1
    exec 9>/var/lock/qmi.lock || return 1
    flock -w 5 9 || return 1
    compatible && ! legacy_active && firmware_allowed && [[ $(modem_firmware) == "$firmware" ]]
}

# Only release our own NAS client when LTE is up. Always attempt radio and interface recovery.
change_cell() (
    local before=$1 after=$2 seen result=1
    valid_list "$before" && valid_list "$after" || return 1
    lock_modem || return 1
    seen=$(nas d700) && [[ $seen == "$before" ]] || return 1
    # The connection may have healed while waiting for an external reconnect.
    if [[ ${3:-} == emergency ]] && link_up && reachable; then return 2; fi
    trap 'radio 1; wait_camp; timeout -k 1 10 ifup lte >/dev/null 2>&1' EXIT
    timeout -k 1 10 ifdown lte >/dev/null 2>&1 || return 1
    wait_lte_down
    ensure_nas_free
    if radio 4 && sleep 2 && nas af00 "$after" && [[ $(nas d700) == "$after" ]]; then
        result=0
    fi
    radio 1 || return 1
    wait_camp
    trap - EXIT
    timeout -k 1 10 ifup lte >/dev/null 2>&1 || return 1
    return "$result"
)

# Clean radio re-attach without changing the active cell lock (fallback carrier refresh).
reconnect_lte() (
    local expected=$1 seen
    valid_list "$expected" && [[ $expected != 00 ]] || return 1
    lock_modem || return 1
    seen=$(nas d700) && [[ $seen == "$expected" ]] || return 1
    trap 'radio 1; wait_camp; timeout -k 1 10 ifup lte >/dev/null 2>&1' EXIT
    timeout -k 1 10 ifdown lte >/dev/null 2>&1 || return 1
    wait_lte_down
    ensure_nas_free
    radio 4 && sleep 2 && radio 1 || return 1
    wait_camp
    trap - EXIT
    timeout -k 1 10 ifup lte >/dev/null 2>&1 || return 1
)
