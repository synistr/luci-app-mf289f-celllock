#!/usr/bin/env bash
# Host-side integration test. Only the disposable container runs OpenWrt commands.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/.tools:$PATH"
grep -q "^feed='http://127.0.0.1:8123'" dist/feed/install.sh || {
    echo 'Build the loopback test feed with tests/feed.sh first' >&2
    exit 1
}
case $(uname -m) in
    aarch64) target=armsr/armv8; hash=8fcb00eb886d9add37e111a4ec43d47d57aa74742281c6a8f348a7a7ec37edb7 ;;
    x86_64) target=x86/64; hash=55e52bb34de582a1ebe56bd50f94ff54ac7c77f5bca9cae807656d1930456da4 ;;
    *) exit 1 ;;
esac
tmp=$(mktemp -d)
cleanup() {
    if [[ -n ${image:-} ]]; then docker image rm "$image" >/dev/null || :; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
url=https://downloads.openwrt.org/releases/25.12.6/targets/$target
curl -fsSL --retry 3 "$url/openwrt-25.12.6-${target/\//-}-rootfs.tar.gz" -o "$tmp/rootfs.tar.gz"
echo "$hash  $tmp/rootfs.tar.gz" | sha256sum -c -
image=$(docker import "$tmp/rootfs.tar.gz")
mkdir "$tmp/deps"
run=(docker run --network none --rm -i -v "$tmp/deps:/deps:ro" -v "$PWD/dist:/dist:ro"
    -v "$PWD/tests/usb-fixture.sh:/usb-fixture.sh:ro"
    -v "$PWD/tests/fake-modem.sh:/fake-modem.sh:ro" "$image" /bin/sh)

# Fetch the signed OpenWrt indexes and just the missing dependencies outside
# Docker. The test router resolves and verifies them without a network adapter.
"${run[@]}" -c 'cat /etc/apk/repositories.d/distfeeds.list' > "$tmp/feeds"
i=0
while read -r repo; do
    [[ $repo == https://downloads.openwrt.org/releases/25.12.6/*/packages.adb ]] || continue
    [[ $repo =~ /(base|luci|packages|kmods/[^/]+)/packages.adb$ ]] || continue
    dir=$tmp/deps/$((++i))
    mkdir "$dir"
    echo "${repo%/*}" > "$dir/url"
    curl -fsSL --retry 3 "$repo" -o "$dir/packages.adb"
    echo "/deps/$i/packages.adb" >> "$tmp/deps/repos"
    apk.static adbdump "$dir/packages.adb" | awk -v dir="$dir" '
        /^  - name:/ {name=$3} /^    version:/ {print name,$2,dir}' >> "$tmp/names"
done < "$tmp/feeds"
deps=$(sed -n 's/^  DEPENDS:=//p' Makefile | tr -d '+')
# A third-party feed without its key, as in a user report, must not stop the installer.
mkdir "$tmp/deps/untrusted" "$tmp/keys"
cp dist/feed/*.pem "$tmp/keys/"
openssl genrsa -out "$tmp/untrusted.key" 2048 2>/dev/null
apk.static mkndx --keys-dir "$tmp/keys" --sign-key "$tmp/untrusted.key" \
    -o "$tmp/deps/untrusted/packages.adb" dist/feed/*.apk
"${run[@]}" -c 'apk add --simulate --no-network --repositories-file /deps/repos "$@"' sh $deps > "$tmp/plan"
while read -r name version; do
    dir=$(awk -v n="$name" -v v="$version" '$1==n && $2==v {print $3; exit}' "$tmp/names")
    file=$name-$version.apk
    curl -fsSL --retry 3 "$(cat "$dir/url")/$file" -o "$dir/$file"
done < <(sed -nE 's/.*Installing ([^ ]+) \(([^)]+)\).*/\1 \2/p' "$tmp/plan")

"${run[@]}" <<'ROUTER'
set -eu
mkdir -p /var/run /var/lock /tmp/etc /tmp/sysinfo
ubusd &
sleep 1
procd -S &
sleep 1
/etc/init.d/rpcd start
cp /deps/repos /etc/apk/repositories.d/distfeeds.list
echo zte,mf289f > /tmp/sysinfo/board_name
touch /etc/config/network
uhttpd -h /dist/feed -p 127.0.0.1:8123 -p 127.0.0.1:443
sleep 1
sed -n '/^(f=/p' /dist/release.md >/tmp/install
test -s /tmp/install
# apk only counts a remote feed with an unknown key as unavailable.
uhttpd -h /deps/untrusted -p 127.0.0.1:8124
sleep 1
echo http://127.0.0.1:8124/packages.adb > /etc/apk/repositories.d/untrusted.list
if apk update >/dev/null 2>&1; then echo 'The untrusted feed did not fail apk update' >&2; exit 1; fi
sh /tmp/install 2>/tmp/install.log || { cat /tmp/install.log; exit 1; }
grep -q 'Continuing with the feeds that loaded' /tmp/install.log
apk info -e luci-app-mf289f-celllock
rm /etc/apk/repositories.d/untrusted.list
echo 'PASS  installer continues past an untrusted third-party feed'
# Check real OpenWrt ping and curl binding in the isolated network namespace.
# Port 443 speaks plain HTTP here. A TCP connection must suffice without TLS.
bash -eu -c '
    . /usr/libexec/mf289f-celllock/modem.sh
    uci add_list mf289f_celllock.modem.probe=192.0.2.1
    uci add_list mf289f_celllock.modem.probe=2001:db8::1
    load_probe_targets
    [[ "${probe_targets[*]}" == "192.0.2.1 2001:db8::1" ]]
    uci revert mf289f_celllock
    l3=lo
    ping_probe 127.0.0.1
    if grep -q " lo$" /proc/net/if_inet6 2>/dev/null; then ping_probe ::1; fi
    tcp_probe 127.0.0.1
    if tcp_probe 127.0.0.2; then exit 1; fi
    l3=missing_iface
    if tcp_probe 127.0.0.1; then exit 1; fi
    echo "PASS  real OpenWrt probes bound to a single interface"
'
sleep 2
test "$(mf289f-cell-ui status | jsonfilter -e '@.state.reason')" = no_qmi
cli=mf289f-cell-ui
test "$("$cli" diagnostics | jsonfilter -e '@.diagnostics.reason')" = no_qmi
if "$cli" allow-firmware; then exit 1; fi
service=/etc/init.d/$cli
check() {
    for delay in 1 2 3 4 5 6 7 8 9 10; do
        value=$("$cli" status | jsonfilter -e "@.state.$1") || :
        if [ "$value" = "$2" ]; then echo "PASS $1 $2"; return 0; fi
        sleep 1
    done
    "$cli" status
    "$cli" events
    exit 1
}
"$service" stop
sleep 1
# Saved cells use real UCI and rpcd, also while the service is stopped.
cells() { "$cli" cells | jsonfilter -e "$1" || :; }
test -z "$(cells '@.cells[*].pci')"
"$cli" save-cell 100 110 'Tower north' >/dev/null
"$cli" save-cell 2850 201 'Вышка 2' >/dev/null
"$cli" save-cell 100 110 'Renamed' >/dev/null
test "$(cells '@.cells[*].pci' | tr '\n' ' ')" = '110 201 '
test "$(uci -q get mf289f_celllock.cell_100_110.name)" = Renamed
test "$(cells '@.cells[1].name')" = 'Вышка 2'
"$cli" save-cell 100 110 >/dev/null
test -z "$(uci -q get mf289f_celllock.cell_100_110.name || :)"
for bad in '100 504' '0100 1' "1 1 $(head -c 65 /dev/zero | tr '\0' x)" '1 1 a"b'; do
    if "$cli" save-cell $bad 2>/dev/null; then exit 1; fi
done
for name in 'a\\b' 'a\"b' 'a\nb'; do
    reply=$(ubus call mf289f.celllock savecell "{\"earfcn\":1,\"pci\":1,\"name\":\"$name\"}")
    test "$(jsonfilter -s "$reply" -e '@.error')" = invalid
done
for pci in $(seq 1 18); do "$cli" save-cell 500 "$pci" >/dev/null; done
reply=$(ubus call mf289f.celllock savecell '{"earfcn":500,"pci":19,"name":""}')
test "$(jsonfilter -s "$reply" -e '@.error')" = full
if "$cli" save-cell 500 19 >/dev/null; then exit 1; fi
"$cli" save-cell 2850 201 'Still renames when full' >/dev/null
"$cli" remove-cell 100 110 >/dev/null
"$cli" remove-cell 100 110 >/dev/null
test -z "$(uci -q get mf289f_celllock.cell_100_110 || :)"
test "$(cells '@.cells[0].name')" = 'Still renames when full'
# Changes are committed at once and never left pending in /tmp/.uci.
test -z "$(uci changes mf289f_celllock)"
test "$(uci -q get mf289f_celllock.modem)" = modem
for pci in $(seq 1 18); do "$cli" remove-cell 500 "$pci" >/dev/null; done
test "$(cells '@.cells[*].pci')" = 201
echo 'PASS  saved cells with real UCI and rpcd, names and limits, nothing left pending'
sed -i '/^\. .*bands\.sh"/a . /fake-modem.sh' /usr/libexec/mf289f-celllock/worker
sys=/tmp/test-sys
. /usb-fixture.sh
make_usb "$sys/devices/2-1" cdc-wdm3 wwan3 6
make_mux wwan3 rmnet4
uci set network.mobile_WAN=interface
uci set network.mobile_WAN.proto=qmi
uci set network.mobile_WAN.device=/dev/cdc-wdm3
uci set network.spare=interface
uci set network.spare.proto=qmi
uci set network.spare.device=/dev/cdc-wdm3
uci commit network
touch /tmp/pending
rm -f /tmp/down
echo 00 > /tmp/simcell
echo c100088820000000 > /tmp/simmask
echo TEST_B06 > /tmp/simfw
"$service" start
sleep 1
check reason multiple_qmi
if "$cli" select '../invalid'; then exit 1; fi
"$cli" select mobile_WAN
check reason network_pending
check interface mobile_WAN
test ! -e /tmp/unsafe_read
test ! -e /tmp/cycles
rm /tmp/pending
check reason untested
check firmware TEST_B06
check qmi /dev/cdc-wdm3
check atPort /dev/ttyUSB7
check netDevice wwan3
check l3Device rmnet4
check cellStatus ok
report=$("$cli" diagnostics)
test "$(jsonfilter -s "$report" -e '@.diagnostics.queryMode')" = combined
test "$(jsonfilter -s "$report" -e '@.diagnostics.dataPath')" = stacked
test "$(jsonfilter -s "$report" -e '@.diagnostics.firmwareClass')" = other
test "$(jsonfilter -s "$report" -e '@.diagnostics.reason')" = untested
test "$(jsonfilter -s "$report" -e '@.diagnostics.version')" != development
if echo "$report" | grep -Eq 'mobile_WAN|ttyUSB|cdc-wdm|wwan3|rmnet4|TEST_B06|earfcn|pci|generation|events|20880800c1'; then exit 1; fi
echo 'PASS  anonymous report with real rpcd, CLI and jsonfilter'
"$cli" select mobile_WAN /dev/ttyUSB7
check preferredPort /dev/ttyUSB7
test "$(uci -q get mf289f_celllock.modem.interface)" = mobile_WAN
test "$(uci -q get mf289f_celllock.modem.at_port)" = /dev/ttyUSB7
uci set network.spare.disabled=1
uci commit network
network_before=$(uci show network)
"$cli" select -
check preferredInterface ""
test -z "$(uci -q get mf289f_celllock.modem.interface || :)"
test -z "$(uci -q get mf289f_celllock.modem.at_port || :)"
check reason untested
if "$cli" test 100 110 2>/tmp/warning; then exit 1; fi
grep -q 'allow-firmware' /tmp/warning
test "$(cat /tmp/simcell)" = 00
"$cli" allow-firmware
check phase ready
check 'neighbors[0].pci' 110
check 'neighbors[2].earfcn' 2850
test "$("$cli" diagnostics | jsonfilter -e '@.diagnostics.neighborQuery')" = combined
if "$cli" diagnostics | grep -Eq 'earfcn|pci|rsrp|rsrq|-95'; then exit 1; fi
echo 'PASS  neighbor cells in status only, not in the shareable report'
touch /tmp/no-sim
check simStatus missing
test "$("$cli" diagnostics | jsonfilter -e '@.diagnostics.simStatus')" = missing
if "$cli" test 100 110; then exit 1; fi
rm /tmp/no-sim
check cellStatus ok
test "$(cat /tmp/simcell)" = 00
check canExtend true
"$cli" test 100 110 --band 3
check phase trial
test "$(head -n 2 /tmp/cycles)" = "$(printf 'ifdown mobile_WAN\nifup mobile_WAN')"
check activeMask 00000020880800c5
check savedMask 00000020880800c1
"$cli" confirm
check managed true
check refreshMode band
"$cli" auto-refresh on
check autoRefresh true
"$cli" refresh
check notice refreshed
check activeMask 00000020880800c5
mv /tmp/simmask /tmp/hidden-mask
check refreshMode ""
if "$cli" refresh; then exit 1; fi
mv /tmp/hidden-mask /tmp/simmask
check refreshMode band
"$cli" test 100 110
check phase trial
check autoRefresh false
"$cli" restore
check managed true
check autoRefresh true
check activeMask 00000020880800c5
test "$(wc -l < /tmp/cycles)" -eq 2
"$cli" auto-refresh off
check autoRefresh false
"$service" stop
sleep 2
test "$(cat /tmp/simmask)" = c100088820000000
"$service" start
sleep 1
check managed true
check activeMask 00000020880800c5
"$cli" unlock
check managed false
check notice cleared
check phase ready
test "$(cat /tmp/simcell)" = 00
test "$(cat /tmp/simmask)" = c100088820000000
echo BD_VDFDEMF289F1V1.0.0B05 > /tmp/simfw
check firmware BD_VDFDEMF289F1V1.0.0B05
check phase ready
"$cli" test 100 110 --band 3
check phase trial
touch /tmp/down
sleep 9
check notice failed
rm /tmp/down
check online true
"$cli" test 100 110 --band 3
check phase trial
sleep 32
check notice expired
check phase ready
test "$(cat /tmp/simcell)" = 00
test "$(cat /tmp/simmask)" = c100088820000000
touch /tmp/hang
"$cli" test 100 110
check reason network_pending
check phase connecting
sleep 74
check notice failed
check phase ready
check online true
test "$(cat /tmp/simcell)" = 00
test ! -e /tmp/pending
"$cli" events | grep -q setup_stopped
test "$(uci show network)" = "$network_before"
test ! -e /tmp/unsafe_read
"$cli" events | jsonfilter -e '@.events[*].code'
ROUTER
