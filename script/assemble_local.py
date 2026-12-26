#!/usr/bin/env python3
"""Assemble a local SwiftPM build before ad hoc signing on the user's Mac."""
from pathlib import Path
import hashlib
import plistlib
import re
import shutil
import sys

from inspect_release import mac_binary_sdk, require

ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / "Design" / "LocalIcon"


def build_settings():
    project = (ROOT / "ReviewPlan.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")

    def value(key):
        parts = set(re.findall(r"^\s*" + re.escape(key) + r'\s*=\s*"?([^";]+)"?;', project, re.MULTILINE))
        require(len(parts) == 1, f"Xcode settings are ambiguous for {key}")
        return parts.pop()

    require(value("PRODUCT_NAME") == "Review plan", "Application identity changed")
    require(value("MACOSX_DEPLOYMENT_TARGET") == "27.0", "Unexpected deployment target")
    require(value("PRODUCT_BUNDLE_IDENTIFIER") == "io.github.airanluo-dot.ReviewPlan", "Shared library identity changed")
    return {
        "CFBundleDevelopmentRegion": "zh-Hans",
        "CFBundleDisplayName": value("PRODUCT_NAME"),
        "CFBundleExecutable": value("PRODUCT_NAME"),
        "CFBundleIconFile": value("ASSETCATALOG_COMPILER_APPICON_NAME"),
        "CFBundleIconName": value("ASSETCATALOG_COMPILER_APPICON_NAME"),
        "CFBundleIdentifier": value("PRODUCT_BUNDLE_IDENTIFIER"),
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": value("PRODUCT_NAME"),
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": value("MARKETING_VERSION"),
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "CFBundleVersion": value("CURRENT_PROJECT_VERSION"),
        "DTPlatformName": "macosx",
        "LSApplicationCategoryType": value("INFOPLIST_KEY_LSApplicationCategoryType"),
        "LSMinimumSystemVersion": value("MACOSX_DEPLOYMENT_TARGET"),
    }


def verify_icon():
    # The Command Line Tools do not include actool. These two resources
    # come from the same project's unchanged layered Icon Composer source.
    expected = {}
    for line in (ICON / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        digest, name = line.split("  ", 1)
        expected[name] = digest
    source = ROOT / "App" / "ReviewPlan.icon"
    files = [p for p in source.rglob("*") if p.is_file() and not p.name.startswith(".")]
    files.extend([ICON / "Assets.car", ICON / "ReviewPlan.icns"])
    current = {p.relative_to(ROOT).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest() for p in files}
    require(current == expected, "图标资源已变更。请使用 Xcode 从项目图标源重新构建。")


def assemble(binary, app):
    sdk = mac_binary_sdk(binary)
    metadata = build_settings()
    metadata["DTSDKName"] = sdk
    verify_icon()
    require(app.name == "Review plan.app", "Invalid output bundle name")
    app.mkdir(exist_ok=False)
    contents = app / "Contents"
    resources = contents / "Resources"
    resources.mkdir(parents=True)
    executable = contents / "MacOS" / metadata["CFBundleExecutable"]
    executable.parent.mkdir()
    shutil.copyfile(binary, executable)
    executable.chmod(0o755)
    with (contents / "Info.plist").open("xb") as manifest:
        plistlib.dump(metadata, manifest, fmt=plistlib.FMT_BINARY)
    for name in ["ReviewPlan.icns", "Assets.car"]:
        shutil.copyfile(ICON / name, resources / name)
    starter = ROOT / "Examples" / "Starter"
    for path in starter.rglob("*"):
        require(not path.is_symlink(), "Unexpected link in Starter")
        relative = path.relative_to(starter)
        if path.is_file() and not any(part.startswith(".") for part in relative.parts):
            target = resources / "Starter" / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)


if __name__ == "__main__":
    require(len(sys.argv) == 3, "usage: assemble_local.py EXECUTABLE APP")
    assemble(Path(sys.argv[1]), Path(sys.argv[2]))
