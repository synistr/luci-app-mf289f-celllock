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

nas() (
    local msg=$1 value='' cid id h frame='' i reply
    case "$msg" in
        d700|3400) ;;
        3300)
            [[ $2 =~ ^[0-9a-f]{16}$ ]] || return 1
            # 0x15 is the LTE mask, 0x17=0 limits it to this power cycle.
            value="150800${2}17010000" ;;
        af00)
            valid_list "$2" || return 1
            printf -v value '01%02x00%s' "$((${#2} / 2))" "$2" ;;
        *) return 1 ;;
    esac
    cid=$(uqmi -t 2500 -d "$QMI" --get-client-id nas) || return 1
    [[ $cid =~ ^[1-9][0-9]{0,2}$ ]] && (( cid < 255 )) || return 1
    trap 'uqmi -t 2500 -d "$QMI" --set-client-id "nas,$cid" --release-client-id nas >/dev/null 2>&1 || :' EXIT
    printf -v id '%02x' "$cid"
    printf -v h '01%02x000003%s000100%s%02x00%s' \
        "$((12 + ${#value}/2))" "$id" "$msg" "$((${#value}/2))" "$value"
    for ((i=0; i<${#h}; i+=2)); do frame+="\\x${h:i:2}"; done
    exec 3<>"$QMI" || return 1
    printf '%b' "$frame" >&3 || return 1
    for i in 1 2 3; do
        reply=$(timeout -k 1 3 dd bs=8192 count=1 <&3 2>/dev/null | hexdump -v -e '1/1 "%02x"') || return 1
        if [[ $reply == 01????8003"$id"020100"$msg"* ]]; then
            parse_reply "$reply" "$id" "$msg"
            return
        fi
    done
    return 1
)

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

link_up() {
    [[ $(ubus call network.interface.lte status 2>/dev/null |
        jsonfilter -e '@.up' -e '@.pending' -e '@.l3_device') == $'true\nfalse\nwwan0' ]]
}

# B28 can appear as "Unknown Band". Compare the numeric pair, not the band label.
serving_cell() {
    local re='\+ZCELLINFO:[[:space:]]*[0-9]+,[[:space:]]*([0-9]+),[^,]*,[[:space:]]*([0-9]+)[[:space:]]*($|OK)'
    [[ $1 =~ $re ]] || return 1
    encode "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
}

# First record: PCI,band,TAC,EARFCN,MHz. Secondary: PCI,state,band,EARFCN,MHz.
# Exclude configured but deactivated carriers and mismatched handover snapshots.
carriers() {
    local raw=$1 serving=$2 row pci second third freq bw band cell out='' idx=0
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
        cell=$(encode "$freq" "$pci") || break
        if (( idx == 0 )); then
            [[ $cell == "$serving" ]] || break
            band=$second
        else
            [[ $second == 2 && $cell != "$serving" ]] || continue
            band=$third
        fi
        [[ $band =~ ^[1-9][0-9]{0,2}$ && $bw =~ ^(1[.]4|[1-9][0-9]?([.]0)?)$ ]] || break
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

reachable() {
    ping -I wwan0 -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 ||
        ping -I wwan0 -c 1 -W 2 9.9.9.9 >/dev/null 2>&1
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

# Only release our own NAS client. Always attempt radio and interface recovery.
change_cell() (
    local before=$1 after=$2 seen result=1
    valid_list "$before" && valid_list "$after" || return 1
    lock_modem || return 1
    seen=$(nas d700) && [[ $seen == "$before" ]] || return 1
    # The connection may have healed while waiting for an external reconnect.
    if [[ ${3:-} == emergency ]] && link_up && reachable; then return 2; fi
    trap 'radio 1; timeout -k 1 10 ifup lte >/dev/null 2>&1' EXIT
    timeout -k 1 10 ifdown lte >/dev/null 2>&1 || return 1
    sleep 2
    if radio 4 && nas af00 "$after" && [[ $(nas d700) == "$after" ]]; then
        result=0
    fi
    radio 1 || return 1
    trap - EXIT
    timeout -k 1 10 ifup lte >/dev/null 2>&1 || return 1
    return "$result"
)
