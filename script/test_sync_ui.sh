#!/bin/bash
# The simulated GitHub graph is compiled only in this dedicated Testing build.
# UI tests use a fresh UUID profile and never contact a personal repository.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
source script/workspace.sh
reviewplan_begin_build sync-ui
mkdir -p .evidence/Sync
if [[ "${1:-}" == --compile-only ]]; then
    xcodebuild -quiet -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Testing \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$REVIEWPLAN_DERIVED" \
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG REVIEWPLAN_SYNC_UI REVIEWPLAN_TESTING' build-for-testing
    python3 -B script/inspect_internal.py "$REVIEWPLAN_DERIVED/Build/Products/Testing/ReviewPlan Tests.app" Tests
    exit
fi
mkdir -p .evidence/Sync/UI.noindex
result="$PWD/.evidence/Sync/UI.noindex/CloudUI-$(date +%s).xcresult"
if [[ $# -eq 0 ]]; then
    set -- -only-testing:ReviewPlanUITests/CloudWorkspaceTests -only-testing:ReviewPlanUITests/CloudReviewTests \
        -only-testing:ReviewPlanUITests/CloudConcurrencyTests -only-testing:ReviewPlanUITests/CloudDownloadTests
fi
printf '%s\n' "$result" > .evidence/Sync/last-ui.path
xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Testing \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$REVIEWPLAN_DERIVED" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG REVIEWPLAN_SYNC_UI' \
    -resultBundlePath "$result" -parallel-testing-enabled NO "$@" test
