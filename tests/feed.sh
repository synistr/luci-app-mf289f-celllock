#!/usr/bin/env bash
# Build the same artifact as a release with a disposable signing key.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/.tools:$PATH"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
openssl genrsa -out "$tmp/test.key" 3072 2>/dev/null
export SIGNING_KEY=$tmp/test.key FEED_URL=http://127.0.0.1:8123
scripts/feed.sh
sh -n dist/feed/install.sh
(cd dist/feed && sha256sum -c SHA256SUMS)
mkdir "$tmp/keys" "$tmp/empty"
cp dist/feed/*.pem "$tmp/keys/"
for file in dist/feed/*.apk dist/feed/packages.adb; do
    if apk.static verify --keys-dir "$tmp/empty" "$file" >/dev/null 2>&1; then
        echo 'Accepted an unknown signing key' >&2
        exit 1
    fi
    head -c -32 "$file" > "$tmp/bad"
    if apk.static verify --keys-dir "$tmp/keys" "$tmp/bad" >/dev/null 2>&1; then
        echo 'Accepted a truncated file' >&2
        exit 1
    fi
done
apk.static adbdump dist/feed/*.apk > "$tmp/dump"
grep -q 'arch: noarch' "$tmp/dump"
if grep -E '(user|group): ' "$tmp/dump" | grep -qv ': root$'; then
    echo 'Unexpected owner' >&2
    exit 1
fi
echo 'PASS  signed package and index, missing key, damaged files and package owners'
