#!/bin/bash
# Exercise the real macOS FSEventStream and the app's settling policy against
# a disposable library. No UI, user data, repository credential or network.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build --target StudyStore --scratch-path .build/events-lib
bin="$PWD/.build/events-lib/debug"
mkdir -p "$PWD/.build/CloudEventsProbe"
xcrun swiftc -parse-as-library -D DEBUG -D REVIEWPLAN_SYNC_UI -swift-version 5 -target arm64-apple-macosx27.0 \
    -package-name ReviewPlan -I "$bin" "$bin/StudyCore.o" "$bin/StudyStore.o" \
    App/Services/DirectoryEvents.swift App/Sync/CloudDirectoryMonitor.swift \
    Tests/SyncTests/CloudEngine/MemoryRemote.swift script/CloudEventsProbe.swift -o "$bin/CloudEventsProbe"
"$bin/CloudEventsProbe" "$PWD/.build/CloudEventsProbe"
