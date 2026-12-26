#!/bin/bash
# Local-only build using Apple's Command Line Tools and the real macOS SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || exit 1
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]] || exit 1
[[ "$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)" == 27 ]] || exit 1
root="${REVIEW_PLAN_EVIDENCE:?缺少构建目录}"
[[ -d "$root" && ! -e "$root/Review-plan-macOS27-arm64.zip" ]] || exit 1
work="$(mktemp -d "$root/.stage-XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/Review plan.app"
build=(xcrun --sdk macosx swift build --arch arm64 -c release --scratch-path "$PWD/DerivedData/SwiftPM")
"${build[@]}" --product ReviewPlanLocal
directory="$("${build[@]}" --show-bin-path)"
python3 -B script/assemble_local.py "$directory/ReviewPlanLocal" "$app"
/usr/bin/codesign --force --sign - --options runtime --entitlements Config/ReviewPlan.entitlements "$app"
/usr/bin/codesign --verify --strict --deep "$app"
python3 -B script/inspect_release.py "$app"
/usr/bin/ditto -c -k --keepParent "$app" "$root/Review-plan-macOS27-arm64.zip"
