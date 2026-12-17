# Test fixture mounted into a disposable container with no network or radio.
compatible() { return 0; }
legacy_active() { return 1; }
link_up() { return 0; }
reachable() { [[ ! -e /tmp/down ]]; }
at() {
    case "$1" in
      'AT+CGMR') cat /tmp/simfw ;;
      'AT+ZNLOCKBAND?') echo '+ZNLOCKBAND: 20880800c1,2000000400380' ;;
      'AT+ZCELLINFO?') echo '+ZCELLINFO: 10000, 110, LTE B1, 100' ;;
      'AT+ZCAINFO?') echo '+ZCAINFO: 110, 1, 42, 100, 20.0; 210, 2, 28, 9460, 10.0;' ;;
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
change_cell() { [[ $1 == "$(cat /tmp/simcell)" ]] && echo "$2" > /tmp/simcell; }
resume_lte() { return 0; }
