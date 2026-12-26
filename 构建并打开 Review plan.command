#!/bin/bash
# Local build for Finder. Reuse the same checks as the Release job.
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
function build_error() {
    printf '\n%s\n' "$1" >&2
    exit 1
}
[[ "$(uname -s)" == Darwin ]] || build_error '请在装有完整 Xcode 27 的 Apple Silicon Mac 上运行。'
if [[ "$(uname -m)" != arm64 ]]; then
    if [[ "$(/usr/sbin/sysctl -n sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
        exec /usr/bin/arch -arm64 /bin/bash "$root/构建并打开 Review plan.command"
    fi
    build_error '需要 Apple Silicon Mac。'
fi
[[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]] || build_error '需要 macOS 27 或更新系统。'
[[ -d ReviewPlan.xcodeproj && -x script/verify_mac.sh ]] || build_error '请先解压完整工程，再打开本文件。'

# Use Xcode for this process only. Do not change the Mac's xcode-select setting.
function choose_xcode() {
    local candidate sdk
    for candidate in "${DEVELOPER_DIR:-}" "$(xcode-select -p 2>/dev/null || true)" \
        /Applications/Xcode.app/Contents/Developer /Applications/Xcode*.app/Contents/Developer \
        "$HOME"/Applications/Xcode*.app/Contents/Developer; do
        [[ -n "$candidate" && -x "$candidate/usr/bin/xcodebuild" ]] || continue
        sdk="$(DEVELOPER_DIR="$candidate" xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
        if [[ "$sdk" =~ ^([0-9]+) && "${BASH_REMATCH[1]}" -eq 27 ]]; then
            export DEVELOPER_DIR="$candidate"
            return 0
        fi
    done
    return 1
}
choose_xcode || build_error '需要完整 Xcode 27 及 macOS 27 SDK。请先安装并打开一次 Xcode。独立命令行工具缺少本应用需要的 SwiftUI 宏。'
printf '正在本机构建 Review plan，稍后会检查签名、内置资料和处理器架构。\n'
case "${1:-}" in
    "")
        mkdir -p "$root/dist"
        export REVIEW_PLAN_EVIDENCE
        REVIEW_PLAN_EVIDENCE="$(mktemp -d "$root/dist/Review plan-XXXXXXXX")"
        ;;
    --verify-only)
        [[ -d "${REVIEW_PLAN_EVIDENCE:-}" ]] || build_error '缺少独立的验证目录。'
        [[ ! -e "$REVIEW_PLAN_EVIDENCE/Review plan.app" && ! -e "$REVIEW_PLAN_EVIDENCE/Review-plan-macOS27-arm64.zip" ]] ||
            build_error '验证目录已有构建产物，请选择新目录。'
        ;;
    *) build_error '请在访达双击此文件。' ;;
esac
if ! ./script/verify_mac.sh release; then
    build_error '构建未完成。请查看上方的 Xcode 提示，或用 Xcode 打开 ReviewPlan.xcodeproj。已有应用和资料库未被替换。'
fi
archive="$REVIEW_PLAN_EVIDENCE/Review-plan-macOS27-arm64.zip"
/usr/bin/ditto -x -k "$archive" "$REVIEW_PLAN_EVIDENCE"
app="$REVIEW_PLAN_EVIDENCE/Review plan.app"
/usr/bin/codesign --verify --strict --deep "$app"
python3 script/inspect_release.py "$app"
printf '\n已生成应用和压缩包，位置为 %s\n' "$REVIEW_PLAN_EVIDENCE"
if [[ "${1:-}" == --verify-only ]]; then
    printf 'Verified the unzipped local build and signature.\n'
    exit 0
fi
/usr/bin/open -R "$app"
if /usr/bin/pgrep -x 'Review plan' >/dev/null; then
    printf '检测到 Review plan 正在运行。请保存当前工作，正常退出后，再打开访达中选中的新应用。\n'
else
    /usr/bin/open "$app"
fi
