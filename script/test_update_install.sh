#!/bin/bash
# No real release key, current app instance, published version or study data.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mode="${1:-background}"
case "$mode" in
    background|foreground|rollback) ;;
    *) echo "usage: $0 [background|foreground|rollback]" >&2; exit 2 ;;
esac
mkdir -p .build
tmp="$(mktemp -d "$PWD/.build/update-integration.XXXXXXXX")"
trap 'if [[ "$tmp" == "$PWD"/.build/update-integration.* ]]; then rm -rf -- "$tmp"; fi' EXIT
cp Sources/StudyStore/SoftwareUpdate/UpdateTrust.swift "$tmp/"
appID="io.github.airanluo-dot.ReviewPlan.UpdateProbe$(uuidgen | tr -d -)"
cat > "$tmp/keys.swift" <<'SWIFT'
import Foundation
import CryptoKit
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let path = folder.appendingPathComponent("ephemeral")
if CommandLine.arguments.count == 2 {
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to: path, options: .withoutOverwriting)
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: path))
    let archive = try Data(contentsOf: folder.appendingPathComponent("update.zip"))
    let body = try JSONSerialization.data(withJSONObject: [
        "schema": 1, "app": CommandLine.arguments[2], "channel": "stable",
        "architecture": "arm64", "version": "1.0", "build": 8, "minimumMacOS": 27,
        "tag": "v1.0-build8", "asset": "ReviewPlan-1.0-build8-macOS27-arm64.zip",
        "length": archive.count, "changes": "Synthetic integration test",
        "sha256": SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
    ] as [String: Any], options: [.sortedKeys])
    try JSONEncoder().encode(["payload":body,"signature":key.signature(for:body)])
        .write(to: folder.appendingPathComponent("test-feed"))
}
SWIFT
key="$(xcrun swift "$tmp/keys.swift" "$tmp")"
python3 - "$tmp" "$key" "$appID" "$mode" <<'PY'
from pathlib import Path
import re,sys,plistlib
base,key,identifier=Path(sys.argv[1]),sys.argv[2],sys.argv[3]
# Simulate a refused launch only in the temporary service. This exercises
# the real swap, catch, second swap and cleanup without a production flag.
mode=sys.argv[4]
installer=Path("UpdateInstaller/Installer.swift").read_text()
if mode=="rollback":
    token="try relaunch(location: root, background: background)"
    assert installer.count(token)==1
    installer=installer.replace(token,"try refuseLaunch()")
    installer+="\nprivate func refuseLaunch() throws { throw SoftwareUpdateFailure.launch }\n"
(base/"Installer.swift").write_text(installer)
src=base/"UpdateTrust.swift"
info=src.read_text()
info,n=re.subn(r'public static let publicKey = "[^"]+"',f'public static let publicKey = "{key}"',info)
assert n==1
src.write_text(info.replace('"io.github.airanluo-dot.ReviewPlan"',f'"{identifier}"'))
app=dict(CFBundleIdentifier=identifier,CFBundleExecutable="ReviewPlan",CFBundleName="ReviewPlan Update Test",
    FixtureMode=mode,CFBundlePackageType="APPL",CFBundleVersion="7",CFBundleShortVersionString="1.0",
    LSMinimumSystemVersion="27.0",LSUIElement=True,CFBundleInfoDictionaryVersion="6.0")
service=plistlib.loads(Path("Config/UpdateInstaller-Info.plist").read_bytes())
service.update(CFBundleIdentifier=identifier+".UpdateInstaller",CFBundleExecutable="UpdateInstaller",
    CFBundleVersion="7",CFBundleShortVersionString="1.0",CFBundleName="UpdateInstaller",LSMinimumSystemVersion="27.0")
for name,info in [('host',app),('service',service)]:
    (base/(name+'.plist')).write_bytes(plistlib.dumps(info))
PY
flags=(-parse-as-library -target arm64-apple-macosx27.0 -swift-version 5)
xcrun swiftc "${flags[@]}" "$tmp/UpdateTrust.swift" "$tmp/Installer.swift" -o "$tmp/UpdateInstaller"
xcrun swiftc "${flags[@]}" "$tmp/UpdateTrust.swift" App/SoftwareUpdate/InstallerConnection.swift \
    script/UpdateFixtureHost.swift -o "$tmp/ReviewPlan"
for build in 8 7; do
    app="$tmp/$build/ReviewPlan.app"
    xpc="$app/Contents/XPCServices/UpdateInstaller.xpc"
    mkdir -p "$xpc/Contents/MacOS" "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$tmp/host.plist" "$app/Contents/Info.plist"
    cp "$tmp/service.plist" "$xpc/Contents/Info.plist"
    for bundle in "$app" "$xpc"; do
        plutil -replace CFBundleVersion -string "$build" "$bundle/Contents/Info.plist"
    done
    cp "$tmp/UpdateInstaller" "$xpc/Contents/MacOS/"
    cp "$tmp/ReviewPlan" "$app/Contents/MacOS/"
    codesign --force --sign - --options runtime "$xpc"
    if [[ "$build" == 7 ]]; then
        cp "$tmp/update.zip" "$app/Contents/Resources/test-package"
        cp "$tmp/test-feed" "$app/Contents/Resources/"
    fi
    codesign --force --sign - --options runtime --entitlements Config/ReviewPlan.entitlements "$app"
    codesign --verify --deep --strict "$app"
    if [[ "$build" == 8 ]]; then
        ditto -c -k --keepParent "$app" "$tmp/update.zip"
        xcrun swift "$tmp/keys.swift" "$tmp" "$appID"
    fi
done
/usr/bin/open -W -j -g -n --stdout "$tmp/run.log" --stderr "$tmp/error.log" "$app"
cat "$tmp/run.log"
grep -q '^FIXTURE_CORRUPT_REJECTED' "$tmp/run.log"
if [[ "$mode" == rollback ]]; then
    grep -q '^FIXTURE_ROLLBACK' "$tmp/run.log"
    expected=7
else
    grep -q '^FIXTURE_SUCCESS' "$tmp/run.log"
    expected=8
fi
[[ "$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")" == "$expected" ]]
[[ -z "$(find "$tmp/7" -name '.ReviewPlan-Update-*' -print -quit)" ]]
codesign --verify --deep --strict "$app"
echo "Verified $mode build $expected, host identity, nested code and cleanup."
