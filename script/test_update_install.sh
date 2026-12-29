#!/bin/bash
# No real release key, current app instance, published version or study data.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mode="${1:-background}"
case "$mode" in
    background|foreground|rollback|manual-flow|idle-flow|beta-flow) ;;
    *) echo "usage: $0 [background|foreground|rollback|manual-flow|idle-flow|beta-flow]" >&2; exit 2 ;;
esac
source script/workspace.sh
reviewplan_begin_build installer-test
tmp="$REVIEWPLAN_BUILD_SESSION"
mkdir -p "$tmp/Icon"
xcrun actool App/ReviewPlanTests.icon --compile "$tmp/Icon" --platform macosx --minimum-deployment-target 27.0 \
    --app-icon ReviewPlanTests --output-partial-info-plist "$tmp/icon.plist" >/dev/null
cp Sources/StudyStore/SoftwareUpdate/UpdateTrust.swift "$tmp/"
sourceVersion="0.1.2"
targetVersion="0.2.0"
if [[ "$mode" == beta-flow ]]; then sourceVersion="0.1.2"; targetVersion="0.2.0-beta.10"; fi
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
    func sign(_ version: String, name: String) throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "schema": 2, "app": CommandLine.arguments[2],
            "channel": version.contains("-beta.") ? "beta" : "stable",
            "architecture": "arm64", "version": version, "minimumMacOS": 27,
            "tag": "v" + version, "asset": "ReviewPlan-\(version)-macOS27-arm64.zip",
            "length": archive.count, "changes": "Synthetic integration test",
            "sha256": SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        ] as [String: Any], options: [.sortedKeys])
        try JSONEncoder().encode(["payload":body,"signature":key.signature(for:body)])
            .write(to: folder.appendingPathComponent(name))
    }
    try sign(CommandLine.arguments[3], name:"test-feed")
    try sign(CommandLine.arguments[3].contains("-beta.") ? "0.1.2" : "0.2.0", name:"stable-feed")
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
    FixtureMode=mode,CFBundlePackageType="APPL",CFBundleDisplayName="ReviewPlan Update Test",
    CFBundleIconFile="ReviewPlanTests.icns",
    LSMinimumSystemVersion="27.0",LSUIElement=True,CFBundleInfoDictionaryVersion="6.0")
service=plistlib.loads(Path("Config/UpdateInstaller-Info.plist").read_bytes())
service.update(CFBundleIdentifier=identifier+".UpdateInstaller",CFBundleExecutable="UpdateInstaller",
    CFBundleName="UpdateInstaller",LSMinimumSystemVersion="27.0")
for name,info in [('host',app),('service',service)]:
    (base/(name+'.plist')).write_bytes(plistlib.dumps(info))
PY
flags=(-parse-as-library -target arm64-apple-macosx27.0 -swift-version 5)
xcrun swiftc "${flags[@]}" "$tmp/UpdateTrust.swift" "$tmp/Installer.swift" -o "$tmp/UpdateInstaller"
if [[ "$mode" == *-flow ]]; then
    # Compile a private copy with a synthetic network and the real updater,
    # termination delegate, sandbox, installer and signed exchange.
    src="$tmp/Flow/Sources"
    mkdir -p "$src/ReviewPlanPresentation"
    cat > "$tmp/Flow/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name:"Flow", platforms:[.macOS("27.0")], targets:[
    .target(name:"StudyCore"), .target(name:"StudyMath"),
    .target(name:"StudyAtlas",dependencies:["StudyCore"]),
    .target(name:"StudyCanvas",dependencies:["StudyMath"]),
    .target(name:"StudyStore",dependencies:["StudyCore"]),
    .executableTarget(name:"ReviewPlanPresentation",
        dependencies:["StudyCore","StudyStore","StudyMath","StudyCanvas","StudyAtlas"],
        exclude:["App/ReviewPlan.icon", "App/ReviewPlanDev.icon", "App/ReviewPlanTests.icon"],
        swiftSettings:[.define("REVIEWPLAN_SYNC_UI")])
],swiftLanguageModes:[.v5])
SWIFT
    for library in StudyCore StudyMath StudyCanvas StudyAtlas; do
        ln -s "$PWD/Sources/$library" "$src/$library"
    done
    cp -R Sources/StudyStore "$src/"
    cp "$tmp/UpdateTrust.swift" "$src/StudyStore/SoftwareUpdate/"
    channel="$src/StudyStore/SoftwareUpdate/UpdateChannel.swift"
    sed -i '' 's/UpdateChannel(wire: CloudURLSession(inspectUpdateRedirects: true))/UpdateChannel(wire: UpdateFlowWire())/' "$channel"
    grep -q 'wire: UpdateFlowWire()' "$channel"
    cp script/UpdateFlowWire.swift "$src/StudyStore/SoftwareUpdate/"
    cp -R App "$src/ReviewPlanPresentation/"
    sed -i '' '/^@main$/d' "$src/ReviewPlanPresentation/App/ReviewPlanApp.swift"
    cp script/UpdateFlowHost.swift script/UpdateFlowLibrary.swift Tests/SyncTests/CloudEngine/MemoryRemote.swift \
        "$src/ReviewPlanPresentation/"
    swift build --package-path "$tmp/Flow" --product ReviewPlanPresentation -j 6
    cp "$tmp/Flow/.build/debug/ReviewPlanPresentation" "$tmp/ReviewPlan"
