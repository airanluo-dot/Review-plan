#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo '需要 Apple Silicon Mac。' >&2; exit 1; }
[[ $# -eq 1 ]] || { echo '用法：./script/package_dmg.sh "/path/to/ReviewPlan.app"' >&2; exit 1; }
folder="$(cd "$(dirname "$1")" && pwd -P)"
app="$folder/$(basename "$1")"
cd "$(dirname "$0")/.."
python3 -c 'import sys; assert sys.version_info >= (3, 11)' || { echo '打包需要 Python 3.11 或更新版本。' >&2; exit 1; }
source script/workspace.sh
reviewplan_begin_build dmg
stage="$REVIEWPLAN_BUILD_SESSION"
# The existing installer-only CI passes the intended app path. Keep only
# its ZIP between steps, and re-verify in this private staging directory.
from_archive=0
if [[ ! -d "$app" && "$app" == "$folder/ReviewPlan.app" && "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${INSTALLER_ONLY:-}" == true ]]; then
    ditto -x -k "$folder/ReviewPlan-macOS27-arm64.zip" "$stage/Unpacked"
    app="$stage/Unpacked/ReviewPlan.app"
    from_archive=1
fi
[[ -d "$app/Contents" && ! -L "$app" ]] || exit 1
python3 -m venv "$stage/env"
"$stage/env/bin/python" -m pip install --disable-pip-version-check --only-binary=:all: --require-hashes -r script/installer/requirements.txt
"$stage/env/bin/python" -B script/installer/package.py "$app"
if [[ "$from_archive" == 1 ]]; then
    cp -n "$stage"/Unpacked/ReviewPlan-*.dmg "$folder/"
fi
