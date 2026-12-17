#!/usr/bin/env bash
# Build the host tools from the OpenWrt 25.12.6 LuCI revision and Alpine APK.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tools
cd .tools
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
arch=$(uname -m)
case "$arch" in
    x86_64) hash=fcae260cc4d023fa49bb1f525e9acfd784fdce79d1f32aaf2d794835ada02932 ;;
    aarch64) hash=6e504936e5fe2dd47ac711b9eb1fae58f175a16aef81aa1c2cca38fa1c04ab90 ;;
    *) echo "Unsupported build host: $arch" >&2; exit 1 ;;
esac
curl -fsSL --retry 3 "https://dl-cdn.alpinelinux.org/alpine/v3.23/main/$arch/apk-tools-static-3.0.12-r0.apk" -o "$src/static.apk"
echo "$hash  $src/static.apk" | sha256sum -c -
tar -xzf "$src/static.apk" -C "$src" --warning=no-unknown-keyword sbin/apk.static
install -m 755 "$src/sbin/apk.static" apk.static
luci=https://raw.githubusercontent.com/openwrt/luci/75a306df84a020c57a631ef5b4c02ace56d93387/modules/luci-base/src
(
    cd "$src"
    mkdir lib
    for part in po2lmo.c lib/lmo.h lib/lmo.c; do
        curl -fsSL --retry 3 "$luci/$part" -o "$part"
    done
    sha256sum -c - <<'SUMS'
567caad86e85332a026bc502e10f3f16eb5ef8cb0a7637623217c1a1ba2111ef  po2lmo.c
0cba114fdc0588cd2d372881c1380ae4f4736043aef0d029dfa486c4dde87206  lib/lmo.h
1c42aaa581a2a9f6333bce2acd39d3651765b74f6f2513af0a3e295434b06153  lib/lmo.c
SUMS
    # po2lmo needs just the hash routine, not the LuCI runtime or its parser.
    { echo '#include "lmo.h"'; sed -n '/^uint32_t sfh_hash(/,/^}/p' lib/lmo.c; } > lib/hash.c
    cc -O2 -o po2lmo po2lmo.c lib/hash.c
)
install -m 755 "$src/po2lmo" po2lmo
