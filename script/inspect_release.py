#!/usr/bin/env python3
"""Check the *built* macOS bundle without starting it. No study material is logged."""
from pathlib import Path
import plistlib
import struct
import sys


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def main(app):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"]:
        require(info.get(key) == "Review plan", f"Unexpected {key}")
    require(info["CFBundlePackageType"] == "APPL", "Not a Mac app")
    require(info["LSMinimumSystemVersion"] == "27.0", "Unexpected deployment target")
    require(info["DTSDKName"].startswith("macosx27."), "Expected macOS 27 SDK")
    with (contents / "MacOS" / info["CFBundleExecutable"]).open("rb") as binary:
        header = binary.read(16)
    magic, cpu, _, filetype = struct.unpack("<IIII", header)
    require((magic, cpu, filetype) == (0xFEEDFACF, 0x0100000C, 2), "Expected a thin Apple Silicon executable")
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
    for path in resources.rglob("*"):
        if not path.is_file() or bundled in path.parents:
            continue
        require(path.suffix.lower() not in {".json", ".md", ".txt", ".pdf", ".sqlite", ".sqlite3", ".db", ".zip"},
                "Unexpected study or private data in app resources")
    print(f"Bundle verified · Review plan · arm64 · {info['DTSDKName']} · {len(actual)} fictional files")


if __name__ == "__main__":
    require(len(sys.argv) == 2, "usage: python3 script/inspect_release.py 'Review plan.app'")
    main(Path(sys.argv[1]))
