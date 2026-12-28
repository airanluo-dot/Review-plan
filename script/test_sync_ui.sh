#!/bin/bash
# The simulated GitHub graph is compiled only in this dedicated Debug build.
# UI tests use a fresh UUID profile and never contact a personal repository.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .evidence/Sync
result="$PWD/.evidence/Sync/CloudUI-$(date +%s).xcresult"
if [[ $# -eq 0 ]]; then
    set -- -only-testing:ReviewPlanUITests/CloudWorkspaceTests -only-testing:ReviewPlanUITests/CloudReviewTests \
        -only-testing:ReviewPlanUITests/CloudConcurrencyTests -only-testing:ReviewPlanUITests/CloudDownloadTests
fi
printf '%s\n' "$result" > .evidence/Sync/last-ui.path
xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/CloudUI \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG REVIEWPLAN_SYNC_UI' \
    -resultBundlePath "$result" -parallel-testing-enabled NO "$@" test
