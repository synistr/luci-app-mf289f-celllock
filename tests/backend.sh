#!/bin/bash
# Host-side tests. No modem, network requests or root permissions required.
set -eu
cd "$(dirname "$0")/.."
# shellcheck source=root/usr/libexec/mf289f-celllock/worker
. root/usr/libexec/mf289f-celllock/worker
run=$(mktemp -d)
trap 'rm -rf "$run"' EXIT
journal=$run/journal

eq() { [[ $1 == "$2" ]] || { echo "got '$1', expected '$2' at ${BASH_LINENO[0]}" >&2; exit 1; }; }
reject() { if "$@"; then echo "unexpected success at ${BASH_LINENO[0]}" >&2; exit 1; fi; }

eq "$(encode 0 0)" 0100000000
eq "$(encode 65535 503)" 01f701ffff
reject encode 65536 0
reject encode 123 504
reject encode -1 1
reject encode 10.1 1
reject encode 100 03
reject encode '1+1' 2
reject valid_list 02c900220b
reject valid_list 01f8010000
eq "$(cell_json 01c900220b)" '{"earfcn":2850,"pci":201}'
eq "$(cell_json 00)" null
frame=011b00800307020100d7000f000204000000000010050001c900220b
eq "$(parse_reply "$frame" 07 d700)" 01c900220b
parse_reply 011300800307020100af00070002040000000000 07 af00
reject parse_reply "$frame" 08 d700
reject parse_reply "$frame" 07 af00
reject parse_reply "${frame%??}" 07 d700
reject parse_reply "${frame/100500/100600}" 07 d700
reject parse_reply "${frame/0204000000/0204000100}" 07 d700
reject serving_cell 'ERROR'
pcell=$(serving_cell '+ZCELLINFO: 10000, 210, Unknown Band, 9460')
eq "$pcell" 01d200f424
raw='+ZCAINFO: 210, 28, 1, 9460, 10.0; 110, 2, 1, 100, 20.0; 170, 1, 20, 6300, 10.0;'
eq "$(carriers "$raw" "$pcell")" '{"earfcn":9460,"pci":210,"band":28,"mhz":10.0},{"earfcn":100,"pci":110,"band":1,"mhz":20.0}'
eq "$(carriers "$raw" 01c900220b)" ''
echo "PASS  NAS frames, cell ranges, unknown band, CA states"

# Simulated hardware. Keep the actual journal and decision logic.
now=1000 modem=00 linked=true fail=0 writes=0 valid=1 legacy=1
clock() { :; }
sync() { :; }
compatible() { (( valid )); }
legacy_active() { (( legacy )); }
link_up() { [[ $linked == true ]]; }
at() { :; }
serving_cell() { echo "$modem"; }
read_list() { echo "$modem"; }
resume_lte() { :; }
change_cell() {
    eq "$modem" "$1"
    modem=$2
    writes=$((writes+1))
    (( fail == 0 ))
}
tick() { snapshot || :; evaluate; publish; }
act() {
    printf '%s %s %s %s\n' "$1" "$generation" "${2:-0}" "${3:-0}" > "$run/request"
    process_request
    publish
}
tick
eq "$phase/$reason" blocked/legacy
act test 2850 201
eq "$writes" 0
legacy=0 valid=0
tick
eq "$phase/$reason" blocked/unsupported
valid=1
tick
act test 2850 201
eq "$phase/$kind/$modem" connecting/trial/01c900220b
tick
eq "$phase/$deadline" trial/1120
now=1120
tick
eq "$phase/$kind/$modem/$notice" ready/idle/00/expired
[[ ! -e $journal ]]
echo "PASS  no competing service, wrong device, unconfirmed trial expires"

tick
act test 2850 201
tick
key=$generation
act confirm
eq "$kind/$modem" managed/01c900220b
tick
act test 9460 210
tick
eq "$phase/$modem" trial/01d200f424
echo "confirm $key 0 0" > "$run/request"
process_request
eq "$kind/$notice" trial/stale
act restore
eq "$kind/$modem" managed/01c900220b
tick
act test 9460 210
kind=idle phase=starting before=00 target=00 prior=0 deadline=0
load_record
tick
eq "$kind/$modem" managed/01c900220b
echo "PASS  confirmation, stale browser, manual rollback, restart recovery"

tick
linked=false
tick
now=$((now+179))
tick
eq "$kind/$modem" managed/01c900220b
now=$((now+1))
tick
eq "$kind/$modem/$notice" idle/00/fallback
linked=true
tick
act test 2850 201
linked=false
now=$((now+91))
tick
eq "$kind/$modem/$notice" idle/00/failed
linked=true
tick
act test 2850 201
tick
act confirm
act unlock
eq "$kind/$modem/$notice" idle/00/cleared
echo "PASS  managed link loss, failed reconnect, explicit unlock"

tick
fail=1
act test 2850 201
eq "$phase/$reason" recovery/restore_failed
fail=0
tick
eq "$kind/$modem" idle/00
tick
act test 2850 201
modem=01d200f424
tick
eq "$phase/$reason/$modem" recovery/conflict/01d200f424
echo "bad journal" > "$journal"
reject load_record
echo "PASS  failed write, failed recovery, conflicting external lock, damaged journal"
