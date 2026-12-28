#!/bin/bash
# Run only this script's subprocesses against newly generated independent roots.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build --target StudyStore --scratch-path .build/recovery-lib
bin="$PWD/.build/recovery-lib/debug"
mkdir -p "$PWD/.build/CloudCrashProbe"
xcrun swiftc -parse-as-library -D DEBUG -D REVIEWPLAN_SYNC_UI -swift-version 5 -target arm64-apple-macosx27.0 \
    -package-name ReviewPlan -I "$bin" "$bin/StudyCore.o" "$bin/StudyStore.o" \
    Tests/SyncTests/CloudEngine/MemoryRemote.swift script/CloudSyncCrashFixture.swift \
    script/CloudCrashProbe.swift -o "$bin/CloudCrashProbe"
"$bin/CloudCrashProbe" "$PWD/.build/CloudCrashProbe"
