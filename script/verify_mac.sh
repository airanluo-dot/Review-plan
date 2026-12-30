#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# A local Xcode selection must not require changing system xcode-select.
if [[ -z "${DEVELOPER_DIR:-}" && -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
[[ "$(uname -s)" == Darwin ]] || { echo '需在安装了 Xcode 的 Apple Silicon Mac 上运行。' >&2; exit 1; }
sw_vers
uname -m
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
sysctl -n machdep.cpu.brand_string
[[ "$(uname -m)" == arm64 && "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]]
[[ "$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)" -eq 27 ]]
if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" ]]; then mkdir -p "$REVIEW_PLAN_EVIDENCE"; fi
source script/workspace.sh
reviewplan_begin_build verify
build=(xcodebuild -project ReviewPlan.xcodeproj -scheme ReviewPlan -destination 'platform=macOS,arch=arm64' -derivedDataPath "$REVIEWPLAN_DERIVED")

function verify_core() {
    python3 -B script/test_local_build.py
    python3 -B script/test_build_workspace.py
    # Backup fixtures must be outside the source repository, like real private backups.
    TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" swift test --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" --skip GitHubIntegrationTests
    swift run --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" review-plan validate --strict content Examples/Starter Examples/v2 Examples/Editorial/v1 Examples/Editorial/v2 Examples/Chronology/v1 Examples/Chronology/v2 Examples/Learning/Course
}

function export_screenshots() {
    if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" && -d "$result" ]]; then
        output="$result-attachments"
        xcrun xcresulttool export attachments --path "$result" --output-path "$output" || return 0
        python3 - "$output" "$REVIEW_PLAN_EVIDENCE" <<'PY'
import sys, json, shutil, pathlib, re
source, target = map(pathlib.Path, sys.argv[1:])
for test in json.loads((source / "manifest.json").read_text()):
    for a in test["attachments"]:
        name = pathlib.Path(a["suggestedHumanReadableName"]).name
        file = source / a["exportedFileName"]
        if re.match(r"^(\d\d-|failure)", name) and file.suffix.lower() == ".png":
            shutil.copyfile(file, target / name)

PY
    fi
}

function verify_ui() {
    local test_scope=()
    if [[ "$1" == atlas ]]; then
        test_scope=(-only-testing:ReviewPlanUITests/AtlasFlowTests)
    elif [[ "$1" == recovery ]]; then
        test_scope=(
            -only-testing:ReviewPlanUITests/StudyFlowTests/testLearningWorkspacesAndNativeClassroomRoundTrip
            -only-testing:ReviewPlanUITests/StudyFlowTests/testReadingAccessibilityAndWindowSizes
        )
    else
        test_scope=(-skip-testing:ReviewPlanUITests/NativeReferenceTests)
    fi
    result="$REVIEWPLAN_DERIVED/UI-$(date +%s).xcresult"
    REVIEWPLAN_EXPORT_SHOTS=1
    "${build[@]}" -configuration Testing -quiet build || return $?
    python3 -B script/inspect_internal.py "$REVIEWPLAN_DERIVED/Build/Products/Testing/ReviewPlan Tests.app" Tests || return $?
    "${build[@]}" -configuration Testing -resultBundlePath "$result" -parallel-testing-enabled NO \
        "${test_scope[@]}" \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 100 \
        -maximum-test-execution-time-allowance 240 test
}

function verify_release() {
    "${build[@]}" -configuration Release -quiet build
    app="$REVIEWPLAN_DERIVED/Build/Products/Release/ReviewPlan.app"
    python3 script/inspect_release.py "$app"
    file "$app/Contents/MacOS/ReviewPlan"
    [[ "$(lipo -archs "$app/Contents/MacOS/ReviewPlan")" == arm64 ]]
    if [[ "${GITHUB_ACTIONS:-}" == true && "${INSTALLER_ONLY:-}" != true ]]; then
        # A clean, hosted runner has no user library or Apple signing identity.
        xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx27.0 \
            script/VerifyDebugLaunch.swift -o "$REVIEWPLAN_BUILD_SESSION/verify"
        "$REVIEWPLAN_BUILD_SESSION/verify" "$app"
        echo "Release launch verified on Apple Silicon"
    fi
    if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" ]]; then
        ditto -c -k --keepParent "$app" "$REVIEW_PLAN_EVIDENCE/ReviewPlan-macOS27-arm64.zip"
    fi
}

function verify_benchmark() {
    swift run --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" -c release review-bench 1000 20
    swift run --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" -c release review-bench learning 10000 30000
    swift run --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" -c release review-bench classroom 6000
    # Record the same AppKit workload in optimized mode; don't aggregate these
    # repeats with the functional test count from verify_core.
    REVIEW_PLAN_MATH_BENCHMARK=1 swift test --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" -c release \
        --filter 'AtlasNativeTests|PlotPerformanceTests'
}

# These checks need an unlocked, disposable Mac profile. Use the existing
# synthetic fixtures only. Keep running independent checks after a failure.
function verify_probes() {
    local failed=0 mode shot
    local files=()
    if [[ "${1:-}" == recovery ]]; then
        # Reproduce the exact failed test target on this standard public Mac:
        # the maximal expression must run on the normal detached task stack;
        # both full UI flows must pass their original assertions and audit.
        TMPDIR="$(getconf DARWIN_USER_TEMP_DIR)" swift test --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" --filter StudyMathTests \
            || { echo "FAILED math test target"; failed=1; }
        verify_ui recovery || { echo "FAILED study workspace or accessibility"; failed=1; }
        if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" && -n "$result" && -d "$result" ]]; then
            export_screenshots
        fi
        return "$failed"
    fi
    if [[ "${1:-}" == academic ]]; then
        # Three hosted component runs recorded a completely transparent
        # first-use bitmap, including a rebuilt host. Substitute only that
        # capture with an actual application XCUITest; all other component
        # assertions remain mandatory. Never enable this substitution locally.
        REVIEWPLAN_ACADEMIC_ACTUAL_UI=1 ./script/test_sync_components.sh \
            || { echo "FAILED sync components"; failed=1; }
        ./script/test_sync_ui.sh -only-testing:ReviewPlanUITests/StudyFlowTests/testAcademicFirstCourseFromSelectedLesson \
            || { echo "FAILED academic first-use application UI"; failed=1; }
        # A successful UI assertion alone is not sufficient for visual
        # evidence: export both real screenshots from the test result.
        result="$(cat .evidence/Sync/last-ui.path 2>/dev/null || true)"
        if [[ -n "${REVIEW_PLAN_EVIDENCE:-}" && -n "$result" && -d "$result" ]]; then
            export_screenshots
            for shot in 95-academic-first-use 96-academic-first-course-form; do
                files=("$REVIEW_PLAN_EVIDENCE"/"$shot"*.png)
                if [[ -s "${files[0]}" ]]; then
                    cp "${files[0]}" .evidence/Sync/components/
                else
                    echo "FAILED missing real UI evidence: $shot"
                    failed=1
                fi
            done
        else
            echo "FAILED missing academic application result"
            failed=1
        fi
        return "$failed"
    fi
    if [[ "${1:-}" == panels ]]; then
        ./script/test_sync_components.sh || { echo "FAILED sync components"; failed=1; }
        ./script/test_sync_ui.sh \
            -only-testing:ReviewPlanUITests/CloudWorkspaceTests/testDraftSurvivesReselectionRefreshBranchCheckAndReturningFromPreview \
            -only-testing:ReviewPlanUITests/CloudWorkspaceTests/testNativeFirstConnectionPauseRetryAndDisconnect \
            -only-testing:ReviewPlanUITests/CloudWorkspaceTests/testPublicContentConnectionRequiresConfirmation \
            || { echo "FAILED selection UI"; failed=1; }
        return "$failed"
    fi
    for mode in components crash events disk locations; do
        echo "Testing native sync: $mode"
        "./script/test_sync_${mode}.sh" || { echo "FAILED sync $mode"; failed=1; }
    done
    # The standard UI job already covers the two account/settings cases and
    # CloudDownloadTests. Only select the fixture-enabled, non-overlapping set.
    ./script/test_sync_ui.sh \
        -only-testing:ReviewPlanUITests/CloudWorkspaceTests \
        -skip-testing:ReviewPlanUITests/CloudWorkspaceTests/testWithoutServerAndKeyboardSettings \
        -skip-testing:ReviewPlanUITests/CloudWorkspaceTests/testAccountSettingsSceneFromApplicationMenu \
        -only-testing:ReviewPlanUITests/CloudReviewTests \
        -only-testing:ReviewPlanUITests/CloudConcurrencyTests || { echo "FAILED sync UI"; failed=1; }
    for mode in foreground rollback manual-flow beta-flow idle-flow; do
        echo "Testing isolated update: $mode"
        ./script/test_update_install.sh "$mode" || { echo "FAILED update $mode"; failed=1; }
    done
    return "$failed"
}

case "${1:-all}" in
    probes) verify_probes "${2:-}" ;;
    installer)
        [[ "$RUNNER_ENVIRONMENT" == github-hosted && "$RUNNER_OS" == macOS ]]
        result="$REVIEWPLAN_DERIVED/Installer-$(date +%s).xcresult"
        REVIEWPLAN_EXPORT_SHOTS=1
        "${build[@]}" -configuration Release -resultBundlePath "$result" -parallel-testing-enabled NO \
            -only-testing:ReviewPlanUITests/NativeReferenceTests/testInstalledRelease test
        ;;
    references)
        [[ "$RUNNER_ENVIRONMENT" == "github-hosted" && "$RUNNER_OS" == "macOS" ]]
        result="$REVIEWPLAN_DERIVED/References-$(date +%s).xcresult"
        REVIEWPLAN_EXPORT_SHOTS=1
        TEST_RUNNER_REVIEW_PLAN_OBSERVE_NATIVE=1 "${build[@]}" -configuration Testing -resultBundlePath "$result" -parallel-testing-enabled NO \
            -only-testing:ReviewPlanUITests/NativeReferenceTests/testReferenceApplications test
        ;;
    core) verify_core ;;
    ui) verify_ui all ;;
    atlas) swift test --scratch-path "$REVIEWPLAN_NO_INDEX/SwiftPM" -c release --filter StudyAtlasTests; verify_ui atlas ;;
    release) verify_release ;;
    benchmark) verify_benchmark ;;
    all) verify_core; verify_release; verify_benchmark ;;
    *) echo "usage: $0 [all|core|ui|atlas|release|installer|benchmark|probes]" >&2; exit 2 ;;
esac
