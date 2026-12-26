#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo '需在安装了 Xcode 的 Mac 上运行。' >&2; exit 1; }
sw_vers
uname -m
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" ]]; then mkdir -p "$REVIEW_PLAN_EVIDENCE"; fi
swift test
swift run review-plan validate --strict content Examples/v2 Examples/Editorial/v1 Examples/Editorial/v2
echo "Building Review plan Debug and Release"
build=(xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -destination 'platform=macOS' -derivedDataPath DerivedData)
"${build[@]}" -configuration Debug -quiet build
result="$PWD/DerivedData/UI-$(date +%s).xcresult"
function export_screenshots() {
    if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" && -d "$result" ]]; then
        output="$result-attachments"
        xcrun xcresulttool export attachments --path "$result" --output-path "$output" || return 0
        python3 - "$output" "$REVIEW_PLAN_EVIDENCE" <<'PY'
import sys, json, shutil, pathlib, re
source, target = map(pathlib.Path, sys.argv[1:])
for test in json.loads((source / "manifest.json").read_text()):
    for a in test["attachments"]:
        name = a["suggestedHumanReadableName"]
        print("XCUI attachment", name)
        if not re.match(r"^(\d\d-|failure)", name): continue
        file = source / a["exportedFileName"]
        if file.suffix.lower() == ".png":
            shutil.copyfile(file, target / pathlib.Path(name).name)
PY
    fi
}
trap export_screenshots EXIT
"${build[@]}" -configuration Debug -resultBundlePath "$result" -parallel-testing-enabled NO test
"${build[@]}" -configuration Release -quiet build
