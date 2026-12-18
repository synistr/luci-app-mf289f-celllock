# Test fixture mounted into a disposable container with no network or radio.
refresh_pause=0
compatible() { return 0; }
legacy_active() { return 1; }
lte_pending() { [[ -e /tmp/pending ]]; }
link_up() { return 0; }
rx_bytes() { [[ -r /tmp/simrx ]] && cat /tmp/simrx || return 1; }
reachable() { [[ ! -e /tmp/down ]]; }
at() {
    case "$1" in
      'AT+CGMR') cat /tmp/simfw ;;
      'AT+ZNLOCKBAND?') echo '+ZNLOCKBAND: 20880800c1,2000000400380' ;;
      'AT+ZCELLINFO?') echo '+ZCELLINFO: 10000, 110, LTE B1, 100' ;;
      'AT+ZCAINFO?')
        if [[ -r /tmp/simca ]]; then cat /tmp/simca
        else echo '+ZCAINFO: 110, 1, 42, 100, 20.0; 210, 2, 28, 9460, 10.0;'; fi ;;
      *) return 1 ;;
    esac
}
nas() {
    case "$1" in
        d700) cat /tmp/simcell ;;
        3400) cat /tmp/simmask ;;
        3300) echo "$2" > /tmp/simmask ;;
        *) return 1 ;;
    esac
}
nas_pair() {
    local cl mask
    cl=$(nas d700) || return 1
    mask=$(nas 3400) || mask=''
    printf '%s %s\n' "$cl" "$mask"
}
change_cell() { [[ $1 == "$(cat /tmp/simcell)" ]] && echo "$2" > /tmp/simcell; }
reconnect_lte() { [[ $1 == "$(cat /tmp/simcell)" ]] && echo 1 >> /tmp/reconnects; }
resume_lte() { return 0; }
