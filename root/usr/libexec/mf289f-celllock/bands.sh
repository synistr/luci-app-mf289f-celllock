# QMI masks are eight little-endian bytes. Only the selected bit may change.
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

# Downlink EARFCNs for the bands reported by the tested B05 (3GPP TS 36.101,
# table 5.7.3-1). B32 is supplemental downlink only. No carrier/site defaults.
band_plan=('1 0 599' '3 1200 1949' '7 2750 3449' '8 3450 3799'
           '20 6150 6449' '28 9210 9659' '32 9920 10359' '38 37750 38249')

valid_mask() {
    [[ $1 =~ ^[a-f0-9]{16}$ && $1 != 0000000000000000 ]]
}

known_band() {
    local row
    for row in "${band_plan[@]}"; do
        [[ ${row%% *} == "$1" ]] && return 0
    done
    return 1
}

has_band() {
    local offset bit
    valid_mask "$1" && known_band "$2" || return 1
    offset=$((2 * (($2 - 1) / 8)))
    bit=$((($2 - 1) % 8))
    (( 16#${1:offset:2} & (1 << bit) ))
}

primary_band() {
    local freq row number low high
    valid_list "$1" && [[ $1 != 00 ]] || return 1
    freq=$((16#${1:8:2}${1:6:2}))
    for row in "${band_plan[@]}"; do
        read -r number low high <<<"$row"
        if (( freq >= low && freq <= high )); then
            [[ $number != 32 ]] || return 1
            echo "$number"
            return
        fi
    done
    return 1
}

# One policy is either "-" or saved-mask:extra-band. Never accept a raw
# replacement mask from the UI, the terminal or the persistent record.
extra_mask() {
    local mask=${1%:*} band=${1##*:} offset bit
    valid_mask "$mask" && known_band "$band" && ! has_band "$mask" "$band" || return 1
    offset=$((2 * ((band - 1) / 8)))
    bit=$(((band - 1) % 8))
    printf '%s%02x%s' "${mask:0:offset}" "$((16#${mask:offset:2} | (1 << bit)))" "${mask:offset+2}"
}

valid_policy() {
    local primary
    primary=$(primary_band "$2") && has_band "${1%:*}" "$primary" &&
        extra_mask "$1" >/dev/null
}

# One source of truth for both the form and the server-side guard.
bands_json() {
    local row number low high allowed sep=''
    for row in "${band_plan[@]}"; do
        read -r number low high <<<"$row"
        allowed=null
        if valid_mask "$saved"; then
            if has_band "$saved" "$number"; then allowed=true; else allowed=false; fi
        fi
        printf '%s{"band":%d,"low":%d,"high":%d,"saved":%s,"primary":%s}' \
            "$sep" "$number" "$low" "$high" "$allowed" "$([[ $number == 32 ]] && echo false || echo true)"
        sep=,
    done
}

# Only take ownership if both masks agree or the running worker already
# owns precisely this temporary mask.
can_extend() {
    valid_mask "$saved" && { [[ $active == "$saved" ]] ||
        [[ ${policy%:*} == "$saved" && $active == "$(extra_mask "$policy")" ]]; }
}

write_mask() (
    local from=$1 to=$2 original=${policy%:*}
    lock_modem && [[ $(saved_mask) == "$original" && $(nas 3400) == "$from" ]] || return 1
    if [[ $to != "$original" ]]; then
        valid_policy "$policy" "$target" && [[ $to == "$(extra_mask "$policy")" && $(nas d700) == "$target" ]] &&
            [[ $(serving_cell "$(at 'AT+ZCELLINFO?')") == "$target" ]] && link_up && reachable || return 1
    fi
    nas 3300 "$to" && [[ $(nas 3400) == "$to" ]]
)

# Restore only a temporary mask we own. Never replace a new user preference.
release_band() {
    [[ $policy != - ]] || return 0
    [[ -n $active ]] || return 1
    [[ $active == "$(extra_mask "$policy")" ]] || return 0
    [[ -n $saved ]] || return 1
    [[ $saved == "${policy%:*}" ]] || return 0
    write_mask "$active" "$saved" || return 1
    active=$saved
    event band_off
}

# Sub-second carrier refresh: toggle temporary mask (plus -> saved -> plus)
# to trigger a NAS TAU and fresh blind SCell assignment without disconnecting LTE.
refresh_band() {
    local plus try pause=${refresh_pause:-2}
    [[ $policy != - && $current == "$target" && $serving == "$target" && $online == true ]] || return 1
    plus=$(extra_mask "$policy") || return 1
    [[ $saved == "${policy%:*}" && $active == "$plus" ]] || return 1
    write_mask "$plus" "$saved" || return 1
    active=$saved
    (( pause > 0 )) && sleep "$pause"
    for try in 1 2 3; do
        if write_mask "$saved" "$plus"; then
            active=$plus
            return 0
        fi
        (( pause > 0 )) && sleep "$pause"
    done
    return 1
}

reconcile_band() {
    [[ $policy != - ]] || return 0
    # A missing AT reply or a failed probe is inconclusive. Keep an existing
    # temporary band through transient failures, never add one on bad data.
    # A positively identified different cell still requires immediate release.
    if [[ $kind == managed && $current == "$target" && ( -z $serving || $serving == "$target" ) &&
          ( -z $serving || $online != true ) ]]; then
        (( band_unhealthy_since > 0 )) || band_unhealthy_since=$now
        (( now - band_unhealthy_since >= 30 )) || return 0
    else
        band_unhealthy_since=0
    fi
    if [[ $current != "$target" || $serving != "$target" || $online != true ]]; then
        release_band
        return
    fi
    local plus
    plus=$(extra_mask "$policy") || return 1
    [[ $saved == "${policy%:*}" ]] || return 1
    [[ $active != "$plus" ]] || return 0
    [[ $active == "$saved" ]] && write_mask "$saved" "$plus" || return 1
    active=$plus
    event band_on
}
