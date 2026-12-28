#!/bin/bash
# Produce a signed stable feed only after re-verifying both copies of the app.
# No API credentials, developer certificates or signing seeds are read from files.
set -euo pipefail
umask 077
[[ $# == 2 && -d "$1/Contents" && -f "$2" ]] || {
    echo 'usage: ./script/package_update.sh /path/to/ReviewPlan.app /path/to/notes.txt' >&2
    exit 2
}
app="$(cd "$1" && pwd -P)"
notes="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
[[ "$(basename "$app")" == ReviewPlan.app ]]
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
info="$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$info")"
build="$(plutil -extract CFBundleVersion raw -o - "$info")"
[[ "$version" =~ ^[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?$ ]]
[[ "$build" =~ ^[1-9][0-9]{0,8}$ && "$build" -ge 7 ]]
name="ReviewPlan-${version}-build${build}-macOS27-arm64.zip"
output="$(dirname "$app")"
feed="ReviewPlan-update.json"
for asset in "$name" "$feed"; do
    [[ ! -e "$output/$asset" && ! -L "$output/$asset" ]] || { echo "Already exists: $asset" >&2; exit 1; }
done
tmp="$(mktemp -d "$output/.release.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
python3 -B script/inspect_release.py "$app"
ditto -c -k --keepParent "$app" "$tmp/$name"
ditto -x -k "$tmp/$name" "$tmp/check"
python3 -B script/inspect_release.py "$tmp/check/ReviewPlan.app"
pin="$(python3 -B - "$app" "$tmp/check" <<'PY'
from pathlib import Path
import hashlib, re, sys
source, extracted = map(Path, sys.argv[1:])
def inventory(app):
    hashes = {}
    for file in app.rglob("*"):
        if file.is_symlink():
            raise SystemExit("No symlinks allowed in signed updates")
        if file.is_file():
            hashes[file.relative_to(app)] = hashlib.sha256(file.read_bytes()).digest()
    return hashes
if list(extracted.iterdir()) != [extracted / source.name] or inventory(source) != inventory(extracted / source.name):
    raise SystemExit("Archive does not match the inspected bundle")
trust = Path("Sources/StudyStore/SoftwareUpdate/UpdateTrust.swift").read_text()
match = re.search(r'public static let publicKey = "([A-Za-z0-9+/]{43}=)"', trust)
if not match:
    raise SystemExit("Missing pinned update key")
key = match[1]
for path in ["MacOS/ReviewPlan", "XPCServices/UpdateInstaller.xpc/Contents/MacOS/UpdateInstaller"]:
    if key.encode() not in (source / "Contents" / path).read_bytes():
        raise SystemExit("Bundle and source disagree on the release key")
print(key)
PY
)"
signer="$PWD/.build/UpdateTools/UpdateSigner"
mkdir -p "$(dirname "$signer")"
if [[ ! -x "$signer" ]]; then
    xcrun swiftc -parse-as-library script/UpdateSigner.swift -o "$signer"
fi
"$signer" --sign "$version" "$build" "$tmp/$name" "$notes" "$tmp/$feed" "$pin"
REVIEWPLAN_UPDATE_LOCAL_FIXTURE="$tmp" ./script/test_sync.sh CloudTransport --filter signedLocalArchiveAndCache
mv -n "$tmp/$name" "$output/$name"
mv -n "$tmp/$feed" "$output/$feed"
(cd "$output" && shasum -a 256 "$name" "$feed")
