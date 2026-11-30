#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=2.10.0
SHA=c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c
DEST="build/vendor/Sparkle-$VERSION"
if [ -f "$DEST/.verified-$SHA" ] && [ -d "$DEST/Sparkle.framework" ]; then exit 0; fi
mkdir -p build/vendor
ARCHIVE=$(mktemp "${TMPDIR:-/tmp}/roomy-sparkle.XXXXXX")
trap 'rm -f "$ARCHIVE"' EXIT
curl --fail --location --proto '=https' --tlsv1.2 --max-time 120 "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz" -o "$ARCHIVE"
ACTUAL=$(shasum -a 256 "$ARCHIVE" | cut -d ' ' -f 1)
[ "$ACTUAL" = "$SHA" ] || { echo 'Sparkle checksum mismatch' >&2; exit 1; }
mkdir -p "$DEST"
tar -xJf "$ARCHIVE" -C "$DEST"
touch "$DEST/.verified-$SHA"
