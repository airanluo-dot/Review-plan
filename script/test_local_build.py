"""Portable regression checks. Synthetic headers never become build products."""
from pathlib import Path
import plistlib
import re
import struct
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from developer_id import identity_team, notarize, verify_signed_image

from inspect_release import release_version, mac_binary_sdk, verify_entitlements, validate_notices, verify_release_paths, verify_learning_privacy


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

    def test_developer_signing_is_explicit_and_rejection_never_staples(self):
        self.assertEqual(identity_team("Developer ID Application: Synthetic (TEST123456)"), "TEST123456")
        for identity in ["-", "Apple Development: Test (TEST123456)", "Developer ID Application: Test"]:
            with self.assertRaises(SystemExit):
                identity_team(identity)
        with patch("developer_id.subprocess.check_output", return_value=b'{"status":"Invalid"}'), \
                patch("developer_id.subprocess.run") as run:
            with self.assertRaises(SystemExit):
                notarize("synthetic.zip", "synthetic.app", "test")
            run.assert_not_called()

    def test_app_installer_and_package_share_the_release_version(self):
        root = Path(__file__).resolve().parents[1]
        project = (root / "ReviewPlan.xcodeproj/project.pbxproj").read_text()
        source = (root / "Sources/StudyStore/ReviewPlanVersion.swift").read_text()
        fallback = re.search(r'packageVersion = "([^"]+)"', source).group(1)
        versions = re.findall(r'MARKETING_VERSION = ([^;]+);', project)
        self.assertEqual(versions, [fallback] * 3)
        self.assertEqual(project.count('CURRENT_PROJECT_VERSION = "$(MARKETING_VERSION)";'), 3)
        suffixes = re.findall(r'REVIEWPLAN_VERSION_SUFFIX = "([^"]*)";', project)
        self.assertEqual(len(suffixes), 3)
        self.assertEqual(len(set(suffixes)), 1)
        for name in ["ReviewPlan", "ReviewPlan-Internal", "UpdateInstaller"]:
            plist = plistlib.loads((root / "Config" / (name + "-Info.plist")).read_bytes())
            self.assertEqual(plist["ReviewPlanReleaseVersion"],
                             "$(MARKETING_VERSION)$(REVIEWPLAN_VERSION_SUFFIX)")
        self.assertTrue((root / "Docs" / ("ReleaseNotes-" + fallback + suffixes[0] + ".txt")).is_file())

    def test_failed_signed_image_inspection_ejects_only_its_own_mount(self):
        device = "/dev/synthetic"
        receipt = plistlib.dumps({"system-entities": [
            {"dev-entry": device}, {"mount-point": str(self.path)}]})
        with patch("developer_id.subprocess.check_output", return_value=receipt), \
                patch("developer_id.inspect_app", side_effect=SystemExit("damaged")), \
                patch("developer_id.subprocess.run") as run:
            with self.assertRaises(SystemExit):
                verify_signed_image(self.path / "test.dmg", "Synthetic", False)
            run.assert_called_once_with(["/usr/sbin/diskutil", "eject", device], check=True)

    def test_package_names_use_only_semantic_versions_and_numeric_betas(self):
        info = dict(CFBundleVersion="0.1.0", CFBundleShortVersionString="0.1.0")
        for version in ["0.1.0", "0.1.0-beta.1", "0.1.0-beta.10"]:
            self.assertEqual(release_version(dict(info, ReviewPlanReleaseVersion=version)), version)
        for bad in ["1.0-build7", "0.1", "0.1.1", "0.1.0-beta", "0.1.0-beta.0", "0.1.0-beta.02", "0.01.0"]:
            with self.assertRaises(SystemExit):
                release_version(dict(info, ReviewPlanReleaseVersion=bad))

    def test_release_rejects_user_paths_in_debug_symbols(self):
        binary = self.header()
        verify_release_paths(binary)
        with binary.open("ab") as target:
            target.write(b"/Users/build-machine/work/Debug/module.o")
        with self.assertRaises(SystemExit):
            verify_release_paths(binary)

    def test_mach_header_checks_platform_arch_and_sdk(self):
        self.assertEqual(mac_binary_sdk(self.header()), "macosx27.2")
        for change in [
            {"cpu": 0x01000007}, {"platform": 2}, {"target": 0x1A0000}, {"sdk": 0x1A0000},
        ]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                mac_binary_sdk(self.header(**change))

    def test_bundled_notices_are_exact_and_cannot_hide_an_extra_file(self):
        expected = Path(__file__).resolve().parents[1] / "Docs" / "Sync" / "ThirdParty"
        target = self.path / "ThirdParty"
        target.mkdir()
        for name in ["DropSpace-LICENSE.txt", "DropSpace-NOTICE.txt", "NovaClip-LICENSE.txt"]:
            (target / name).write_bytes((expected / name).read_bytes())
        self.assertEqual(len(validate_notices(self.path, expected)), 3)
        extra = target / "personal.json"
        extra.write_text("not a notice")
        with self.assertRaises(SystemExit):
            validate_notices(self.path, expected)
        extra.unlink()
        notice = target / "NovaClip-LICENSE.txt"
        notice.write_text("tampered")
        with self.assertRaises(SystemExit):
            validate_notices(self.path, expected)
        notice.unlink()
        notice.symlink_to(expected / notice.name)
        with self.assertRaises(SystemExit):
            validate_notices(self.path, expected)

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
            "com.apple.security.device.audio-input",
        }
        self.assertEqual(entitlements, {key: True for key in expected})
        installer = (config.parents[1] / "UpdateInstaller/Installer.swift").read_text()
        for key in expected:
            self.assertIn('"' + key + '"', installer)
        for name in ["ReviewPlan", "ReviewPlan-Internal"]:
            host = plistlib.loads((config.parent / (name + "-Info.plist")).read_bytes())
            self.assertTrue(host["NSMicrophoneUsageDescription"].strip())
            self.assertEqual(host["NSAppTransportSecurity"], {"NSAllowsLocalNetworking": True})

    def test_model_and_microphone_privacy_after_bundle_assembly(self):
        valid = dict(NSMicrophoneUsageDescription="Practice", NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
        verify_learning_privacy(valid)
        for change in [
            dict(NSMicrophoneUsageDescription=" "), dict(OPENAI_API_KEY="synthetic"),
            dict(NSAppTransportSecurity={"NSAllowsArbitraryLoads": True}),
            dict(NSAppTransportSecurity={"NSAllowsLocalNetworking": True, "NSAllowsArbitraryLoads": True}),
        ]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                verify_learning_privacy({**valid, **change})

    def test_signed_permissions_must_match_the_allowlist_exactly(self):
        config = Path(__file__).resolve().parents[1] / "Config/ReviewPlan.entitlements"
        expected = plistlib.loads(config.read_bytes())
        verify_entitlements(expected)
        for extra in ["com.apple.security.get-task-allow", "com.apple.security.network.server",
                      "com.apple.security.cs.disable-library-validation"]:
            with self.subTest(extra=extra), self.assertRaises(SystemExit):
                verify_entitlements({**expected, extra: True})
        with self.assertRaises(SystemExit):
            verify_entitlements({**expected, "com.apple.security.app-sandbox": False})
        with self.assertRaises(SystemExit):
            verify_entitlements({})


if __name__ == "__main__":
    unittest.main()