else
    xcrun swiftc "${flags[@]}" "$tmp/UpdateTrust.swift" App/SoftwareUpdate/InstallerConnection.swift \
        script/UpdateFixtureHost.swift -o "$tmp/ReviewPlan"
fi
for version in "$targetVersion" "$sourceVersion"; do
    app="$tmp/$version/ReviewPlan Update Test.app"
    xpc="$app/Contents/XPCServices/UpdateInstaller.xpc"
    mkdir -p "$xpc/Contents/MacOS" "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$tmp/Icon/ReviewPlanTests.icns" "$app/Contents/Resources/"
    cp "$tmp/host.plist" "$app/Contents/Info.plist"
    cp "$tmp/service.plist" "$xpc/Contents/Info.plist"
    for bundle in "$app" "$xpc"; do
        core="${version%%-*}"
        plutil -replace CFBundleVersion -string "$core" "$bundle/Contents/Info.plist"
        plutil -replace CFBundleShortVersionString -string "$core" "$bundle/Contents/Info.plist"
        plutil -replace ReviewPlanReleaseVersion -string "$version" "$bundle/Contents/Info.plist"
    done
    cp "$tmp/UpdateInstaller" "$xpc/Contents/MacOS/"
    cp "$tmp/ReviewPlan" "$app/Contents/MacOS/"
    codesign --force --sign - --options runtime "$xpc"
    if [[ "$version" == "$sourceVersion" ]]; then
        cp "$tmp/update.zip" "$app/Contents/Resources/test-package"
        cp "$tmp/test-feed" "$tmp/stable-feed" "$app/Contents/Resources/"
    fi
    codesign --force --sign - --options runtime --entitlements Config/ReviewPlan.entitlements "$app"
    codesign --verify --deep --strict "$app"
    if [[ "$version" == "$targetVersion" ]]; then
        ditto "$app" "$tmp/archive/ReviewPlan.app"
        ditto -c -k --keepParent "$tmp/archive/ReviewPlan.app" "$tmp/update.zip"
        xcrun swift "$tmp/keys.swift" "$tmp" "$appID" "$targetVersion"
    fi
done
/usr/bin/open -W -j -g -n --stdout "$tmp/run.log" --stderr "$tmp/error.log" "$app"
cat "$tmp/run.log"
expected="$targetVersion"
if [[ "$mode" == *-flow ]]; then
    grep -q '^FLOW_READY' "$tmp/run.log"
    grep -q '^FLOW_RESTART running=true' "$tmp/run.log"
else
    grep -q '^FIXTURE_CORRUPT_REJECTED' "$tmp/run.log"
    if [[ "$mode" == rollback ]]; then
        grep -q '^FIXTURE_ROLLBACK' "$tmp/run.log"
        expected="$sourceVersion"
    else
        grep -q '^FIXTURE_SUCCESS' "$tmp/run.log"
    fi
fi
actual="$(plutil -extract ReviewPlanReleaseVersion raw -o - "$app/Contents/Info.plist")"
[[ "$actual" == "$expected" ]] || { echo "Expected $expected, found $actual" >&2; exit 1; }
[[ -z "$(find "$tmp/$sourceVersion" -name '.ReviewPlan-Update-*' -print -quit)" ]] || exit 1
codesign --verify --deep --strict "$app"
# Let the synthetic replacement finish its own shutdown before cleanup.
for _ in {1..80}; do
    if ! /bin/ps -axo comm= | /usr/bin/grep -Fx "$app/Contents/MacOS/ReviewPlan" >/dev/null; then break; fi
    sleep 0.1
done
if [[ "$mode" == *-flow ]]; then
    /usr/bin/open -W -j -g -n --stdout "$tmp/persist.log" --stderr "$tmp/persist-error.log" "$app" \
        --args --reviewplan-check-upgrade
    cat "$tmp/persist.log"
    grep -q '^FLOW_DATA externalBookmark=true identity=true preferences=true private=true baseline=true pending=1 learning=true media=true' "$tmp/persist.log"
fi
echo "Verified $mode version $actual, host identity, nested code and cleanup."
