#!/usr/bin/env python3
"""Check the *built* macOS bundle without starting it. No study material is logged."""
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def verify_release_paths(path):
    # OSO entries can retain the developer's path after code signing.
    require(b"/Users/" not in path.read_bytes(), "Embedded user path in Release binary")


def mac_binary_sdk(path):
    """Read the thin 64-bit Mach-O header and LC_BUILD_VERSION from the linked executable."""
    with path.open("rb") as binary:
        header = binary.read(32)
        require(len(header) == 32, "Incomplete Mach-O")
        magic, cpu, _, filetype, count, size, _, _ = struct.unpack("<8I", header)
        require((magic, cpu, filetype) == (0xFEEDFACF, 0x0100000C, 2), "Expected a thin Apple Silicon executable")
        require(count <= 65536 and size <= 16 * 1024 * 1024, "Invalid Mach-O header")
        commands = binary.read(size)
        require(len(commands) == size, "Truncated Mach-O load commands")
    offset = 0
    version = None
    for _ in range(count):
        require(offset + 8 <= size, "Invalid Mach-O load command")
        command, length = struct.unpack_from("<II", commands, offset)
        require(length >= 8 and length % 8 == 0 and offset + length <= size, "Invalid Mach-O length")
        if command == 0x32:
            require(length >= 24 and version is None, "Invalid build version")
            platform, minimum, sdk = struct.unpack_from("<III", commands, offset + 8)
            require(platform == 1 and minimum == 27 << 16, "Expected a macOS 27.0 deployment target")
            require(sdk >> 16 == 27, "Expected a macOS 27 SDK")
            version = f"macosx{sdk >> 16}.{(sdk >> 8) & 255}"
        offset += length
    require(offset == size and version is not None, "Missing or inconsistent Mach-O load commands")
    return version


def verify_entitlements(embedded):
    # Check the signed result. Xcode can add capabilities that aren't present in
    # the input plist, especially when signing a local Release build ad hoc.
    source = Path(__file__).resolve().parents[1] / "Config" / "ReviewPlan.entitlements"
    declared = plistlib.loads(source.read_bytes())
    require(isinstance(embedded, dict), "Missing signed entitlements")
    require("com.apple.security.get-task-allow" not in embedded, "Release must not permit debugger attachment")
    require(embedded.keys() == declared.keys() and all(embedded[key] is True for key in declared),
            "The release capabilities differ from Config/ReviewPlan.entitlements")


def verify_learning_privacy(info):
    reason = info.get("NSMicrophoneUsageDescription")
    require(isinstance(reason, str) and reason.strip(), "Missing microphone usage explanation")
    require(info.get("NSAppTransportSecurity") == {"NSAllowsLocalNetworking": True},
            "Only local networking may be exempted from the system HTTPS policy")
    forbidden = {"OPENAI_API_KEY", "REVIEWPLAN_MODEL_KEY", "REVIEWPLAN_MODEL_URL", "LM_STUDIO_API_KEY"}
    require(not forbidden.intersection(info), "Model settings must not be embedded in the application")


def verify_apple_signature(app):
    # macOS performs signature verification; portable checks are supplementary.
    tool = "/usr/bin/codesign"
    subprocess.run([tool, "--verify", "--strict", "--deep", str(app)], check=True)
    rights = subprocess.check_output([tool, "--display", "--entitlements", "-", "--xml", str(app)])
    verify_entitlements(plistlib.loads(rights))
    summary = subprocess.run([tool, "--display", "--verbose=4", str(app)],
                             check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
    require(any(b"flags=" in line and b"runtime" in line for line in summary.splitlines()),
            "Hardened Runtime is missing")
    print("Signed permissions verified · sandbox, user-selected files, bookmarks, network client, microphone · hardened runtime")


def release_version(info):
    version = info.get("ReviewPlanReleaseVersion", "")
    number = r"(?:0|[1-9][0-9]{0,3})"
    require(isinstance(version, str) and re.fullmatch(
        rf"{number}\.{number}\.{number}(?:-beta\.[1-9][0-9]{{0,5}})?", version),
        "Expected a canonical release or beta version")
    core = version.split("-")[0]
    require(info["CFBundleShortVersionString"] == info["CFBundleVersion"] == core,
            "Bundle versions must mirror the release version")
    return version


def verify_installer(contents, host, sdk):
    services = contents / "XPCServices"
    helper = services / "UpdateInstaller.xpc"
    require(services.is_dir() and not services.is_symlink()
            and list(services.iterdir()) == [helper], "Expected exactly one embedded update service")
    require(helper.is_dir() and not helper.is_symlink()
            and not any(p.is_symlink() for p in helper.rglob("*")), "Unexpected update service path")
    info = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == host["CFBundleIdentifier"] + ".UpdateInstaller"
            and info.get("CFBundlePackageType") == "XPC!"
            and info.get("CFBundleExecutable") == "UpdateInstaller"
            and info.get("XPCService") == {"ServiceType": "Application", "RunLoopType": "NSRunLoop"},
            "Unexpected installer identity or service type")
    for key in ("ReviewPlanReleaseVersion", "CFBundleVersion", "CFBundleShortVersionString", "LSMinimumSystemVersion", "DTSDKName"):
        require(info[key] == host[key], f"Installer and host disagree on {key}")
    executable = helper / "Contents/MacOS/UpdateInstaller"
    require(mac_binary_sdk(executable) == sdk, "Installer architecture or SDK mismatch")
    verify_release_paths(executable)
    if sys.platform == "darwin":
        tool = "/usr/bin/codesign"
        subprocess.run([tool, "--verify", "--strict", "--deep", str(helper)], check=True)
        rights = subprocess.check_output([tool, "--display", "--entitlements", "-", "--xml", str(helper)])
        require(not rights or plistlib.loads(rights) == {}, "Unexpected installer entitlements")
        summary = subprocess.run([tool, "--display", "--verbose=4", str(helper)],
                                 check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT).stdout
        require(any(b"flags=" in line and b"runtime" in line for line in summary.splitlines()),
                "Missing installer Hardened Runtime")
    print("Verified UpdateInstaller · application XPC · arm64 · " + release_version(info))


