# Saved cells for the LuCI list and the CLI. They never touch the modem.
# Each cell is a "cell" section named cell_<EARFCN>_<PCI> in mf289f_celllock.
# Requires valid_cell from modem.sh.
max_cells=20
cells_lock=/var/lock/mf289f-celllock-cells.lock

# Up to 64 bytes. JSON output needs no escaping without quotes, backslashes
# and control characters.
valid_cell_name() {
    local LC_ALL=C
    (( ${#1} <= 64 )) && [[ $1 != *[[:cntrl:]\"\\]* ]]
}

saved_cell_sections() {
    uci -q show mf289f_celllock | sed -n 's/^mf289f_celllock\.\(cell_[0-9]*_[0-9]*\)=cell$/\1/p'
}

# Skip hand-edited entries that do not match their section name.
saved_cells_json() {
    local section freq pci name sep='' count=0
    while read -r section; do
        [[ -n $section ]] || continue
        freq=$(uci -q get "mf289f_celllock.$section.earfcn") &&
            pci=$(uci -q get "mf289f_celllock.$section.pci") || continue
        valid_cell "$freq" "$pci" && [[ $section == "cell_${freq}_$pci" ]] || continue
        name=$(uci -q get "mf289f_celllock.$section.name") || name=''
        valid_cell_name "$name" || name=''
        printf '%s{"earfcn":%d,"pci":%d,"name":"%s"}' "$sep" "$freq" "$pci" "$name"
        sep=,
        (( ++count < max_cells )) || break
    done < <(saved_cell_sections)
}

# Stage in a private directory and commit only this package. LuCI keeps
# pending changes per session, so they stay pending. libuci still reads
# /tmp/.uci, so uncommitted uci command changes to this file are committed too.
# Returns 2 invalid, 3 busy, 4 full, 1 storage.
change_cell_list() (
    local action=$1 freq=$2 pci=$3 name=${4:-} section staging
    valid_cell "$freq" "$pci" && valid_cell_name "$name" || return 2
    section=cell_${freq}_$pci
    exec 9>"$cells_lock" && flock -w 5 9 || return 3
    staging=$(mktemp -d) || return 1
    trap 'rm -rf "$staging"' EXIT
    if [[ $action == remove ]]; then
        uci -q get "mf289f_celllock.$section" >/dev/null || return 0
        uci -q -t "$staging" delete "mf289f_celllock.$section" &&
            uci -q -t "$staging" commit mf289f_celllock || return 1
        ! uci -q get "mf289f_celllock.$section" >/dev/null
        return
    fi
    if ! uci -q get "mf289f_celllock.$section" >/dev/null &&
        (( $(saved_cell_sections | wc -l) >= max_cells )); then
        return 4
    fi
    uci -q -t "$staging" set "mf289f_celllock.$section=cell" &&
        uci -q -t "$staging" set "mf289f_celllock.$section.earfcn=$freq" &&
        uci -q -t "$staging" set "mf289f_celllock.$section.pci=$pci" || return 1
    if [[ -n $name ]]; then
        uci -q -t "$staging" set "mf289f_celllock.$section.name=$name" || return 1
    elif uci -q get "mf289f_celllock.$section.name" >/dev/null; then
        uci -q -t "$staging" delete "mf289f_celllock.$section.name" || return 1
    fi
    uci -q -t "$staging" commit mf289f_celllock &&
        [[ $(uci -q get "mf289f_celllock.$section.earfcn") == "$freq" &&
           $(uci -q get "mf289f_celllock.$section.pci") == "$pci" &&
           $(uci -q get "mf289f_celllock.$section.name") == "$name" ]]
)

cells_reply() {
    local rc=0
    if [[ $1 != list ]]; then change_cell_list "$@" || rc=$?; fi
    case $rc in
        0) printf '{"cells":[%s]}\n' "$(saved_cells_json)" ;;
        2) echo '{"error":"invalid"}' ;;
        3) echo '{"error":"busy"}' ;;
        4) echo '{"error":"full"}' ;;
        *) echo '{"error":"cells_failed"}' ;;
    esac
}
