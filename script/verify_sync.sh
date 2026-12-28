#!/bin/bash
# Local Mac and loopback checks only. Real GitHub writes, provisioning, webhook
# registration, deployment and notarization have no path through this runner.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
usage() {
    cat <<'HELP'
Usage
  ./script/verify_sync.sh [--contracts] [--keychain] [--transport] [--disk]
                          [--large] [--ui] [--reference DropSpace-checkout] [--all-local]

Default checks cover the core, SwiftUI components, local HTTPS service, file events,
crash recovery, command-line import, attachment preview, build and isolated launch.
--all-local includes contracts, synthetic Keychain items, Git LFS, APFS and large fixtures.
It does not run desktop UI tests or the optional original C# engine.
--ui requires an unlocked dedicated Mac desktop.
--reference reads only the fixed original source revision.
No real GitHub account, push, deployment, macOS setting change or production profile is used.
HELP
}
contracts=0
keychain=0
transport=0
disk=0
large=0
ui=0
reference=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --contracts) contracts=1 ;;
        --keychain) keychain=1 ;;
        --transport) transport=1 ;;
        --disk) disk=1 ;;
        --large) large=1 ;;
        --ui) ui=1 ;;
        --all-local) contracts=1; keychain=1; transport=1; disk=1; large=1 ;;
        --reference)
            [[ $# -gt 1 && -d "$2" ]] || { usage >&2; exit 2; }
            reference="$(cd "$2" && pwd -P)"
            shift ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    echo 'Run this suite on an Apple Silicon Mac.' >&2
    exit 2
fi
unset REVIEWPLAN_PUBLIC_LINK_SMOKE REVIEWPLAN_CLI_ROUNDTRIP REVIEWPLAN_LFS_STRESS REVIEWPLAN_LOCAL_LFS_FIXTURE
unset REVIEWPLAN_ENGINE_FILES REVIEWPLAN_ENGINE_BYTES REVIEWPLAN_CHECK_LATENCY REVIEWPLAN_EDIT_GIB
unset REVIEWPLAN_WIRE_EVIDENCE REVIEWPLAN_LARGE_TEXT REVIEW_PLAN_KEYCHAIN_TESTS REVIEWPLAN_BROKER_NODE
unset REVIEW_PLAN_CLOUD_FIXTURE REVIEW_PLAN_TEST_PROFILE REVIEW_PLAN_DARK
if [[ "$keychain" == 1 ]]; then export REVIEW_PLAN_KEYCHAIN_TESTS=1; fi
if command -v node >/dev/null; then export REVIEWPLAN_BROKER_NODE="$(command -v node)"; fi
mkdir -p .evidence/Sync
report="$(mktemp -d "$PWD/.evidence/Sync/run-$(date -u +%Y%m%dT%H%M%SZ).XXXXXXXX")"
export REVIEW_PLAN_EVIDENCE="$report/build"
mkdir -p "$REVIEW_PLAN_EVIDENCE"
printf 'Verification directory %s\n' "$report"
results="$report/exit-codes.tsv"
printf 'check\tstarted_utc\tended_utc\texit_code\tstatus\tlog\n' > "$results"
failed=0
utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
verify_step() {
    local label="$1" begin end rc outcome
    shift
    begin="$(utc)"
    printf '[%s] %s\n' "$begin" "$label"
    if "$@" > "$report/$label.log" 2>&1; then
        rc=0
        outcome=passed
    else
        rc=$?
        outcome=failed
        failed=1
    fi
    end="$(utc)"
    printf '%s\t%s\t%s\t%d\t%s\t%s.log\n' "$label" "$begin" "$end" "$rc" "$outcome" "$label" >> "$results"
    printf '  %s exit %d\n' "$outcome" "$rc"
}
unrun() {
    printf '%s\t-\t-\t-\t%s\t-\n' "$1" "${2:-not_run}" >> "$results"
}
versions() {
    sw_vers && uname -m && xcodebuild -version && xcrun swift --version && git --version &&
        sysctl -n machdep.cpu.brand_string hw.memsize
    if command -v node >/dev/null; then node --version; fi
    if [[ -e .git ]]; then git rev-parse HEAD; git branch --show-current; fi
}
service_tests() {
    (cd Service && node --test test/*.test.mjs)
}
verify_step machine versions
if [[ -n "$reference" ]]; then
    verify_step download-routes python3 -B script/check_download_routes.py --self-test --dropspace "$reference"
else
    verify_step download-routes python3 -B script/check_download_routes.py --self-test
fi
verify_step core ./script/verify_mac.sh core
verify_step service service_tests
verify_step process-crash ./script/test_sync_crash.sh
verify_step file-events ./script/test_sync_events.sh
verify_step native-locations ./script/test_sync_locations.sh
verify_step native-components ./script/test_sync_components.sh
verify_step command-line ./script/test_cloud_transport_cli.sh
verify_step native-preview ./script/test_cloud_transport_preview.sh
if [[ "$contracts" == 1 ]]; then verify_step wire-contracts ./script/test_sync_contracts.sh
else unrun wire-contracts; fi
if [[ "$disk" == 1 ]]; then verify_step apfs-pressure ./script/test_sync_disk.sh
else unrun apfs-pressure; fi
if [[ "$transport" == 1 ]]; then
    verify_step tls-lfs ./script/test_cloud_transport.sh
    verify_step restart-lfs ./script/test_cloud_transport.sh --crash
else
    unrun tls-lfs
    unrun restart-lfs
fi
if [[ -n "$reference" ]]; then
    verify_step original-engine ./script/test_cloud_transport_reference.sh "$reference"
else unrun original-engine; fi
if [[ "$large" == 1 ]]; then
    verify_step large-text env REVIEWPLAN_LARGE_TEXT=1 ./script/test_sync.sh CloudTransport -c release \
        --filter giantUTF8OriginalHasBoundedPeakAndExactImportExport
    if [[ "$transport" == 1 ]]; then
        verify_step near-limit-lfs ./script/test_cloud_transport.sh --near-limit
    else unrun near-limit-lfs; fi
    verify_step capacity ./script/benchmark_cloud.sh
    verify_step native-performance ./script/verify_mac.sh benchmark
else
    unrun large-text
    unrun near-limit-lfs
    unrun capacity
    unrun native-performance
fi
verify_step debug-launch ./script/build_and_run.sh --verify
verify_step ui-compile xcodebuild -quiet -project ReviewPlan.xcodeproj -scheme ReviewPlan -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/CloudUI \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG REVIEWPLAN_SYNC_UI' build-for-testing
if [[ "$ui" == 1 ]]; then
    if /usr/sbin/ioreg -n Root -d1 -a | python3 -c \
        'import sys,plistlib;sys.exit(0 if plistlib.loads(sys.stdin.buffer.read()).get("IOConsoleLocked") is False else 1)'; then
        verify_step native-ui ./script/verify_mac.sh ui
        verify_step sync-ui ./script/test_sync_ui.sh
    else
        unrun native-ui blocked_environment
        unrun sync-ui blocked_environment
        failed=1
        echo "UI tests require an unlocked desktop." >&2
    fi
else
    unrun native-ui
    unrun sync-ui
fi
verify_step release ./script/verify_mac.sh release
printf 'Summary %s\n' "$results"
cat "$results"
exit "$failed"
