#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# A local Xcode selection must not require changing system xcode-select.
if [[ -z "${DEVELOPER_DIR:-}" && -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
[[ "$(uname -s)" == Darwin ]] || { echo '请在装有 Xcode 的 Mac 上运行。' >&2; exit 1; }
[[ "$(uname -m)" == arm64 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]] ||
    { echo '需要搭载 Apple Silicon 且使用 macOS 27 或更新系统的 Mac。' >&2; exit 1; }
[[ "$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)" -ge 27 ]] ||
    { echo '请选择 Xcode 27 和 macOS 27 SDK。' >&2; exit 1; }
mode="${1:-run}"
app="$PWD/DerivedData/Build/Products/Debug/ReviewPlan.app"
# Ask the app to save and terminate normally. Never force-quit a window with an unresolved draft.
if [[ "$mode" != --verify ]] && pgrep -x 'Review plan' >/dev/null; then echo '请先保存并退出旧版，再启动 ReviewPlan。' >&2; exit 1; fi
if [[ "$mode" != --verify ]] && pgrep -x 'ReviewPlan' >/dev/null; then
    osascript -e 'tell application id "io.github.airanluo-dot.ReviewPlan" to quit'
    if pgrep -x 'ReviewPlan' >/dev/null; then echo '请先处理未保存的更改。' >&2; exit 1; fi
fi
xcodebuild -quiet -project ReviewPlan.xcodeproj -scheme ReviewPlan -destination 'platform=macOS,arch=arm64' \
    -configuration Debug -derivedDataPath DerivedData build
case "$mode" in
    run) /usr/bin/open -n "$app" ;;
    --debug) lldb -- "$app/Contents/MacOS/ReviewPlan" ;;
    --verify)
        mkdir -p .build/LaunchCheck
        xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx27.0 \
            script/VerifyDebugLaunch.swift -o .build/LaunchCheck/verify
        .build/LaunchCheck/verify "$app"
        ;;
    --logs) /usr/bin/open -n "$app"; /usr/bin/log stream --info --predicate 'process == "ReviewPlan"' ;;
    --telemetry) /usr/bin/open -n "$app"; /usr/bin/log stream --info --predicate 'subsystem == "io.github.airanluo-dot.ReviewPlan"' ;;
    *) echo 'usage: ./script/build_and_run.sh [--verify|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
