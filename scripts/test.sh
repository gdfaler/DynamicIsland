#!/bin/bash
# Builds and runs the regression checks (Tests/main.swift).
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -target arm64-apple-macos14.0 \
    Sources/{Players,NowPlaying,MediaRemoteSource,AudioMeter,Backdrop,Localization,Updates,SelfUpdater,Activities,Downloads,Countdown}.swift Tests/main.swift \
    -o "$out/tests"
"$out/tests"
