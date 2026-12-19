# Bash library for the integrated MF289F modem.
# Raw NAS operations are private to the worker. Hold qmi.lock across each exchange.
# Modem revisions with a verified cell lock and readback. B11 was reported by a user.
tested_fw=(BD_VDFDEMF289F1V1.0.0B05 BD_DNAFIMF289F1V1.0.0B11)
FW=${tested_fw[0]}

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
    if [[ $msg == af00 || $msg == 3300 ]]; then same_binding || return 1; fi
    same_usb && network_status || return 1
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

# Each caller owns its client ID for the lifetime of one subshell. A busy
# modem is never a reason to release IDs allocated by a different service.
open_nas() {
    same_usb && network_status || return 1
    cid=$(uqmi -t 2500 -d "$QMI" --get-client-id nas) || return 1
    [[ $cid =~ ^[1-9][0-9]{0,2}$ ]] && (( cid < 255 )) || return 1
    trap 'same_usb && uqmi -t 2500 -d "$QMI" --set-client-id "nas,$cid" --release-client-id nas >/dev/null 2>&1 || :' EXIT
}

nas() (
    local msg=$1 arg=${2:-} cid
    open_nas || return 1
    nas_raw_on_cid "$cid" "$msg" "$arg"
)

# Read both 0x00D7 (cell lock) and 0x0034 (active band mask) using one NAS client ID.
nas_pair() (
    local cid cl mask
    open_nas || return 1
    cl=$(nas_raw_on_cid "$cid" d700) || return 1
    mask=$(nas_raw_on_cid "$cid" 3400) || mask=''
    printf '%s %s\n' "$cl" "$mask"
)

at_lock=/var/lock/modem-at.lock

