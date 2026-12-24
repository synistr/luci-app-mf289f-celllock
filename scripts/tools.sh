#!/usr/bin/env bash
# Build the host tools from the OpenWrt 25.12.6 LuCI revision and the apk-tools release.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tools
cd .tools
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
arch=$(uname -m)
case "$arch" in
    x86_64) hash=624f884f2fa0aa63ddeabc598fe2e37674d477a14d4b97fd0376f9102a8adb7b ;;
    aarch64) hash=d1ff7334a6282b882fbac54e6d1cbace24c7336479ecad4a688e7701e86798c8 ;;
    *) echo "Unsupported build host: $arch" >&2; exit 1 ;;
esac
# Alpine's package mirror drops old versions. The apk-tools releases keep them.
curl -fsSL --retry 3 "https://gitlab.alpinelinux.org/api/v4/projects/5/packages/generic/v3.0.12/$arch/apk.static" -o "$src/apk.static"
echo "$hash  $src/apk.static" | sha256sum -c -
install -m 755 "$src/apk.static" apk.static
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
