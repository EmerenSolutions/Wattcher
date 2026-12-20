#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
flags=(-swift-version 6 -warnings-as-errors -O -whole-module-optimization -parse-as-library -target arm64-apple-macosx14.0)
for suite in Engine Sensor Integration Monitor; do
    xcrun swiftc "${flags[@]}" -Xlinker -dead_strip Sources/{Engine,Sensor,Shared,Monitor,Publisher}.swift "Tests/${suite}Tests.swift" -o "$work/$suite"
    "$work/$suite" "$@"
done
xcrun swiftc "${flags[@]}" -typecheck Sources/{Host,Sensor,Monitor,Publisher,Engine,Shared}.swift
xcrun swiftc "${flags[@]}" -D STATUS_TESTS Sources/{Host,Sensor,Monitor,Publisher,Engine,Shared}.swift Tests/StatusTests.swift -o "$work/status"
"$work/status" "$work/status.jsonl"
STATUS_FIXTURES="$work/status.jsonl" python3 -B -m unittest discover -s Tests -p 'test_*.py'
xcrun swiftc "${flags[@]}" -typecheck -application-extension Sources/{Engine,Shared,Face,Widget}.swift
xcrun swiftc "${flags[@]}" -Xlinker -dead_strip Sources/{Engine,Shared,Face}.swift Tests/Render.swift -o "$work/render"
"$work/render" "${PREVIEW:-$work/preview.png}"
"$work/render" "$work/compact.png" 140
echo "Host and extension type checks and SwiftUI rendering passed"
