#!/bin/bash
# Fill only a fresh, bounded disk image. Never run the pressure executable
# against the host filesystem or a real library. No administrator rights used.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || exit 2
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build --target StudyStore --scratch-path .build/recovery-lib
bin="$PWD/.build/recovery-lib/debug"
xcrun swiftc -parse-as-library -D DEBUG -D REVIEWPLAN_SYNC_UI -swift-version 5 -target arm64-apple-macosx27.0 \
    -package-name ReviewPlan -I "$bin" "$bin/StudyCore.o" "$bin/StudyStore.o" \
    Tests/SyncTests/CloudEngine/MemoryRemote.swift script/CloudDiskProbe.swift -o "$bin/CloudDiskProbe"
python3 -B script/test_sync_disk.py "$bin/CloudDiskProbe"
