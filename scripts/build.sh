#!/usr/bin/env bash
# Build the architecture-independent APK without running as root.
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
export PATH="$PWD/.tools:$PATH"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/root" "$work/names/etc" dist
make -s -f scripts/package.mk WORK="$work" stage
pkg=$(<"$work/name")
version=$(<"$work/version")
if [[ -n ${RELEASE_TAG:-} && $RELEASE_TAG != "v$version" ]]; then
    echo "Expected tag v$version" >&2
    exit 1
fi
# apk records user/group names. Map only this builder's IDs to root in an
# isolated lookup directory. The host account database stays untouched.
echo "root:x:$(id -u):$(id -g):root:/root:/bin/sh" > "$work/names/etc/passwd"
echo "root:x:$(id -g):" > "$work/names/etc/group"
(
    cd "$work/root"
    find . -type f -printf '/%P\n' | LC_ALL=C sort > ../files
    install -Dm644 ../files "lib/apk/packages/$pkg.list"
    find . -type d -exec chmod 755 {} +
)
epoch=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}
find "$work/root" -exec touch -d "@$epoch" {} +
cat > "$work/common" <<'HOOK'
#!/bin/sh
. "${IPKG_INSTROOT}/lib/functions.sh"
HOOK
echo "export root=\"\${IPKG_INSTROOT}\" pkgname=$pkg" >> "$work/common"
{ cat "$work/common"; echo default_postinst; tail -n +2 "$work/postinst"; } > "$work/install"
{ cat "$work/common"; echo 'export PKG_UPGRADE=1'; tail -n +2 "$work/postinst"; } > "$work/upgrade"
{ cat "$work/common"; echo default_prerm; } > "$work/remove"
sign=()
if [[ -n ${SIGNING_KEY:-} ]]; then sign=(--sign-key "$SIGNING_KEY"); fi
apk.static mkpkg "${sign[@]}" --root "$work/names" --files "$work/root" \
    -I "name:$pkg" -I "version:$version" -I arch:noarch -I "origin:$pkg" \
    -I "description:$(<"$work/title")" -I "license:$(<"$work/license")" \
    -I "url:$(<"$work/url")" -I "depends:$(<"$work/depends")" \
    -s "post-install:$work/install" -s "post-upgrade:$work/upgrade" \
    -s "pre-deinstall:$work/remove" -s "post-deinstall:$work/postrm" \
    -o "$PWD/dist/$pkg-$version.apk"
printf '%s\n' "dist/$pkg-$version.apk"
