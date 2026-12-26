#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo '请在装有 Xcode 的 Mac 上运行。' >&2; exit 1; }
mode="${1:-run}"
app="$PWD/DerivedData/Build/Products/Debug/Review plan.app"
# Ask the app to save and terminate normally. Never force-quit a window with an unresolved draft.
if pgrep -x 'Review plan' >/dev/null; then
    osascript -e 'tell application id "io.github.airanluo-dot.ReviewPlan" to quit'
    if pgrep -x 'Review plan' >/dev/null; then echo '请先处理未保存的更改。' >&2; exit 1; fi
fi
xcodebuild -quiet -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Debug -derivedDataPath DerivedData build
case "$mode" in
    run) /usr/bin/open -n "$app" ;;
    --debug) lldb -- "$app/Contents/MacOS/Review plan" ;;
    --verify) /usr/bin/open -n "$app"; sleep 2; pgrep -x 'Review plan' >/dev/null ;;
    --logs) /usr/bin/open -n "$app"; /usr/bin/log stream --info --predicate 'process == "Review plan"' ;;
    --telemetry) /usr/bin/open -n "$app"; /usr/bin/log stream --info --predicate 'subsystem == "io.github.airanluo-dot.ReviewPlan"' ;;
    *) echo 'usage: ./script/build_and_run.sh [--verify|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
