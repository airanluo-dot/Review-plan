"""Portable regression checks. Synthetic headers never become build products."""
from pathlib import Path
import plistlib
import struct
from tempfile import TemporaryDirectory
import unittest

from inspect_release import mac_binary_sdk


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
            {"cpu": 0x01000007}, {"platform": 2}, {"target": 0x1A0000}, {"sdk": 0x1A0000},
        ]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                mac_binary_sdk(self.header(**change))

    def test_rejects_damaged_load_commands(self):
        for change in [{"command": 0x19}, {"size": 0xFFFFFFFF}, {"size": 0}]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                mac_binary_sdk(self.header(**change))
        broken = self.header()
        broken.write_bytes(broken.read_bytes()[:22])
        with self.assertRaises(SystemExit):
            mac_binary_sdk(broken)

    def test_only_scoped_files_and_outbound_network_are_requested(self):
        config = Path(__file__).resolve().parents[1] / "Config" / "ReviewPlan.entitlements"
        entitlements = plistlib.loads(config.read_bytes())
        expected = {
            "com.apple.security.app-sandbox",
            "com.apple.security.files.user-selected.read-write",
            "com.apple.security.files.bookmarks.app-scope",
            "com.apple.security.network.client",
        }
        self.assertEqual(entitlements, {key: True for key in expected})


if __name__ == "__main__":
    unittest.main()
