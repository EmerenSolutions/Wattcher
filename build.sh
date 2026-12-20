#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/signing.sh
cache="$HOME/Library/Caches/io.emeren.wattcher"
mkdir -p "$cache"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
prepare_signing "$scratch"
work=$(mktemp -d "$cache/build.XXXXXX")
app="$work/Wattcher.app"
extension="$app/Contents/PlugIns/WattcherWidget.appex"
mkdir -p "$app/Contents/"{MacOS,Resources} "$extension/Contents/MacOS"
# Keep builds increasing across checkouts and after clearing the build cache.
installed="$HOME/Applications/Wattcher.app/Contents/Info.plist"
last=0
if [[ -f "$installed" ]]; then
    last=$(plutil -extract CFBundleVersion raw "$installed")
    [[ "$last" =~ ^[0-9]+$ ]] || { echo "Invalid installed build number" >&2; exit 1; }
fi
for counter in build-number.txt "$cache/build-number.txt"; do
    [[ -f "$counter" ]] || continue
    value=$(cat "$counter")
    [[ "$value" =~ ^[0-9]+$ ]] || { echo "Invalid build number in $counter" >&2; exit 1; }
    if (( 10#$value > 10#$last )); then last=$value; fi
done
num=$((10#$last + 1))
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
# Keep exported symbols and check the final entry point before signing either bundle.
xcrun strip -S -x "$widgetExe" "$hostExe"
entry=$(xcrun otool -l "$widgetExe" | awk '/cmd LC_MAIN/{found=1} found && /entryoff/{print $2}')
stub=$(xcrun otool -Iv "$widgetExe" | awk '/__stubs/{stubs=1;next} /^Indirect symbols/{stubs=0} stubs && /_NSExtensionMain$/{print $1}')
if [[ -z "$entry" || -z "$stub" ]] || (( 0x100000000 + entry != stub )); then
    echo "Missing macOS extension entry point" >&2
    exit 1
fi
for bundle in "$extension" "$app"; do
    codesign -f --timestamp=none --options runtime --sign "$identity" \
        --entitlements "$entitlements" "$bundle"
    codesign --verify --strict "$bundle"
    [[ "$(signing_team "$bundle")" == "$team" ]]
done
codesign --verify --deep --strict "$app"
echo "$num" > "$cache/build-number.txt"
echo "$num" > build-number.txt
echo "$app"
