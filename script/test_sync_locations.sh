#!/bin/bash
# Standalone AppKit / Foundation test profile with a fresh UUID.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
scratch="$PWD/.build/location-probe"
swift build --target StudyStore --scratch-path "$scratch"
bin="$(swift build --scratch-path "$scratch" --show-bin-path)"
xcrun swiftc -DDEBUG -DREVIEWPLAN_RELOCATION_PROBE -swift-version 5 \
    -target arm64-apple-macosx27.0 -I "$bin" App/Services/LibraryLocation.swift \
    Tests/SyncTests/CloudAuth/NativeRelocationProbe.swift "$bin/StudyCore.o" "$bin/StudyStore.o" \
    -o "$scratch/LocationCheck"
"$scratch/LocationCheck"
