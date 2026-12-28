#!/bin/bash
# Synthetic local Git object graph. The HTTP/LFS timing suite is separate.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .evidence/Sync
{
    date -u
    sw_vers
    sysctl -n machdep.cpu.brand_string hw.memsize
    xcodebuild -version
    swift --version
} >.evidence/Sync/scale-machine.log
REVIEWPLAN_CHECK_LATENCY=1 ./script/test_sync.sh CloudEngine -c release --filter saveWhileNetworkIsWaiting \
    > .evidence/Sync/scale-save.log 2>&1
grep 'SAVE_100KB' .evidence/Sync/scale-save.log
for size in "100 1000000" "1000 10000000" "4000 40000000" "15004 1073741824"; do
    read -r files bytes <<<"$size"
    echo "Measuring $files files and $bytes bytes"
    REVIEWPLAN_ENGINE_FILES="$files" REVIEWPLAN_ENGINE_BYTES="$bytes" ./script/test_sync.sh CloudEngine \
        -c release --skip-build --filter actualAppPullSingleEditAndReopen > ".evidence/Sync/scale-full-$files.log" 2>&1
    grep APP_PULL ".evidence/Sync/scale-full-$files.log"
done
# Measure a second case inside a large live library. This includes the
# outstanding upload, subsequent edits, force rescan and final convergence.
REVIEWPLAN_EDIT_GIB=1 ./script/test_sync.sh CloudEngine -c release --skip-build \
    --filter largeCatalogEditorVersionsSurviveFullRescan >.evidence/Sync/large-save.log 2>&1
grep LARGE_EDIT .evidence/Sync/large-save.log
