#!/bin/bash
# Host the real SwiftUI/AppKit controls in unpresented NSWindows. This verifies
# view layout and native accessibility without driving the user's desktop.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
source script/workspace.sh
reviewplan_begin_build native-panels
dir="$REVIEWPLAN_NO_INDEX/NativeChecks"
mkdir -p "$dir/Sources/ReviewPlanPresentation" "$dir/Tests" "$dir/Fixtures" .evidence/Sync/components
for library in StudyCore StudyStore StudyMath StudyCanvas StudyAtlas; do
    ln -sfn "$PWD/Sources/$library" "$dir/Sources/$library"
done
ln -sfn "$PWD/App" "$dir/Sources/ReviewPlanPresentation/App"
ln -sfn "$PWD/Tests/SyncTests/CloudEngine/MemoryRemote.swift" "$dir/Sources/ReviewPlanPresentation/MemoryRemote.swift"
ln -sfn "$PWD/Tests/NativeComponents" "$dir/Tests/NativeComponents"
cat > "$dir/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "NativeChecks", platforms: [.macOS("27.0")],
    targets: [
        .target(name: "StudyCore"),
        .target(name: "StudyMath"),
        .target(name: "StudyAtlas", dependencies: ["StudyCore"]),
        .target(name: "StudyCanvas", dependencies: ["StudyMath"]),
        .target(name: "StudyStore", dependencies: ["StudyCore"]),
        .executableTarget(name: "ReviewPlanPresentation",
            dependencies: ["StudyCore", "StudyStore", "StudyMath", "StudyCanvas", "StudyAtlas"],
            exclude: ["App/ReviewPlan.icon", "App/ReviewPlanDev.icon", "App/ReviewPlanTests.icon"],
            swiftSettings: [.define("REVIEWPLAN_SYNC_UI")]),
        .testTarget(name: "NativeComponents", dependencies: ["ReviewPlanPresentation", "StudyStore", "StudyCore", "StudyAtlas", "StudyMath"])
    ], swiftLanguageModes: [.v5])
SWIFT
export REVIEW_PLAN_TEST_PROFILE="$(uuidgen)"
export REVIEW_PLAN_CLOUD_FIXTURE=connect
export REVIEWPLAN_SOURCE_ROOT="$PWD"
export REVIEWPLAN_COMPONENT_ROOT="$dir/Fixtures"
export REVIEWPLAN_COMPONENT_EVIDENCE="$PWD/.evidence/Sync/components"
TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" swift test --package-path "$dir" --no-parallel "$@"
