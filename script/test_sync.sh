#!/bin/bash
# The macOS command-line tools include Swift Testing, but don't ship XCTest or
# the SwiftUI compiler plugin. Use the real Store and Core sources in isolation.
set -euo pipefail
cd "$(dirname "$0")/.."
group="${1:-all}"
case "$group" in
  all) testdir=Tests/SyncTests ;;
  CloudAuth|CloudTransport|CloudFormat|CloudEngine) testdir="Tests/SyncTests/$group" ;;
  *) echo "usage: $0 [all|CloudAuth|CloudTransport|CloudFormat|CloudEngine] [swift test arguments...]" >&2; exit 2 ;;
esac
if [[ $# -gt 0 ]]; then shift; fi
source script/workspace.sh
reviewplan_begin_build sync
dir="$REVIEWPLAN_NO_INDEX/SyncTests-$group"
if [[ "$group" == CloudEngine && -n "${REVIEWPLAN_WIRE_EVIDENCE:-}" ]]; then
    dir="$dir-Wire"
fi
mkdir -p "$dir/Sources" "$dir/Tests"
ln -sfn "$PWD/Sources/StudyStore" "$dir/Sources/StudyStore"
ln -sfn "$PWD/Sources/StudyCore" "$dir/Sources/StudyCore"
if [[ "$group" == CloudEngine ]]; then
    # Archive/restore integration cases share the in-memory vault builder
    # with CloudFormat. Stage both links outside the source checkout.
    mkdir -p "$dir/EngineTests"
    ln -sfn "$PWD/$testdir" "$dir/EngineTests/CloudEngine"
    ln -sfn "$PWD/Tests/SyncTests/CloudFormat/VaultTestKit.swift" "$dir/EngineTests/VaultTestKit.swift"
    ln -sfn "$dir/EngineTests" "$dir/Tests/SyncTests"
else
    ln -sfn "$PWD/$testdir" "$dir/Tests/SyncTests"
fi
ln -sfn "$PWD/Docs" "$dir/Docs"
ln -sfn "$PWD/Examples" "$dir/Examples"
cat > "$dir/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "ReviewPlanSyncChecks", platforms: [.macOS("27.0")],
    targets: [.target(name: "StudyCore"), .target(name: "StudyStore", dependencies: ["StudyCore"]),
              .testTarget(name: "SyncTests", dependencies: ["StudyStore"])],
    swiftLanguageModes: [.v5])
SWIFT
export REVIEWPLAN_SOURCE_ROOT="$PWD"
TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" swift test --package-path "$dir" --disable-xctest "$@"
