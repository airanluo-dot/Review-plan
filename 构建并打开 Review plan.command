#!/bin/bash
# Local build for Finder. Reuse the same checks as the Release job.
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
function build_error() {
    printf '\n%s\n' "$1" >&2
    exit 1
}
[[ "$(uname -s)" == Darwin ]] || build_error '请在有 macOS 27 SDK 的 Apple Silicon Mac 上运行。'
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
if choose_xcode; then
    builder=(./script/verify_mac.sh release)
elif [[ -x /Library/Developer/CommandLineTools/usr/bin/swift ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
    sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
    [[ "$sdk" == 27 || "$sdk" == 27.* ]] || build_error '需要含 macOS 27 SDK 的 Apple 命令行工具或 Xcode 27。'
    builder=(./script/package_swiftpm.sh)
else
    if [[ -t 0 && ! -d /Library/Developer/CommandLineTools ]] &&
        /usr/bin/osascript -e 'display dialog "本机构建需要 Apple 命令行工具。是否打开系统安装器？安装完成后请重新双击此文件。" buttons {"取消", "打开系统安装器"} default button "打开系统安装器" cancel button "取消" with title "构建 Review plan"' >/dev/null 2>&1; then
        /usr/bin/xcode-select --install
        printf '请在系统窗口中确认。安装完成后，再次打开本文件即可。\n'
        exit 0
    fi
    build_error '请先安装并打开 Xcode 27，或安装含 macOS 27 SDK 的 Apple 命令行工具，再打开本文件。'
fi
printf '正在本机构建 Review plan，稍后会检查签名、内置资料和处理器架构。\n'
mkdir -p "$root/dist"
export REVIEW_PLAN_EVIDENCE
REVIEW_PLAN_EVIDENCE="$(mktemp -d "$root/dist/Review plan-XXXXXXXX")"
if ! "${builder[@]}"; then
    build_error '构建未完成。请查看上方的 Xcode 提示，或用 Xcode 打开 ReviewPlan.xcodeproj。已有应用和资料库未被替换。'
fi
archive="$REVIEW_PLAN_EVIDENCE/Review-plan-macOS27-arm64.zip"
/usr/bin/ditto -x -k "$archive" "$REVIEW_PLAN_EVIDENCE"
app="$REVIEW_PLAN_EVIDENCE/Review plan.app"
/usr/bin/codesign --verify --strict --deep "$app"
python3 script/inspect_release.py "$app"
printf '\n已生成应用和压缩包，位置为 %s\n' "$REVIEW_PLAN_EVIDENCE"
/usr/bin/open -R "$app"
if /usr/bin/pgrep -x 'Review plan' >/dev/null; then
    printf '检测到 Review plan 正在运行。请保存当前工作，正常退出后，再打开访达中选中的新应用。\n'
else
    /usr/bin/open "$app"
fi
