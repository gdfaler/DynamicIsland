#!/bin/bash
# Builds and runs the regression checks (Tests/main.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/App.swift ]]; then sources+=("$file"); fi
done
swiftc -swift-version 5 -target arm64-apple-macos14.0 "${sources[@]}" Tests/main.swift -o "$out/tests"
"$out/tests" -haptics NO -reactiveViz NO -expandOnHover YES -fileShelf YES
