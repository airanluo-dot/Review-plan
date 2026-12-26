"""Portable packaging checks. Header fixtures are never executed or distributed."""
from pathlib import Path
from contextlib import redirect_stdout
import io
import plistlib
import struct
from tempfile import TemporaryDirectory
import unittest

from assemble_local import ROOT, assemble, build_settings, verify_icon
from inspect_release import mac_binary_sdk, main as inspect


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.scratch = TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.path = Path(self.scratch.name)

    def header(self, *, cpu=0x0100000C, platform=1, target=0x1B0000, sdk=0x1B0200,
               command=0x32, size=24):
        binary = self.path / "test-header"
        binary.write_bytes(
            struct.pack("<8I", 0xFEEDFACF, cpu, 0, 2, 1, 24, 0, 0) +
            struct.pack("<6I", command, size, platform, target, sdk, 0)
        )
        return binary

    def test_mach_header_checks_platform_arch_and_sdk(self):
        self.assertEqual(mac_binary_sdk(self.header()), "macosx27.2")
        for change in [
            {"cpu": 0x01000007}, {"platform": 2}, {"target": 0x1A0000},
            {"sdk": 0x1A0000}, {"command": 0x19}, {"size": 0xFFFFFFFF}, {"size": 0},
        ]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                mac_binary_sdk(self.header(**change))
        broken = self.header()
        broken.write_bytes(broken.read_bytes()[:22])
        with self.assertRaises(SystemExit):
            mac_binary_sdk(broken)

    def test_icon_and_settings_match_project(self):
        verify_icon()
        metadata = build_settings()
        self.assertEqual(metadata["CFBundleExecutable"], "Review plan")
        self.assertEqual(metadata["CFBundleIconName"], "ReviewPlan")
        self.assertEqual(metadata["LSMinimumSystemVersion"], "27.0")
        self.assertEqual(metadata["CFBundleIdentifier"], "io.github.airanluo-dot.ReviewPlan")
        self.assertTrue(metadata["CFBundleVersion"].isdigit())
        entitlements = plistlib.loads((ROOT / "Config/ReviewPlan.entitlements").read_bytes())
        self.assertTrue(entitlements["com.apple.security.app-sandbox"])
        self.assertNotIn("com.apple.security.get-task-allow", entitlements)

    def test_assembly_has_fixed_fixtures_and_never_replaces_an_app(self):
        output = self.path / "Review plan.app"
        input_file = self.header()
        assemble(input_file, output)
        with redirect_stdout(io.StringIO()):
            inspect(output)
        with self.assertRaises(FileExistsError):
            assemble(input_file, output)
        resources = output / "Contents/Resources"
        extras = resources / "personal.json"
        extras.write_text("fixture only")
        with self.assertRaises(SystemExit):
            inspect(output)
        extras.unlink()
        next((resources / "Starter").rglob("*.md")).write_bytes(b"edited")
        with self.assertRaises(SystemExit):
            inspect(output)


if __name__ == "__main__":
    unittest.main()
