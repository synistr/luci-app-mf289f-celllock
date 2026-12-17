#!/usr/bin/env bash
# Build a signed feed from a freshly built local package. Never copy a private
# key or a previous build directory into the Pages artifact.
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
export PATH="$PWD/.tools:$PATH"
: "${SIGNING_KEY:?Set SIGNING_KEY to an RSA private key outside the repository}"
feed=${FEED_URL:-https://synistr.github.io/luci-app-mf289f-celllock}
[[ $feed =~ ^https://[a-zA-Z0-9._/-]+$ || $feed =~ ^http://127[.]0[.]0[.]1:[0-9]+$ ]] || exit 1
[[ $feed != */ ]] || exit 1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=$work/feed
mkdir "$out" "$work/trusted"
key=mf289f-celllock.pem
openssl pkey -in "$SIGNING_KEY" -pubout -out "$out/$key"
digest=$(sha256sum "$out/$key" | cut -d ' ' -f1)
if [[ $feed == https://* && $digest != "${FEED_KEY_SHA256:-}" ]]; then
    echo 'Set FEED_KEY_SHA256 to the expected public key fingerprint before a release.' >&2
    exit 1
fi
cp "$out/$key" "$work/trusted/"
file=$(SIGNING_KEY="$SIGNING_KEY" scripts/build.sh)
pkg=$out/${file##*/}
cp "$file" "$pkg"
apk.static mkndx --keys-dir "$work/trusted" --sign-key "$SIGNING_KEY" -o "$out/packages.adb" "$pkg"
apk.static verify --keys-dir "$work/trusted" "$pkg" "$out/packages.adb"
sed -e "s|@FEED@|$feed|g" -e "s|@KEY_SHA256@|$digest|g" scripts/install.sh.in > "$out/install.sh"
(
    cd "$out"
    sha256sum *.apk packages.adb "$key" install.sh > SHA256SUMS
    installer=$(sha256sum install.sh | cut -d ' ' -f1)
    cat > ../release.md <<NOTES
Install on the MF289F with OpenWrt 25.12 from a local SSH connection.
See the [tested setup and firmware options](https://github.com/synistr/luci-app-mf289f-celllock#tested-on).

\`\`\`sh
(f=\$(mktemp) && trap 'rm -f "\$f"' EXIT && wget -O "\$f" $feed/install.sh && echo "$installer  \$f" | sha256sum -c - && sh "\$f")
\`\`\`

For future updates, use LuCI or run \`apk update && apk upgrade luci-app-mf289f-celllock\`.

Public key SHA-256 \`$digest\`
NOTES
)
# The README pins the installer bytes, which include the public key fingerprint.
if [[ $feed == https://synistr.github.io/luci-app-mf289f-celllock ]]; then
    command_line=$(grep '^(f=' "$work/release.md")
    if ! grep -Fxq "$command_line" README.md; then
        echo 'Update the install command in README.md before releasing:' >&2
        echo "$command_line" >&2
        exit 1
    fi
fi
rm -rf dist/feed
mv "$out" dist/feed
mv "$work/release.md" dist/release.md
