#!/bin/bash
# Produce four release assets. Never launch or copy an app to Applications.
set -euo pipefail
usage() {
    echo 'usage: ./script/package_release.sh OUTPUT_DIRECTORY NOTES.txt [--developer-id "Developer ID Application: … (TEAMID)" [--notary-profile NAME]]' >&2
    exit 2
}
[[ $# -ge 2 && -f "$2" ]] || usage
if [[ $# -ne 2 ]]; then
    [[ ( $# -eq 4 || $# -eq 6 ) && "$3" == --developer-id && -n "$4" ]] || usage
    if [[ $# -eq 6 ]]; then [[ "$5" == --notary-profile && -n "$6" ]] || usage; fi
fi
mkdir -p "$1"
output="$(cd "$1" && pwd -P)"
notes="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
shift 2
cd "$(dirname "$0")/.."
source script/workspace.sh
reviewplan_begin_build release
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export REVIEW_PLAN_EVIDENCE="$REVIEWPLAN_BUILD_SESSION/Input"
mkdir "$REVIEW_PLAN_EVIDENCE"
./script/verify_mac.sh release
target="$REVIEWPLAN_BUILD_SESSION/Stage"
ditto -x -k "$REVIEW_PLAN_EVIDENCE/ReviewPlan-macOS27-arm64.zip" "$target"
app="$target/ReviewPlan.app"
python3 -B script/inspect_release.py "$app"
version="$(plutil -extract ReviewPlanReleaseVersion raw -o - "$app/Contents/Info.plist")"
base="ReviewPlan-$version-macOS27-arm64"
assets=("$base.dmg" "$base.zip" ReviewPlan-update.json SHA256SUMS.txt)
for file in "${assets[@]}"; do
    [[ ! -e "$output/$file" && ! -L "$output/$file" ]] || { echo "Output already exists: $file" >&2; exit 1; }
done
if [[ $# -gt 0 ]]; then
    python3 -B script/developer_id.py app "$app" "$@"
else
    echo "Local signing only. Developer ID and notarization not requested."
fi
./script/package_dmg.sh "$app"
if [[ $# -gt 0 ]]; then
    python3 -B script/developer_id.py dmg "$target/$base.dmg" "$@"
fi
./script/package_update.sh "$app" "$notes"
(
    cd "$target"
    shasum -a 256 "$base.dmg" "$base.zip" ReviewPlan-update.json >SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)
for file in "${assets[@]}"; do
    cp -n "$target/$file" "$output/"
    cmp "$target/$file" "$output/$file"
done
echo "Verified ReviewPlan $version release assets."
