#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/signing.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
if [[ $# == 0 ]]; then
    mode=development
    cache="$HOME/Library/Caches/io.emeren.wattcher"
    prepare_signing "$scratch"
elif [[ $# == 2 && "$1" == --ci && -d "$2" ]]; then
    # CI runs the real linker, plist generation and signing order with an
    # isolated build counter and a synthetic group. Never query the Keychain.
    mode=ci
    cache="$2"
    identity=-
    team=CI00000000
    prepare_entitlements "$scratch"
else
    echo "Usage: ./build.sh [--ci temporary-directory]" >&2
    exit 2
fi
mkdir -p "$cache"
work=$(mktemp -d "$cache/build.XXXXXX")
app="$work/Wattcher.app"
extension="$app/Contents/PlugIns/WattcherWidget.appex"
mkdir -p "$app/Contents/"{MacOS,Resources} "$extension/Contents/MacOS"
flags=(-swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip
       -parse-as-library -target arm64-apple-macosx14.0 -warnings-as-errors)
shared=(Sources/Engine.swift Sources/Shared.swift)
widgetExe="$extension/Contents/MacOS/WattcherWidget"
hostExe="$app/Contents/MacOS/Wattcher"
# macOS starts the extension runtime before it calls the Swift widget entry point.
xcrun swiftc "${flags[@]}" -module-name WattcherWidget -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
    "${shared[@]}" Sources/{Face,Widget}.swift -o "$widgetExe"
xcrun swiftc "${flags[@]}" -module-name WattcherHost \
    "${shared[@]}" Sources/{Sensor,Monitor,Publisher,Host}.swift -o "$hostExe"
xcrun strip -S -x "$widgetExe" "$hostExe"

# Compile concurrently, then serialize version assignment through verification.
exec 9>>"$cache/build.lock"
lockf -t 60 9
last=0
take_build_number() {
    [[ "$1" =~ ^[0-9]{1,9}$ ]] || { echo "Invalid build number in $2" >&2; exit 1; }
    if (( 10#$1 > last )); then last=$((10#$1)); fi
}
counters=("$cache/build-number.txt")
if [[ "$mode" == development ]]; then
    counters+=(build-number.txt)
    for installed in "$HOME/Applications/Wattcher.app" /Applications/Wattcher.app; do
        if [[ -f "$installed/Contents/Info.plist" ]]; then
            take_build_number "$(plutil -extract CFBundleVersion raw "$installed/Contents/Info.plist")" "$installed"
        fi
    done
fi
for counter in "${counters[@]}"; do
    if [[ -f "$counter" ]]; then take_build_number "$(cat "$counter")" "$counter"; fi
done
(( last < 999999999 )) || { echo "Build counter exhausted" >&2; exit 1; }
num=$((last + 1))
cp Resources/Wattcher.icns LICENSE "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$num" "$app/Contents/Info.plist"
plutil -insert WattcherAppGroup -string "$group" "$app/Contents/Info.plist"
info="$extension/Contents/Info.plist"
cp "$app/Contents/Info.plist" "$info"
plutil -remove LSUIElement "$info"
plutil -remove CFBundleIconFile "$info"
plutil -replace CFBundleName -string WattcherWidget "$info"
plutil -replace CFBundleIdentifier -string io.emeren.wattcher.widget "$info"
plutil -replace CFBundleExecutable -string WattcherWidget "$info"
plutil -replace CFBundlePackageType -string 'XPC!' "$info"
plutil -insert NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.widgetkit-extension"}' "$info"
for bundle in "$extension" "$app"; do
    codesign -f --timestamp=none --options runtime --sign "$identity" \
        --entitlements "$entitlements" "$bundle"
done
python3 Tools/verify_bundle.py "$app" "$mode" "$team" "$num"
for counter in "${counters[@]}"; do
    temporary=$(mktemp "$counter.XXXXXX")
    echo "$num" > "$temporary"
    mv "$temporary" "$counter"
done
echo "$app"
