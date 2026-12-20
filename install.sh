#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Tools/signing.sh
target="$HOME/Applications/Wattcher.app"
mkdir -p "$HOME/Applications"
new=$(./build.sh)
old="$(dirname "$new")/previous.bundle"
if [[ -e "$target" ]]; then
    team=$(signing_team "$new")
    codesign -v -R="identifier \"io.emeren.wattcher\" and anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$target"
    # A cached extension can otherwise report the old widget sizes and version
    # to WidgetKit when it requests the new bundle's descriptors.
    for name in Wattcher WattcherWidget; do
        for pid in $(pgrep -x "$name" || true); do
            executable=$(ps -p "$pid" -o comm= || true)
            case "$executable" in
                "$target/Contents/MacOS/Wattcher"|"$target/Contents/PlugIns/WattcherWidget.appex/Contents/MacOS/WattcherWidget")
                    kill -TERM "$pid" 2>/dev/null || continue
                    kill -CONT "$pid" 2>/dev/null || true
                    for waitStep in {1..30}; do
                        kill -0 "$pid" 2>/dev/null || break
                        sleep 0.1
                    done
                    if kill -0 "$pid" 2>/dev/null; then
                        echo "Unable to stop $name before update" >&2
                        exit 1
                    fi
                    ;;
            esac
        done
    done
    mv "$target" "$old"
fi
if ! mv "$new" "$target" || ! codesign --verify --deep --strict "$target" || ! open -g "$target"; then
    if [[ -d "$old" ]]; then
        [[ ! -e "$target" ]] || mv "$target" "$new"
        mv "$old" "$target"
        open -g "$target"
    fi
    exit 1
fi
echo "Installed $target (build $(cat build-number.txt))"
