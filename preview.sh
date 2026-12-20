#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macosx14.0 \
    Sources/{Engine,Shared,Face}.swift Tests/ReadmePreview.swift -o "$work/preview"
mkdir -p Docs
"$work/preview" "$work/raw.png"
xcrun pngcrush -q -rem eXIf "$work/raw.png" "$work/preview.png"
cp "$work/preview.png" Docs/Preview.png
