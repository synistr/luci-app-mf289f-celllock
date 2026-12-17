# QMI masks are eight little-endian bytes. Keep all bits except B3 untouched.
mask_hex() {
    local m=$1 i
    [[ $m =~ ^[a-f0-9]{16}$ ]] || return 1
    for ((i=14; i>=0; i-=2)); do printf '%s' "${m:i:2}"; done
}

saved_mask() {
    local value re='[+]ZNLOCKBAND:[[:space:]]*([[:xdigit:]]{1,16}),'
    value=$(at 'AT+ZNLOCKBAND?') && [[ $value =~ $re ]] || return 1
    printf -v value '%016s' "${BASH_REMATCH[1],,}"
    mask_hex "${value// /0}"
}

valid_base() {
    [[ $1 =~ ^[a-f0-9]{16}$ && $1 != 0000000000000000 ]] && (( (16#${1:0:2} & 4) == 0 ))
}

with_b3() {
    valid_base "$1" || return 1
    printf '%02x%s' "$((16#${1:0:2} | 4))" "${1:2}"
}

non_b3() {
    local freq
    valid_list "$1" && [[ $1 != 00 ]] || return 1
    freq=$((16#${1:8:2}${1:6:2}))
    (( freq < 1200 || freq > 1949 ))
}

# Require both masks to agree before taking ownership. A running trial or
# managed lock may already have the exact temporary value that we requested.
b3_available() {
    valid_base "$saved" && { [[ $active == "$saved" ]] ||
        [[ $base == "$saved" && $active == "$(with_b3 "$base")" ]]; }
}

write_mask() (
    local from=$1 to=$2
    lock_modem && [[ $(saved_mask) == "$base" && $(nas 3400) == "$from" ]] || return 1
    if [[ $to != "$base" ]]; then
        [[ $to == "$(with_b3 "$base")" && $(nas d700) == "$target" ]] &&
            non_b3 "$target" && [[ $(serving_cell "$(at 'AT+ZCELLINFO?')") == "$target" ]] &&
            link_up && reachable || return 1
    fi
    nas 3300 "$to" && [[ $(nas 3400) == "$to" ]]
)

# Restore only a temporary mask we own. Never replace a new user preference.
release_b3() {
    [[ $base != - ]] || return 0
    [[ -n $active ]] || return 1
    [[ $active == "$(with_b3 "$base")" ]] || return 0
    [[ -n $saved ]] || return 1
    [[ $saved == "$base" ]] || return 0
    write_mask "$active" "$base" || return 1
    active=$base
    event b3_off
}

reconcile_b3() {
    [[ $base != - ]] || return 0
    if [[ $current != "$target" || $serving != "$target" || $online != true ]]; then
        release_b3
        return
    fi
    local plus
    plus=$(with_b3 "$base") || return 1
    [[ $saved == "$base" ]] || return 1
    [[ $active != "$plus" ]] || return 0
    [[ $active == "$base" ]] && write_mask "$base" "$plus" || return 1
    active=$plus
    event b3_on
}
