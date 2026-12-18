# Resolve the OpenWrt QMI interface and all ports of a single USB modem.
# Names from UCI/sysfs are data only. Only validated names reach ubus, JSON or ifup.
sys=/sys devdir=/dev board_file=/tmp/sysinfo/board_name
iface='' QMI='' TTY='' netdev='' l3='' control='' usb_id='' instance=''
preferred_iface='' preferred_tty='' owner_usb=''
interfaces=() ports=() peers=()

valid_iface() { [[ $1 =~ ^[a-zA-Z0-9_][a-zA-Z0-9_-]*$ ]]; }
valid_netdev() { [[ $1 =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,14}$ ]]; }
valid_selection() {
    { [[ $1 == - ]] || valid_iface "$1"; } &&
        [[ $2 == - || $2 =~ ^/dev/tty(USB|ACM)[0-9]+$ ]]
}
char_device() { [[ -c $1 ]]; }

# Like netifd's qmi protocol, prefer a physical devpath to a device alias.
# If the configured port is absent, never fall back to another USB device.
qmi_device() {
    local section=$1 path node found=''
    path=$(uci -q get "network.$section.devpath") || path=''
    if [[ -n $path ]]; then
        [[ $path == "$sys/"* ]] && path=$(readlink -f "$path") && [[ $path == "$sys/"* ]] || return 1
        for node in "$path"/usbmisc/cdc-wdm* "$path"/*/usbmisc/cdc-wdm*; do
            [[ -d $node ]] || continue
            [[ -z $found ]] || return 1
            found="$devdir/${node##*/}"
        done
    else
        path=$(uci -q get "network.$section.device") || return 1
        [[ $path == "$devdir/"* ]] && found=$(readlink -f "$path") || return 1
    fi
    [[ ${found##*/} =~ ^cdc-wdm[0-9]+$ && ${found%/*} == "$devdir" ]] &&
        char_device "$found" || return 1
    printf '%s\n' "$found"
}

# Match the USB function, not just the first wwan or cdc-wdm node.
find_qmi() {
    local names name node fn usb vendor product address driver path disabled error=no_qmi matches=0
    local -A parents=()
    [[ -r $board_file && $(<"$board_file") == zte,mf289f ]] || { reason=unsupported; return 1; }
    names=$(uci -q show network | sed -n "s/^network\.\([A-Za-z0-9_-]*\)\.proto='qmi'$/\1/p") ||
        { reason=network_unavailable; return 1; }
    while read -r name; do
        valid_iface "$name" && [[ $(uci -q get "network.$name") == interface &&
            $(uci -q get "network.$name.proto") == qmi ]] || continue
        disabled=$(uci -q get "network.$name.disabled") || disabled=''
        case "$disabled" in 1|yes|true|on) continue ;; esac
        [[ $error != no_qmi ]] || error=no_control
        node=$(qmi_device "$name") || continue
        fn=$(readlink -f "$sys/class/usbmisc/${node##*/}/device") || continue
        usb=${fn%/*}
        [[ -r $usb/idVendor && -r $usb/idProduct && -r $usb/devnum ]] || continue
        vendor=$(<"$usb/idVendor") product=$(<"$usb/idProduct") address=$(<"$usb/devnum")
        driver=$(readlink -f "$fn/driver") || driver=''
        [[ $vendor == 19d2 && $product =~ ^[0-9a-f]{4}$ && ${driver##*/} == qmi_wwan ]] ||
            { error=wrong_modem; continue; }
        [[ ${usb##*/} =~ ^[0-9]+-[0-9.]+$ && $address =~ ^[0-9]+$ ]] || continue
        parents[$name]="${usb##*/}:$vendor:$product"
        if [[ -n $owner_usb && $owner_usb != "${parents[$name]}" ]]; then error=modem_changed; continue; fi
        interfaces+=("$name")
        [[ -z $preferred_iface || $preferred_iface == "$name" ]] || continue
        (( ++matches ))
        iface=$name QMI=$node control=$fn usb_id=${parents[$name]} instance=$address
    done <<< "$names"
    if (( matches != 1 )); then
        iface='' QMI='' control='' usb_id='' instance=''
        if (( matches > 1 )); then reason=multiple_qmi
        elif [[ -n $preferred_iface && $error != modem_changed ]]; then reason=missing_interface
        else reason=$error; fi
        return 1
    fi
    for name in "${interfaces[@]}"; do
        if [[ $name != "$iface" && ${parents[$name]} == "$usb_id" ]]; then peers+=("$name"); fi
    done
    for path in "$control"/net/*; do
        [[ -d $path ]] && valid_netdev "${path##*/}" || continue
        [[ -z $netdev ]] || { reason=no_netdev; return 1; }
        netdev=${path##*/}
    done
    [[ -n $netdev && $sys/class/net/$netdev -ef $control/net/$netdev ]] || { reason=no_netdev; return 1; }
}

# Restrict candidates to serial functions on this exact USB parent. On the MF289F
# the AT function precedes the modem data port, regardless of ttyUSB numbering.
# Never probe the diagnostic function or another device's serial port.
find_ports() {
    local usb=${control%/*} path name fn desc number qnum score
    local -a ranked=()
    [[ -r $control/bInterfaceNumber ]] || { reason=no_at; return 1; }
    qnum=$(<"$control/bInterfaceNumber")
    [[ $qnum =~ ^[[:xdigit:]]{2}$ ]] || { reason=no_at; return 1; }
    for path in "$sys"/class/tty/tty{USB,ACM}*; do
        name=${path##*/}
        [[ $name =~ ^tty(USB|ACM)[0-9]+$ ]] && char_device "$devdir/$name" || continue
        fn=$(readlink -f "$path/device") || continue
        [[ ${fn##*/} != "$name" ]] || fn=${fn%/*}
        [[ ${fn%/*} == "$usb" && -r $fn/bInterfaceNumber ]] || continue
        number=$(<"$fn/bInterfaceNumber")
        [[ $number =~ ^[[:xdigit:]]{2}$ ]] || continue
        desc=''
        [[ ! -r $fn/interface ]] || desc=$(<"$fn/interface")
        case "${desc^^}" in
            *DIAG*|*NMEA*|*GPS*|*DEBUG*|*QCDM*) continue ;;
            AT|*' AT'*|AT' '*) score=0 ;;
            *)
                if (( 16#$number == 16#$qnum - 2 )); then score=1
                elif (( 16#$number == 16#$qnum - 1 )); then score=2
                else continue; fi ;;
        esac
        ranked[score*256+16#$number]="$devdir/$name"
    done
    ports=("${ranked[@]}")
    (( ${#ports[@]} )) || { reason=no_at; return 1; }
    [[ -z $preferred_tty || " ${ports[*]} " == *" $preferred_tty "* ]] || { reason=missing_port; return 1; }
}

discover() {
    iface='' QMI='' TTY='' netdev='' l3='' control='' usb_id='' instance=''
    interfaces=() ports=() peers=()
    preferred_iface=$(uci -q get mf289f_celllock.modem.interface) || preferred_iface=''
    preferred_tty=$(uci -q get mf289f_celllock.modem.at_port) || preferred_tty=''
    if ! valid_selection "${preferred_iface:--}" "${preferred_tty:--}"; then
        preferred_iface='' preferred_tty='' reason=invalid_selection
        return 1
    fi
    find_qmi && find_ports
}

# Some serial functions answer CGMR but lack the vendor cell commands. Prefer
# a verified cell report. Keep a revision-verified port for offline recovery.
identify() {
    local port previous=${1:-} failure=unidentified fallback='' revision='' status='' sim='' rank=0 best=0
    local -a candidates=()
    # Keep a working fallback port while this USB instance is present.
    for port in "${ports[@]}"; do
        [[ -z $preferred_tty || $port == "$preferred_tty" ]] || continue
        if [[ $port == "$previous" ]]; then candidates=("$port" "${candidates[@]}")
        else candidates+=("$port"); fi
    done
    for port in "${candidates[@]}"; do
        TTY=$port
        firmware=$(modem_firmware) || {
            case $? in
                75) failure=at_busy ;;
                2) [[ $failure == at_busy ]] || failure=at_timeout ;;
            esac
            continue
        }
        if [[ ${firmware^^} != *MF289F* && ( $usb_id != *:1432 || ${firmware^^} =~ MF[0-9]{3} ) ]]; then
            reason=wrong_modem
            return 1
        fi
        sample_cell || { failure=at_busy; continue; }
        case "$cell_status" in
            ok) return 0 ;;
            empty) rank=5 ;;
            error) rank=4 ;;
            invalid) rank=3 ;;
            timeout) rank=2 ;;
            *) rank=1 ;;
        esac
        # A specific SIM fault is more informative than a generic empty OK.
        if sim_blocked; then rank=6; fi
        if (( rank > best )); then
            fallback=$TTY revision=$firmware status=$cell_status sim=$sim_status best=$rank
        fi
    done
    if [[ -n $fallback ]]; then
        TTY=$fallback firmware=$revision cell_status=$status sim_status=$sim
        return 0
    fi
    TTY='' firmware='' reason=$failure
    return 1
}

# Include the bus address so even removal/re-enumeration at the same USB port
# invalidates a request in flight. The recovery record only pins the stable port.
binding() { printf '%s' "$iface/$usb_id/$instance/$QMI/$netdev/${1-$TTY}"; }

same_binding() (
    local expected port=$TTY
    # Stopping a stuck netifd setup must not require opening an AT port.
    if [[ ${1:-} == network ]]; then port=''; else [[ -n $port ]] || return 1; fi
    expected=$(binding "$port")
    discover && [[ $(binding "$port") == "$expected" ]] || return 1
    [[ -z $port || ( " ${ports[*]} " == *" $port "* && ( -z $preferred_tty || $port == "$preferred_tty" ) ) ]] || return 1
    # Check the freshly discovered list here, before this subshell exits.
    peers_idle
)

# Read into the caller's local up, pending and dev variables. A missing or
# malformed ubus reply does not mean that the interface is down.
netifd_status() {
    local reply fields proto
    reply=$(ubus -t 3 call "network.interface.$1" status 2>/dev/null) || return 1
    # jsonfilter exits 1 when the optional l3_device is absent on a down link.
    fields=$(jsonfilter -s "$reply" -e '@.up' -e '@.pending' -e '@.proto' -e '@.l3_device' 2>/dev/null) || :
    { read -r up; read -r pending; read -r proto; read -r dev; } <<< "$fields" || :
    [[ $proto == qmi && $up =~ ^(true|false)$ && $pending =~ ^(true|false)$ ]]
}

peers_idle() {
    local peer up pending dev
    for peer in "${peers[@]}"; do
        netifd_status "$peer" && [[ $up == false && $pending == false ]] ||
            { reason=shared_modem; return 1; }
    done
}

# Verify the selected connection and any other profile on the same modem.
# An L3 child (e.g. QMAP) must be stacked on the chosen USB function.
network_status() {
    local up pending dev
    link=false pending_lte=false l3=''
    peers_idle || return 1
    netifd_status "$iface" || { reason=network_unavailable; return 1; }
    pending_lte=$pending
    [[ $pending == false ]] || { reason=network_pending; return 1; }
    [[ $up == true ]] || return 0
    valid_netdev "$dev" && [[ -d $sys/class/net/$dev &&
        ( $dev == "$netdev" || $sys/class/net/$dev/lower_$netdev -ef $control/net/$netdev ) ]] ||
        { reason=wrong_link; return 1; }
    link=true l3=$dev
}

link_up() { network_status && [[ $link == true ]]; }

rx_bytes() {
    [[ -n $l3 && -r $sys/class/net/$l3/statistics/rx_bytes ]] || return 1
    cat "$sys/class/net/$l3/statistics/rx_bytes" 2>/dev/null
}

# Refuse to open a stale path after USB re-enumeration.
same_usb() {
    local usb=${control%/*}
    [[ -n $control && -r $usb/devnum && $(<"$usb/devnum") == "$instance" &&
       $sys/class/usbmisc/${QMI##*/}/device -ef $control ]] && char_device "$QMI"
}

# Only names from this discovery result can be pinned. "-" means auto.
# Use a private UCI staging directory and only commit our own configuration.
save_selection() (
    local name=$1 port=$2 key value
    valid_selection "$name" "$port" || return 1
    [[ $name == - || " ${interfaces[*]} " == *" $name "* ]] &&
        [[ $port == - || ( " ${ports[*]} " == *" $port "* && ( $name == - || $name == "$iface" ) ) ]] ||
        return 1
    trap 'rm -f "$run/mf289f_celllock"' EXIT
    for key in interface at_port; do
        if [[ $key == interface ]]; then value=$name; else value=$port; fi
        if [[ $value == - ]]; then
            if uci -q -t "$run" get "mf289f_celllock.modem.$key" >/dev/null; then
                uci -q -t "$run" delete "mf289f_celllock.modem.$key" || return 1
            fi
        else
            uci -q -t "$run" set "mf289f_celllock.modem.$key=$value" || return 1
        fi
    done
    uci -q -t "$run" commit mf289f_celllock &&
        [[ $(uci -q get mf289f_celllock.modem.interface) == "${name#-}" &&
           $(uci -q get mf289f_celllock.modem.at_port) == "${port#-}" ]]
)

# These identifiers are constrained to the portable names checked above.
names_json() {
    local sep='' name
    for name in "$@"; do printf '%s"%s"' "$sep" "$name"; sep=,; done
}

device_json() {
    printf '"interface":"%s","qmi":"%s","atPort":"%s","netDevice":"%s","l3Device":"%s",' \
        "$iface" "$QMI" "$TTY" "$netdev" "$l3"
    printf '"interfaces":[%s],"atPorts":[%s],"preferredInterface":"%s","preferredPort":"%s",' \
        "$(names_json "${interfaces[@]}")" "$(names_json "${ports[@]}")" "$preferred_iface" "$preferred_tty"
}
