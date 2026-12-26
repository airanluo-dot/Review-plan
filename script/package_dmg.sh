#!/bin/bash
set -euo pipefail
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo '需要 Apple Silicon Mac。' >&2; exit 1; }
[[ $# -eq 1 && -d "$1/Contents" ]] || { echo '用法：./script/package_dmg.sh "/path/to/ReviewPlan.app"' >&2; exit 1; }
app="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."
python3 -c 'import sys; assert sys.version_info >= (3, 11)' || { echo '打包需要 Python 3.11 或更新版本。' >&2; exit 1; }
stage="$(mktemp -d -t ReviewPlan-Packaging)"
trap 'rm -rf "$stage"' EXIT
python3 -m venv "$stage/env"
"$stage/env/bin/python" -m pip install --disable-pip-version-check --only-binary=:all: --require-hashes -r script/installer/requirements.txt
"$stage/env/bin/python" -B script/installer/package.py "$app"
