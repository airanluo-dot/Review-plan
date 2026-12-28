#!/bin/bash
# Source from the checkout root. The manager knows only its own registered
# children; an arbitrary supplied directory is never a cleanup target.
function reviewplan_finish_build() {
    local status=$?
    trap - EXIT INT HUP TERM
    if [[ "${REVIEWPLAN_EXPORT_SHOTS:-}" == 1 ]] && declare -F export_screenshots >/dev/null; then
        export_screenshots || true
    fi
    if [[ -n "${REVIEWPLAN_BUILD_SESSION:-}" ]]; then
        python3 -B "$REVIEWPLAN_WORKSPACE_HELPER" clean "$REVIEWPLAN_BUILD_SESSION" || {
            echo "保留未能安全清理的临时工作区。" >&2
            if [[ "$status" -eq 0 ]]; then status=1; fi
        }
    fi
    exit "$status"
}

function reviewplan_begin_build() {
    umask 077
    REVIEWPLAN_WORKSPACE_HELPER="$PWD/script/build_workspace.py"
    python3 -B "$REVIEWPLAN_WORKSPACE_HELPER" sweep >&2
    REVIEWPLAN_BUILD_SESSION="$(python3 -B "$REVIEWPLAN_WORKSPACE_HELPER" create "$1")" || exit 1
    [[ -n "$REVIEWPLAN_BUILD_SESSION" && -d "$REVIEWPLAN_BUILD_SESSION" ]] || exit 1
    trap reviewplan_finish_build EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    REVIEWPLAN_DERIVED="$REVIEWPLAN_BUILD_SESSION/DerivedData"
    REVIEWPLAN_NO_INDEX="$(dirname "$REVIEWPLAN_BUILD_SESSION")"
    # Keep command-specific temporary files and local code generation under
    # the same root. A nested build owns and cleans a separate sibling.
    mkdir -p "$REVIEWPLAN_BUILD_SESSION/Temporary"
    export TMPDIR="$REVIEWPLAN_BUILD_SESSION/Temporary/"
}
