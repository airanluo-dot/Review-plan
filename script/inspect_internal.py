#!/usr/bin/env python3
"""Reject production identifiers, URL registrations or icons in local development and UI tests."""
from pathlib import Path
import plistlib
import subprocess
import sys
from inspect_release import require, mac_binary_sdk, release_version, verify_learning_privacy


def check(app, variant):
    require(variant in {"Dev", "Tests"}, "Unknown application variant")
    name = "ReviewPlan " + variant
    identifier = "io.github.airanluo-dot.ReviewPlan." + variant
    require(app.name == name + ".app" and not app.is_symlink(), "Wrong internal product")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    verify_learning_privacy(info)
    require(info["CFBundleIdentifier"] == identifier and not info.get("CFBundleURLTypes"),
            "Internal product must not own the production ID or global login callback")
    for field in ["CFBundleName", "CFBundleExecutable", "CFBundleDisplayName"]:
        require(info[field] == name, "Wrong internal display name")
    require(info["CFBundleIconName"] == "ReviewPlan" + variant, "Wrong internal icon")
    icons = [p.name for p in (app / "Contents/Resources").glob("*.icns")]
    require(icons == ["ReviewPlan" + variant + ".icns"], "Unexpected icons")
    mac_binary_sdk(app / "Contents/MacOS" / name)
    version = release_version(info)
    helper = app / "Contents/XPCServices/UpdateInstaller.xpc"
    service = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
    require(service["CFBundleIdentifier"] == identifier + ".UpdateInstaller"
            and release_version(service) == version, "Wrong embedded XPC identity")
    for bundle in [helper, app]:
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(bundle)], check=True)
    entitlements = plistlib.loads(subprocess.check_output(
        ["/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", str(app)]))
    require(entitlements.get("com.apple.security.app-sandbox") is True, "Missing independent sandbox")
    require(entitlements.get("com.apple.security.device.audio-input") is True, "Microphone entitlement missing")
    print(f"Verified {name} · {version} · {identifier} · sandbox · nested XPC · independent icon")


if __name__ == "__main__":
    require(len(sys.argv) == 3, "usage: inspect_internal.py app Dev|Tests")
    check(Path(sys.argv[1]), sys.argv[2])
