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
[[ "$(basename "$app")" == ReviewPlan.app ]] || { echo "Verification failed at line $LINENO" >&2; exit 1; }
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
info="$app/Contents/Info.plist"
version="$(plutil -extract ReviewPlanReleaseVersion raw -o - "$info")"
[[ "$version" =~ ^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}(-beta\.[1-9][0-9]{0,5})?$ ]] || exit 1
name="ReviewPlan-$version-macOS27-arm64.zip"
output="$(dirname "$app")"
feed="ReviewPlan-update.json"
for asset in "$name" "$feed"; do
    [[ ! -e "$output/$asset" && ! -L "$output/$asset" ]] || { echo "Already exists: $asset" >&2; exit 1; }
done
source script/workspace.sh
reviewplan_begin_build update-package
tmp="$REVIEWPLAN_BUILD_SESSION"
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
# Reuse the owner's already trusted signing executable when its sources
# are unchanged. Only the standalone tool lives here, never an app or key.
signer="$REVIEWPLAN_NO_INDEX/UpdateTools/UpdateSignerV2"
trusted="$PWD/.build/UpdateTools/UpdateSignerV2"
if [[ -x "$trusted" && ! -L "$trusted" && ! script/UpdateSigner.swift -nt "$trusted" &&
      ! Sources/StudyStore/SoftwareUpdate/UpdateTrust.swift -nt "$trusted" ]]; then
    signer="$trusted"
fi
mkdir -p "$(dirname "$signer")"
trust=Sources/StudyStore/SoftwareUpdate/UpdateTrust.swift
if [[ ! -x "$signer" || "$trust" -nt "$signer" || script/UpdateSigner.swift -nt "$signer" ]]; then
    xcrun swiftc -parse-as-library "$trust" script/UpdateSigner.swift -o "$signer"
fi
"$signer" --sign "$version" "$tmp/$name" "$notes" "$tmp/$feed" "$pin"
REVIEWPLAN_UPDATE_LOCAL_FIXTURE="$tmp" ./script/test_sync.sh CloudTransport --filter signedLocalArchiveAndCache
mv -n "$tmp/$name" "$output/$name"
mv -n "$tmp/$feed" "$output/$feed"
(cd "$output" && shasum -a 256 "$name" "$feed")
