#!/bin/bash
# Offline. Exercise the two real Swift library instances before checking wire
# compatibility with independently implemented Python validators.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
python="${REVIEWPLAN_CONTRACT_PYTHON:-$PWD/.build/BrokerOpenAPICheck/bin/python3}"
if [[ ! -x "$python" ]]; then python="$(command -v python3)"; fi
"$python" -I -B -c 'import jsonschema, openapi_spec_validator' || {
    echo '请按 Docs/Sync/Verification.md 安装格式验证依赖到独立环境。' >&2
    exit 2
}
dir="$PWD/.build/WireContracts/$(uuidgen)"
mkdir -p "$dir"
trap 'rm -f "$dir/records.json"; rmdir "$dir"' EXIT
export REVIEWPLAN_WIRE_EVIDENCE="$dir"
./script/test_sync.sh CloudEngine --filter generatedWireExampleRoundTripsAllEnabledCategories
"$python" -I -B script/test_sync_contracts.py "$dir/records.json"
