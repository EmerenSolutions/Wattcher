#!/bin/bash
# Exercise both link steps and the cross-checkout counter without touching
# installation paths, credentials, developer build numbers or live hardware.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo 40 > "$work/build-number.txt"
./build.sh --ci "$work" > "$work/first" &
first=$!
./build.sh --ci "$work" > "$work/second" &
second=$!
result=0
wait "$first" || result=1
wait "$second" || result=1
[[ "$result" == 0 ]]
for path in "$work/first" "$work/second"; do
    app=$(cat "$path")
    plutil -extract CFBundleVersion raw "$app/Contents/Info.plist" >> "$work/numbers"
done
[[ "$(sort -n "$work/numbers")" == $'41\n42' ]]
[[ "$(cat "$work/build-number.txt")" == 42 ]]

# Validate the actual ZIP round trip, including nested signatures.
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
ditto -c -k --norsrc --keepParent "$app" "$work/test.zip"
ditto -x -k "$work/test.zip" "$work/unpacked"
python3 Tools/verify_bundle.py "$work/unpacked/Wattcher.app" ci CI00000000 "$build"
if python3 Tools/verify_bundle.py "$work/unpacked/Wattcher.app" distribution CI00000000 "$build" 2>/dev/null; then
    echo "Ad hoc build passed the distribution gate" >&2
    exit 1
fi
echo "Parallel builds, widget linkage, bundle metadata and ad hoc ZIP checks passed"
