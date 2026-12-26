#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo '需在安装了 Xcode 的 Mac 上运行。' >&2; exit 1; }
sw_vers
uname -m
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
swift test
swift run review-plan validate --strict content Examples/v2
