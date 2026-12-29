"""Optional release-stage signing. Only invoked for an explicit Developer ID build."""
import argparse
import json
import plistlib
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

from inspect_release import main as inspect_app, require


def identity_team(identity):
    match = re.fullmatch(r"Developer ID Application: [^\r\n]+ \(([A-Z0-9]{10})\)", identity)
    require(match, "Use the complete Developer ID Application identity including its team ID")
    return match.group(1)


def verify_identity(target, identity):
    team = identity_team(identity)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", target], check=True)
    description = subprocess.run(["/usr/bin/codesign", "--display", "--verbose=4", target],
                                 check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 text=True).stdout.splitlines()
    require("Authority=" + identity in description and "TeamIdentifier=" + team in description,
            "Unexpected Developer ID signing identity")
    require(any(line.startswith("Timestamp=") for line in description), "Missing secure timestamp")


def notarize(archive, target, profile):
    result = subprocess.check_output(["/usr/bin/xcrun", "notarytool", "submit", archive,
                                      "--keychain-profile", profile, "--wait", "--output-format", "json"])
    require(json.loads(result).get("status") == "Accepted", "Notarization not accepted")
    for command in ["staple", "validate"]:
        subprocess.run(["/usr/bin/xcrun", "stapler", command, target], check=True)


def sign(target, identity, *options):
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--timestamp",
                    *options, target], check=True)
    verify_identity(target, identity)


def verify_signed_image(image, identity, stapled):
    # Use the same macOS 27 image tool as the installer builder. Recheck the
    # embedded application after the outer signature and ticket were added.
    tool = "/usr/sbin/diskutil"
    raw = subprocess.check_output([tool, "image", "attach", "--plist", "--nobrowse", image])
    entries = plistlib.loads(raw)["system-entities"]
    device = entries[0]["dev-entry"]
    try:
        mounts = [Path(entry["mount-point"]) for entry in entries if entry.get("mount-point")]
        require(len(mounts) == 1, "Expected one signed installer volume")
        app = mounts[0] / "ReviewPlan.app"
        inspect_app(app)
        verify_identity(app, identity)
        verify_identity(app / "Contents/XPCServices/UpdateInstaller.xpc", identity)
        if stapled:
            subprocess.run(["/usr/bin/xcrun", "stapler", "validate", app], check=True)
    finally:
        subprocess.run([tool, "eject", device], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=["app", "dmg"])
    parser.add_argument("target", type=Path)
    parser.add_argument("--developer-id", required=True)
    parser.add_argument("--notary-profile")
    args = parser.parse_args()
    identity_team(args.developer_id)
    require(sys.platform == "darwin", "Requires macOS")
    target = args.target
    require(not target.is_symlink(), "Refusing linked signing target")
    if args.kind == "app":
        require(target.name == "ReviewPlan.app" and target.is_dir(), "Expected a staged ReviewPlan bundle")
        inspect_app(target)
        helper = target / "Contents/XPCServices/UpdateInstaller.xpc"
        sign(helper, args.developer_id, "--options", "runtime")
        sign(target, args.developer_id, "--options", "runtime", "--entitlements",
             Path(__file__).resolve().parents[1] / "Config/ReviewPlan.entitlements")
        inspect_app(target)
        if args.notary_profile:
            with TemporaryDirectory(dir=target.parent) as folder:
                submission = Path(folder) / "ReviewPlan.zip"
                subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", target, submission], check=True)
                notarize(submission, target, args.notary_profile)
            subprocess.run(["/usr/sbin/spctl", "--assess", "--type", "execute", target], check=True)
        verify_identity(helper, args.developer_id)
        inspect_app(target)
    else:
        require(target.is_file() and target.suffix == ".dmg", "Expected the staged disk image")
        sign(target, args.developer_id)
        if args.notary_profile:
            notarize(target, target, args.notary_profile)
            subprocess.run(["/usr/sbin/spctl", "--assess", "--type", "open", "--context",
                            "context:primary-signature", target], check=True)
        verify_signed_image(target, args.developer_id, bool(args.notary_profile))
    verify_identity(target, args.developer_id)
    print("Verified Developer ID", args.kind, "· notarized and stapled" if args.notary_profile
          else "· notarization not requested")


if __name__ == "__main__":
    main()
