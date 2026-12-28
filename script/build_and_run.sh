#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]] ||
    { echo '需要 Apple Silicon 和 macOS 27 或更新系统。' >&2; exit 1; }
[[ "$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)" -eq 27 ]] ||
    { echo '请选择 Xcode 27 和 macOS 27 SDK。' >&2; exit 1; }
mode="${1:-run}"
case "$mode" in
    run|--debug|--verify|--logs|--telemetry) ;;
    *) echo 'usage: ./script/build_and_run.sh [--verify|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
source script/workspace.sh
reviewplan_begin_build dev
app="$REVIEWPLAN_DERIVED/Build/Products/Debug/ReviewPlan Dev.app"
xcodebuild -quiet -project ReviewPlan.xcodeproj -scheme ReviewPlan -destination 'platform=macOS,arch=arm64' \
    -configuration Debug -derivedDataPath "$REVIEWPLAN_DERIVED" build
python3 -B script/inspect_internal.py "$app" Dev
case "$mode" in
    run) /usr/bin/open -n -W "$app" ;;
    --debug) lldb -- "$app/Contents/MacOS/ReviewPlan Dev" ;;
    --verify)
        xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx27.0 \
            script/VerifyDebugLaunch.swift -o "$REVIEWPLAN_BUILD_SESSION/verify"
        "$REVIEWPLAN_BUILD_SESSION/verify" "$app"
        ;;
    --logs|--telemetry)
        if [[ "$mode" == --logs ]]; then filter='process == "ReviewPlan Dev"'
        else filter='subsystem == "io.github.airanluo-dot.ReviewPlan.Dev"'; fi
        /usr/bin/log stream --info --predicate "$filter" &
        stream=$!
        /usr/bin/open -n -W "$app" || { kill "$stream" 2>/dev/null || true; exit 1; }
        kill "$stream" 2>/dev/null || true
        wait "$stream" || true
        ;;
esac
