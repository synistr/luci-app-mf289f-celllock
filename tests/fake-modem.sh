# Test fixture mounted into a disposable container with no network or radio.
refresh_pause=0
sys=/tmp/test-sys
char_device() { [[ $1 == /dev/cdc-wdm3 || $1 =~ ^/dev/ttyUSB[678]$ ]]; }
legacy_active() { return 1; }
ubus() {
    if [[ $* == '-t 3 call network.interface.spare status' ]]; then
        echo '{"up":false,"pending":false,"proto":"qmi"}'
        return
    fi
    [[ $* == '-t 3 call network.interface.mobile_WAN status' ]] || return 1
    if [[ -e /tmp/ifdown ]]; then
        echo '{"up":false,"pending":false,"proto":"qmi"}'
    elif [[ -e /tmp/pending ]]; then
        echo '{"up":false,"pending":true,"proto":"qmi"}'
    else
        echo '{"up":true,"pending":false,"proto":"qmi","l3_device":"rmnet4"}'
    fi
}
ping() { [[ $1 == -I && $2 == rmnet4 && ! -e /tmp/down ]]; }
curl() { return 1; }
timeout() {
    [[ $5 == mobile_WAN ]] || return 1
    echo "$4 $5" >> /tmp/cycles
    case "$4" in
        ifdown) touch /tmp/ifdown; rm -f /tmp/pending ;;
        ifup)
            rm -f /tmp/ifdown
            if [[ -e /tmp/hang ]]; then mv /tmp/hang /tmp/pending; fi ;;
        *) return 1 ;;
    esac
}
radio() { [[ -f /tmp/ifdown ]]; }
wait_camp() { :; }
at() {
    [[ $TTY == /dev/ttyUSB7 ]] || return 1
    case "$1" in
      'AT+CGMR') cat /tmp/simfw ;;
      'AT+ZNLOCKBAND?') echo '+ZNLOCKBAND: 20880800c1,2000000400380' ;;
      'AT+ZCELLINFO?'|'AT+ZCELLINFO?;+ZCAINFO?')
        if [[ -e /tmp/no-sim ]]; then echo ERROR; return 1; fi
        echo '+ZCELLINFO: 10000, 110, LTE B1, 100'
        [[ $1 != 'AT+ZCELLINFO?' ]] || return 0
        ;&
      'AT+ZCAINFO?')
        if [[ -r /tmp/simca ]]; then cat /tmp/simca
        else echo '+ZCAINFO: 110, 1, 42, 100, 20.0; 210, 2, 28, 9460, 10.0;'; fi
        echo OK ;;
      'AT+CPIN?')
        if [[ -e /tmp/no-sim ]]; then echo '+CME ERROR: 10'; return 1; fi
        echo '+CPIN: READY' ;;
      'AT+CEREG?') echo '+CEREG: 0,1' ;;
      'AT$QCRSRP?;$QCRSRQ?')
        echo '$QCRSRP: 110,100,"-095.00",120,100,"-101.50",201,2850,"-099.20"'
        echo '$QCRSRQ: 110,100,"-10.00",120,100,"-15.50",201,2850,"-09.00"'
        echo OK ;;
      *) return 1 ;;
    esac
}
nas() {
    [[ $QMI == /dev/cdc-wdm3 && ! -e /tmp/pending ]] || { touch /tmp/unsafe_read; return 1; }
    case "$1" in
        af00) [[ -f /tmp/ifdown ]] && echo "$2" > /tmp/simcell ;;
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
