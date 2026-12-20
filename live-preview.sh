#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/signing.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
prepare_signing "$tmp"
cp Resources/Info.plist "$tmp/Info.plist"
plutil -insert WattcherAppGroup -string "$group" "$tmp/Info.plist"
plutil -replace CFBundleIdentifier -string io.emeren.wattcher.rendercheck "$tmp/Info.plist"
plutil -replace CFBundleExecutable -string reader "$tmp/Info.plist"
plutil -replace CFBundleName -string "Wattcher Preview" "$tmp/Info.plist"
xcrun swiftc -swift-version 6 -parse-as-library -application-extension -target arm64-apple-macosx14.0 \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$tmp/Info.plist" \
    Sources/{Engine,Shared,Face}.swift Tests/LiveRender.swift -o "$tmp/reader"
codesign -f --timestamp=none --options runtime --sign "$identity" --entitlements "$entitlements" "$tmp/reader"
python3 - "$tmp/reader" "${1:-Live.png}" <<'PY'
import pathlib, subprocess, sys
png = subprocess.check_output([sys.argv[1]])
if not png.startswith(b"\x89PNG"):
    raise RuntimeError("Missing PNG")
pathlib.Path(sys.argv[2]).write_bytes(png)
PY