# Some AT clients do not take modem-at.lock. Check open descriptors by device
# inode (including aliases) without requiring fuser or touching the serial line.
port_in_use() {
    local fd
    for fd in /proc/[0-9]*/fd/*; do
        [[ $fd -ef $TTY ]] && return 0
    done
    return 1
}

at() (
    local path reply line tag seen='' rc=0
    exec 6>"$at_lock" || return 1
    flock -w 5 6 || return 75
    if port_in_use; then
        sleep 0.2
        port_in_use && return 75
    fi
    path=$(readlink -f "$sys/class/tty/${TTY##*/}/device") || return 1
    [[ -n $TTY && $path == "${control%/*}/"* ]] && char_device "$TTY" && same_usb || return 1
    # -D keeps the final result code. Discard partial data on timeout or EOF,
    # even when a caller parses stdout without checking our exit status.
    reply=$(timeout -k 1 6 sms_tool -D -d "$TTY" at "$1" | tr -d '\r') || rc=$?
    # A client can still open the port after our check. Discard a foreign
    # command echo or conflicting replies, including on the write guards.
    while read -r line; do
        case "${line^^}" in
            AT+*|'AT$'*) [[ ${line^^} == "$1" ]] || return 75 ;;
            +ZCELLINFO:*|+ZCAINFO:*|+ZNLOCKBAND:*|+CFUN:*|+CGMR:*|+CPIN:*|'$QCRSRP:'*|'$QCRSRQ:'*)
                tag=${line%%:*}
                [[ $1 == *"$tag"* && $seen != *"$tag:"* ]] || return 75
                seen+="$tag:" ;;
        esac
    done <<< "$reply"
    case "$rc/${reply##*$'\n'}" in
        0/OK) printf '%s\n' "$reply" ;;
        1/ERROR|1/+CME\ ERROR:*|1/COMMAND\ NOT\ SUPPORT*) printf '%s\n' "${reply##*$'\n'}"; return 1 ;;
        0/*|2/*|124/*|137/*) return 2 ;;
        *) return 1 ;;
    esac
)

# Keep the revision a single, unambiguous token in snapshots and recovery records.
valid_firmware() {
    local LC_ALL=C
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._+/-]{0,95}$ && $1 == *[0-9]* ]]
}

modem_firmware() {
    local response line revision=''
    response=$(at 'AT+CGMR') || return $?
    while read -r line; do
        case "$line" in ''|AT+CGMR|OK) continue ;; esac
        if [[ $line =~ ^\+CGMR:[[:space:]]*(.*)$ ]]; then line=${BASH_REMATCH[1]}; fi
        if [[ $line == \"*\" ]]; then line=${line:1:-1}; fi
        [[ -z $revision ]] && valid_firmware "$line" || return 1
        revision=$line
    done <<< "$response"
    [[ -n $revision ]] && printf '%s\n' "$revision"
}

# A tested revision on the expected USB composition needs no opt-in.
tested_revision() {
    local fw
    [[ $usb_id == *:1432 ]] || return 1
    for fw in "${tested_fw[@]}"; do
        [[ $firmware == "$fw" ]] && return 0
    done
    return 1
}

firmware_allowed() {
    [[ -n $firmware ]] && { tested_revision ||
        [[ $firmware == "$allowed_fw" && ( $usb_id == "$allowed_usb" || -z $allowed_usb ) ]]; }
}

legacy_active() {
    [[ -x /etc/init.d/mf289f-celllock ]] && /etc/init.d/mf289f-celllock enabled && return 0
    ! flock -n /var/lock/mf289f-celllock-daemon.lock true
}

# Accept only one record with the requested tag, including in compound replies.
at_record() {
    local line found=''
    while read -r line; do
        [[ $line == "$2:"* ]] || continue
        [[ -z $found ]] || return 1
        found=$line
    done <<< "$1"
    [[ -n $found ]] && printf '%s\n' "$found"
}

# B28 can appear as "Unknown Band". Compare the numeric pair, not the band label.
serving_cell() {
    local line re='^\+ZCELLINFO:[[:space:]]*[0-9]+,[[:space:]]*([0-9]+),[^,]*,[[:space:]]*([0-9]+)$'
    line=$(at_record "$1" +ZCELLINFO) && [[ $line =~ $re ]] || return 1
    encode "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
}

# Prefer one exchange on the MF289F. Remember ports that require separate
# commands until USB re-enumeration. Never use a partial or mixed cell reply.
declare -A split_queries=()
sample_cell() {
    local response='' rc=0
    cell_status=unknown sim_status=unknown serving='' ca_raw=''
    if [[ -z ${split_queries[$TTY]:-} ]]; then
        response=$(at 'AT+ZCELLINFO?;+ZCAINFO?') || rc=$?
        (( rc != 75 )) || return 75
        if (( rc == 0 )) && serving=$(serving_cell "$response"); then
            cell_status=ok
            if ca_raw=$(at_record "$response" +ZCAINFO); then return 0; fi
        fi
        if [[ $response == ERROR || $response == 'COMMAND NOT SUPPORT'* || $cell_status == ok ]]; then
            split_queries[$TTY]=1
        fi
    fi
    if [[ $cell_status != ok ]]; then
        rc=0
        response=$(at 'AT+ZCELLINFO?') || rc=$?
        case "$rc/$response" in
            75/*) return 75 ;;
            2/*) cell_status=timeout ;;
            0/*)
                if serving=$(serving_cell "$response"); then
                    cell_status=ok
                    split_queries[$TTY]=1
                elif [[ $response =~ ^[[:space:]]*(AT\+ZCELLINFO\?[[:space:]]+)?OK$ ]]; then
                    cell_status=empty
                else
                    cell_status=invalid
                fi ;;
            1/ERROR|1/+CME\ ERROR:*|1/COMMAND\ NOT\ SUPPORT*)
                cell_status=error
                read_sim_status "$response" ;;
        esac
    fi
    if [[ $cell_status == ok ]] && response=$(at 'AT+ZCAINFO?'); then
        ca_raw=$(at_record "$response" +ZCAINFO) || ca_raw=''
    fi
    return 0
}

# Qualcomm measurement lists: $QCRSRP/$QCRSRQ: PCI,EARFCN,"value",...
# Values are zero-padded, such as "-097.30". Print plain JSON numbers.
signal_value() {
    [[ $1 =~ ^\"?(-?)0*([0-9]{1,3})(\.[0-9]{1,2})?\"?$ ]] || return 1
    printf '%s%s%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
}

# Print "EARFCN PCI value" rows. An empty record means no measured cells.
measurement_rows() {
    local record=${1#*:} i pci freq value
    local -a fields=()
    record=${record//[[:space:]]/}
    [[ -n $record ]] || return 0
    [[ $record != *, ]] || return 1
    IFS=, read -ra fields <<< "$record"
    (( ${#fields[@]} % 3 == 0 && ${#fields[@]} <= 192 )) || return 1
    for ((i = 0; i < ${#fields[@]}; i += 3)); do
        [[ ${fields[i]} =~ ^[0-9]{1,3}$ && ${fields[i+1]} =~ ^[0-9]{1,5}$ ]] || return 1
        pci=$((10#${fields[i]})) freq=$((10#${fields[i+1]}))
        valid_cell "$freq" "$pci" && value=$(signal_value "${fields[i+2]}") || return 1
        printf '%d %d %s\n' "$freq" "$pci" "$value"
    done
}

# Read-only and optional. A port that rejects the combined query gets RSRP
# alone, then no further neighbor queries until USB re-enumeration.
declare -A neighbor_queries=()
sample_neighbors() {
    local mode=${neighbor_queries[$TTY]:-combined} response rc=0 record rows='' freq pci value quality out='' count=0
    local -A rsrq=() seen=()
    case $mode in
        combined) response=$(at 'AT$QCRSRP?;$QCRSRQ?') || rc=$? ;;
        rsrp) response=$(at 'AT$QCRSRP?') || rc=$? ;;
        *) neighbors_json=''; return 0 ;;
    esac
    if (( rc == 1 )) && [[ $response == ERROR || $response == '+CME ERROR'* || $response == 'COMMAND NOT SUPPORT'* ]]; then
        if [[ $mode == combined ]]; then neighbor_queries[$TTY]=rsrp; else neighbor_queries[$TTY]=none; fi
        sample_neighbors
        return
    fi
    (( rc == 0 )) || return 1
    if [[ $response == *'$QCRSRP:'* ]]; then
        record=$(at_record "$response" '$QCRSRP') && rows=$(measurement_rows "$record") || return 1
    fi
    if [[ $mode == combined ]] && record=$(at_record "$response" '$QCRSRQ') &&
        quality=$(measurement_rows "$record"); then
        while read -r freq pci value; do
            [[ -z $freq ]] || rsrq[$freq/$pci]=$value
        done <<< "$quality"
    fi
    while read -r freq pci value; do
        [[ -n $freq && -z ${seen[$freq/$pci]:-} ]] || continue
        seen[$freq/$pci]=1
        out+="${out:+,}{\"earfcn\":$freq,\"pci\":$pci,\"rsrp\":$value,\"rsrq\":${rsrq[$freq/$pci]:-null}}"
        (( ++count < 32 )) || break
    done <<< "$rows"
    neighbors_json=$out
}

# 3GPP TS 27.007, +CPIN and numeric/verbose +CME ERROR results.
read_sim_status() {
    local line=${1^^}
    case "${line//[[:space:]]/}" in
        +CPIN:READY) sim_status=ready ;;
        +CMEERROR:10|+CMEERROR:SIMNOTINSERTED) sim_status=missing ;;
        +CPIN:SIMPIN|+CMEERROR:11|+CMEERROR:SIMPINREQUIRED) sim_status=pin ;;
        +CPIN:SIMPUK|+CMEERROR:12|+CMEERROR:SIMPUKREQUIRED) sim_status=puk ;;
        +CMEERROR:14|+CMEERROR:SIMBUSY) sim_status=busy ;;
        +CMEERROR:13|+CMEERROR:15|+CMEERROR:SIMFAILURE|+CMEERROR:SIMWRONG) sim_status=failure ;;
    esac
}

sim_blocked() { [[ $sim_status != ready && $sim_status != unknown ]]; }

# Read-only diagnostics on a degraded connection. Only retain enums, never
# raw registration data (which can include location and cell identifiers).
diagnose_registration() {
    local response line rc=0 re='^\+CEREG:[[:space:]]*[0-9]+,[[:space:]]*([0-9]+)(,|$)'
    sim_blocked && return 0
    response=$(at 'AT+CPIN?') || rc=$?
    case $rc in
        0) line=$(at_record "$response" +CPIN) || line='' ;;
        1) line=$(at_record "$response" '+CME ERROR') || line='' ;;
        *) return 0 ;;
    esac
    read_sim_status "$line"
    sim_blocked && return 0
    response=$(at 'AT+CEREG?') && line=$(at_record "$response" +CEREG) && [[ $line =~ $re ]] || return 0
    case ${BASH_REMATCH[1]} in
        0) registration=unregistered ;;
        1) registration=home ;;
        2) registration=searching ;;
        3) registration=denied ;;
        5) registration=roaming ;;
        8) registration=emergency ;;
    esac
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
    local i
    for ((i=0; i<12; ++i)); do
        if network_status && [[ $link == false ]]; then
            return 0
        fi
        sleep 1
    done
    return 1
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

probe_targets=(1.1.1.1 2606:4700:4700::1111 9.9.9.9)

valid_probe_target() {
    local ip=$1 octet='(0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])' group='[0-9a-fA-F]{1,4}'
    local -a groups=()
    if [[ $ip != *:* ]]; then
        [[ $ip =~ ^$octet(\.$octet){3}$ ]]
    elif [[ $ip == *::* ]]; then
        [[ $ip =~ ^($group(:$group)*)?::($group(:$group)*)?$ ]] || return 1
        IFS=' :' read -ra groups <<< "${ip/::/ }"
        (( ${#groups[@]} < 8 ))
    else
        [[ $ip =~ ^$group(:$group){7}$ ]]
    fi
}

load_probe_targets() {
    local raw ip
    local -a targets=()
    raw=$(uci -q get mf289f_celllock.modem.probe) || return 0
    read -ra targets <<< "$raw"
    (( ${#targets[@]} && ${#targets[@]} <= 4 )) || return 0
    # Keep DNS, URLs and command options out of the LTE health check.
    for ip in "${targets[@]}"; do valid_probe_target "$ip" || return 0; done
    probe_targets=("${targets[@]}")
}

ping_probe() {
    ping -I "$l3" -c 1 -W 1 "$1" >/dev/null 2>&1
}

tcp_probe() {
    local host=$1 remote
    [[ $host != *:* ]] || host="[$host]"
    # A completed TCP connection suffices even if TLS or HTTP then fails.
    # Force the LTE device, disable proxies and ignore per-user curl settings.
    remote=$(curl -q --interface "if!$l3" --noproxy '*' --max-time 2 --silent --head \
        --output /dev/null --write-out '%{remote_ip}' "https://$host/") || :
    [[ -n $remote ]]
}

# Bound the cost of a failed round independently of the number of targets.
# Reap every child before releasing any inherited modem locks.
probe_round() {
    local probe=$1 ip pid rc=1
    local -a jobs=()
    shift
    for ip in "$@"; do
        "$probe" "$ip" &
        jobs+=("$!")
    done
    for pid in "${jobs[@]}"; do
        if wait "$pid"; then rc=0; fi
    done
    return "$rc"
}

reachable() {
    link_up || return 1
    ping_probe "${probe_targets[0]}" ||
        probe_round ping_probe "${probe_targets[@]:1}" ||
        probe_round tcp_probe "${probe_targets[@]}"
}

# One lock order for cell changes, reconnects and non-disruptive band updates.
# Called in a subshell so descriptors close even on an early return.
lock_operations() {
    exec 7>/var/lock/mf289f-celllock-op.lock || return 1
    flock -w 3 7 || return 1
    exec 8>/var/lock/lte-reconnect.lock || return 1
    flock -w 5 8
}

lock_modem() {
    lock_operations || return 1
    exec 9>/var/lock/qmi.lock || return 1
    flock -w 5 9 || return 1
    same_binding && network_status && ! legacy_active && firmware_allowed &&
        [[ $(modem_firmware) == "$firmware" ]]
}

iface_up() {
    same_binding network && timeout -k 1 10 ifup "$iface" >/dev/null 2>&1
}

# netifd owns QMI while connecting. Only ask netifd to stop a verified,
# still-pending setup. Do not wait on its QMI lock or talk to the modem.
cancel_setup() (
    local up pending dev
    lock_operations && ! legacy_active && same_binding network || return 1
    netifd_status "$iface" && [[ $up == false && $pending == true ]] || return 1
    trap 'iface_up' EXIT
    timeout -k 1 10 ifdown "$iface" >/dev/null 2>&1 || return 1
    wait_lte_down && same_binding network || return 1
    trap - EXIT
)

# One guarded disconnect path for trials, rollback, unlock and manual refresh.
# If teardown times out, bring the interface back without touching the radio.
cycle_lte() (
    local before=$1 after=$2 seen result=0
    valid_list "$before" && valid_list "$after" || return 1
    lock_modem || return 1
    seen=$(nas d700) && [[ $seen == "$before" ]] || return 1
    if [[ ${3:-} == emergency ]] && reachable; then return 2; fi
    same_binding && network_status || return 1
    trap 'iface_up' EXIT
    if [[ ${3:-} != stopped || $link == true ]]; then
        timeout -k 1 10 ifdown "$iface" >/dev/null 2>&1 || return 1
    fi
    wait_lte_down && same_binding || return 1
    trap 'radio 1; wait_camp; iface_up' EXIT
    radio 4 && sleep 2 || return 1
    if [[ $before != "$after" ]]; then
        same_binding && network_status && [[ $link == false ]] &&
            nas af00 "$after" && [[ $(nas d700) == "$after" ]] || result=1
    fi
    radio 1 || return 1
    wait_camp
    trap - EXIT
    iface_up || return 1
    return "$result"
)

change_cell() { cycle_lte "$@"; }

reconnect_lte() {
    [[ $1 != 00 ]] && cycle_lte "$1" "$1"
}