def validate_notices(resources, expected):
    names = {"DropSpace-LICENSE.txt", "DropSpace-NOTICE.txt", "NovaClip-LICENSE.txt"}
    folder = resources / "ThirdParty"
    require(folder.is_dir() and not folder.is_symlink(), "Missing download engine notices")
    require({p.name for p in folder.iterdir()} == names, "Unexpected download engine resources")
    approved = set()
    for name in names:
        file = folder / name
        require(file.is_file() and not file.is_symlink(), "Download notice must be a regular file")
        require(file.read_bytes() == (expected / name).read_bytes(), "Download notice does not match reviewed source")
        approved.add(file)
    return approved


def main(app):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"]:
        require(info.get(key) == "ReviewPlan", f"Unexpected {key}")
    require(info["CFBundlePackageType"] == "APPL", "Not a Mac app")
    verify_learning_privacy(info)
    require([value.get("CFBundleURLSchemes", []) for value in info.get("CFBundleURLTypes", [])] == [["reviewplan-auth"]],
            "Unexpected or missing broker callback scheme")
    require(all(k not in info for k in ("GITHUB_CLIENT_SECRET", "GITHUB_WEBHOOK_SECRET", "REVIEWPLAN_SESSION_KEY")),
            "Server-only value in Mac configuration")
    require(info["LSMinimumSystemVersion"] == "27.0", "Unexpected deployment target")
    require(info["DTSDKName"].startswith("macosx27."), "Expected macOS 27 SDK")
    require(info.get("CFBundleIdentifier") == "io.github.airanluo-dot.ReviewPlan", "Unexpected library identity")
    executable = contents / "MacOS" / info["CFBundleExecutable"]
    sdk = mac_binary_sdk(executable)
    verify_release_paths(executable)
    verify_installer(contents, info, sdk)
    if sys.platform == "darwin":
        verify_apple_signature(app)
    require(info["DTSDKName"] == sdk or info["DTSDKName"].startswith(sdk + "."), "Mismatched SDK metadata")
    require(info.get("CFBundleIconName") == "ReviewPlan", "Icon Composer asset missing")
    resources = contents / "Resources"
    require((resources / "ReviewPlan.icns").is_file(), "Missing Finder icon")

    starter = Path(__file__).resolve().parents[1] / "Examples" / "Starter"
    expected = {p.relative_to(starter) for p in starter.rglob("*") if p.is_file() and not p.name.startswith(".")}
    bundled = resources / "Starter"
    actual = {p.relative_to(bundled) for p in bundled.rglob("*") if p.is_file()}
    require(actual == expected and len(actual) > 0, "Bundled fixture list differs from Examples/Starter")
    for relative in expected:
        require((bundled / relative).read_bytes() == (starter / relative).read_bytes(), "Fixture bytes differ")
    notices = validate_notices(resources, Path(__file__).resolve().parents[1] / "Docs" / "Sync" / "ThirdParty")
    for path in resources.rglob("*"):
        require(not path.is_symlink(), "Unexpected symlink in app resources")
        if not path.is_file() or bundled in path.parents or path in notices:
            continue
        require(path.suffix.lower() not in {".json", ".md", ".txt", ".pdf", ".sqlite", ".sqlite3", ".db", ".zip",
                                              ".wav", ".aac", ".caf", ".m4a", ".mp3", ".srt", ".vtt", ".docx",
                                              ".flac", ".aiff", ".mp4", ".csv", ".tsv", ".reviewbackup"},
                "Unexpected study or private data in app resources")
    print(f"Bundle verified · ReviewPlan · arm64 · {info['DTSDKName']} · {len(actual)} fictional files")


if __name__ == "__main__":
    require(len(sys.argv) == 2, "usage: python3 script/inspect_release.py 'ReviewPlan.app'")
    main(Path(sys.argv[1]))
