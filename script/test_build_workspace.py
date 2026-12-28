"""Exercise the workspace CLI against disposable fake checkouts only."""
from concurrent.futures import ThreadPoolExecutor
import errno
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

if __package__:
    from . import build_workspace as tool
else:
    import build_workspace as tool


@unittest.skipUnless(sys.platform == "darwin", "macOS process identity checks")
class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="ReviewPlan workspace ")
        self.addCleanup(scratch.cleanup)
        self.top = Path(scratch.name).resolve()
        self.repo = self.top / "测试 工程"
        self.script = self.repo / "script" / "build_workspace.py"
        self.script.parent.mkdir(parents=True)
        shutil.copyfile(tool.__file__, self.script)
        self.root = self.repo / ".build" / tool.AREA
        self.command = [sys.executable, "-B", str(self.script)]
        self.env = dict(os.environ, TMPDIR=str(self.top), CLANG_MODULE_CACHE_PATH=str(self.top / "cache"))
        fake_root = patch.object(tool, "REPOSITORY", self.repo)
        fake_root.start()
        self.addCleanup(fake_root.stop)

    def cli(self, *args, success=True):
        run = subprocess.run(self.command + list(args), cwd=self.top, env=self.env,
                             text=True, capture_output=True, timeout=20)
        self.assertEqual(run.returncode == 0, success, run.stderr)
        return run

    def new(self, purpose="verify"):
        result = self.cli("create", purpose)
        self.assertEqual(result.stderr, "")
        self.assertEqual(len(result.stdout.splitlines()), 1)
        path = Path(result.stdout.strip())
        self.assertEqual(path.parent, self.root)
        self.assertRegex(path.name, r"^" + purpose + r"-[0-9a-f]{32}$")
        self.assertTrue(path.is_dir())
        return path

    def future(self):
        # Advance our test clock only. Never change a system setting, file
        # creation time or signed record to simulate the grace period.
        return patch.object(tool.time, "time_ns", return_value=time.time_ns() + 2 * tool.GRACE_NS)

    def test_create_and_clean_bundles_but_never_follow_links(self):
        path = self.new("test-UI_1")
        self.assertEqual((self.root / tool.NO_INDEX).read_bytes(), b"")
        self.assertEqual(path.stat().st_mode & 0o077, 0)
        self.assertFalse(list(path.iterdir()))
        app = path / "Build/Products/Debug/Demo.app/Contents/MacOS"
        app.mkdir(parents=True)
        (app / "demo").write_bytes(b"not running")
        outside = self.top / "untouched"
        outside.mkdir()
        original = outside / "notes"
        original.write_bytes(b"outside")
        (app.parent / "resources").symlink_to(outside, target_is_directory=True)
        (path / "alias").symlink_to(original)
        os.link(original, path / "link")
        self.cli("clean", str(path) + "/")
        self.assertFalse(path.exists())
        self.assertEqual(original.read_bytes(), b"outside")
        self.assertEqual(original.stat().st_nlink, 1)
        self.cli("clean", str(path))

    def test_exit_trap_preserves_shell_failure(self):
        command = r'''
set -eu
work="$("$1" -B "$2" create shell)"
trap '"$1" -B "$2" clean "$work"' EXIT
printf '%s\n' "$work"
mkdir -p "$work/Products/Example.app"
exit 23
'''
        run = subprocess.run(["/bin/bash", "-c", command, "example", sys.executable, self.script],
                             cwd=self.top, env=self.env, capture_output=True, text=True, timeout=20)
        self.assertEqual(run.returncode, 23, run.stderr)
        target = Path(run.stdout.strip())
        self.assertEqual(target.parent, self.root)
        self.assertFalse(target.exists())

    def test_sweep_does_not_initialize_an_unrelated_checkout(self):
        self.cli("sweep")
        self.assertFalse(self.root.parent.exists())
        for value in ["", ".hidden", "../outside", "bad/child", "two words", "a" * 49, "bad\n"]:
            with self.subTest(value=value):
                self.cli("create", value, success=False)
        self.assertFalse(self.root.parent.exists())

    def test_only_exact_absolute_children_are_eligible(self):
        path = self.new()
        for wrong in (path.name, self.top, self.root, path / "DerivedData", str(self.root) + "/./" + path.name,
                      str(self.root) + "/other/../" + path.name, str(path) + "//"):
            with self.subTest(wrong=wrong):
                self.cli("clean", wrong, success=False)
        self.assertTrue(path.exists())
        impostor = self.root / ("verify-" + "0" * 32)
        impostor.mkdir()
        (impostor / "data").write_text("not ours")
        self.cli("clean", impostor, success=False)
        with self.future(), patch.object(tool, "_start", return_value=None):
            tool.sweep()
        self.assertFalse(path.exists())
        self.assertEqual((impostor / "data").read_text(), "not ours")

    def test_no_symlink_in_either_managed_parent(self):
        outside = self.top / "other"
        outside.mkdir()
        self.root.parent.symlink_to(outside, target_is_directory=True)
        self.cli("create", "unsafe", success=False)
        self.root.parent.unlink()
        self.root.parent.mkdir()
        self.root.symlink_to(outside, target_is_directory=True)
        self.cli("create", "unsafe", success=False)
        self.assertFalse(list(outside.iterdir()))

    def test_replaced_directory_or_symlink_cannot_use_the_original_receipt(self):
        path = self.new()
        alternate = self.top / "moved"
        path.rename(alternate)
        path.symlink_to(alternate, target_is_directory=True)
        self.cli("clean", path, success=False)
        self.assertTrue(path.is_symlink())
        path.unlink()
        path.mkdir(mode=0o700)
        (path / "user-file").write_text("unrelated directory")
        self.cli("clean", path, success=False)
        with self.future(), patch.object(tool, "_start", return_value=None):
            tool.sweep()
        self.assertEqual((path / "user-file").read_text(), "unrelated directory")
        self.assertTrue(alternate.is_dir())

    def test_changed_or_linked_control_files_are_not_trusted(self):
        path = self.new()
        receipt = self.root / tool._receipt(path.name)
        for control in (receipt, self.root / tool.ISSUER, self.root / tool.NO_INDEX):
            with self.subTest(control=control.name):
                original = control.read_bytes()
                marker = self.top / "foreign"
                control.rename(marker)
                control.symlink_to(marker)
                self.cli("clean", path, success=False)
                control.unlink()
                os.link(marker, control)
                self.cli("clean", path, success=False)
                control.unlink()
                self.assertEqual(marker.read_bytes(), original)
                marker.rename(control)
        raw = receipt.read_bytes()
        receipt.write_bytes(raw[:-2] + b"0]")
        if receipt.read_bytes() == raw:
            receipt.write_bytes(b"\x00" + raw)
        self.cli("clean", path, success=False)
        with self.future(), patch.object(tool, "_start", return_value=None):
            tool.sweep()
        self.assertTrue(path.exists())

    def test_concurrent_invocations_and_repeated_cleanup(self):
        with ThreadPoolExecutor(max_workers=6) as pool:
            paths = list(pool.map(self.new, ["parallel"] * 12))
            self.assertEqual(len(set(paths)), len(paths))
            jobs = [pool.submit(self.cli, "clean", p) for p in paths + paths[:4]]
            jobs += [pool.submit(self.cli, "sweep") for _ in range(3)]
            for job in jobs:
                job.result()
        self.assertTrue(all(not p.exists() for p in paths))
        self.assertEqual(set(f.name for f in self.root.iterdir()), {tool.ISSUER, tool.NO_INDEX})

    def test_sweep_requires_elapsed_time_and_confirmed_departure(self):
        path = tool.create("owner")
        with patch.object(tool, "_start", return_value=None):
            tool.sweep()
        self.assertTrue(path.exists())
        with self.future():
            tool.sweep()
            self.assertTrue(path.exists(), "the same PID and creation time are still live")
            with patch.object(tool, "_start", side_effect=PermissionError(errno.EPERM, "unavailable")):
                tool.sweep()
            self.assertTrue(path.exists(), "unknown owner state must be retained")
            with patch.object(tool, "_start", return_value=tool._start(os.getppid()) + 1):
                tool.sweep()
        self.assertFalse(path.exists(), "a recycled PID is not the original build process")

    def test_recent_activity_protects_a_stale_workspace(self):
        with patch.object(tool.time, "time_ns", return_value=time.time_ns() - 2 * tool.GRACE_NS):
            path = tool.create("orphan")
        (path / "active-output").write_bytes(b"recent")
        with patch.object(tool, "_start", return_value=None):
            tool.sweep()
            self.assertTrue(path.exists())
            with self.future():
                tool.sweep()
        self.assertFalse(path.exists())

    def test_live_other_shell_is_protected_then_its_abandoned_work_is_reclaimed(self):
        code = """
import os, subprocess, sys
print(subprocess.check_output(sys.argv[1:], text=True).strip(), flush=True)
sys.stdin.buffer.read(1)
os._exit(42)
"""
        with subprocess.Popen([sys.executable, "-B", "-c", code] + self.command + ["create", "abandoned"],
                              cwd=self.top, env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as owner:
            try:
                self.assertTrue(select.select([owner.stdout], [], [], 10)[0])
                path = Path(os.fsdecode(owner.stdout.readline().strip()))
                self.assertEqual(path.parent, self.root)
                self.cli("clean", path)
                with self.future():
                    tool.sweep()
                self.assertTrue(path.exists())
            finally:
                owner.communicate(b"x", timeout=10)
        self.assertEqual(owner.returncode, 42)
        self.cli("sweep")
        self.assertTrue(path.exists(), "a newly abandoned workspace is still within its grace period")
        with self.future():
            tool.sweep()
        self.assertFalse(path.exists())

    def test_cleanup_interruption_leaves_verifiable_evidence_for_retry(self):
        path = tool.create("retry")
        (path / "first").write_bytes(b"one")
        (path / "second").write_bytes(b"two")

        def interrupted(fd):
            os.unlink("first", dir_fd=fd)
            raise InterruptedError("synthetic interruption")

        with patch.object(tool, "_erase", side_effect=interrupted), self.assertRaises(InterruptedError):
            tool.clean(path)
        self.assertTrue((path / "second").exists())
        with self.future(), patch.object(tool, "_start", return_value=None):
            tool.sweep()
        self.assertFalse(path.exists())

    def test_replacement_between_preflight_and_erasure_is_detected(self):
        path = tool.create("swap")
        target = self.top / "other"
        target.mkdir()
        (target / "foreign").write_bytes(b"safe")
        (path / "retained").write_bytes(b"original")

        def swap(*_):
            path.rename(self.top / "saved")
            path.symlink_to(target, target_is_directory=True)
            return False

        with patch.object(tool, "_busy", side_effect=swap), self.assertRaises(tool.UnsafeWorkspace):
            tool.clean(path)
        self.assertEqual((target / "foreign").read_bytes(), b"safe")
        self.assertEqual((self.top / "saved/retained").read_bytes(), b"original")

    def test_a_live_bundle_executable_blocks_clean_and_sweep(self):
        path = self.new("launch")
        exe = path / "Derived Data/Test App.app/Contents/MacOS/FakeProgram"
        exe.parent.mkdir(parents=True)
        # This tiny command-line fixture never opens a window, contacts Launch
        # Services or reads application data. The child blocks on our own pipe.
        source = b'#include <unistd.h>\nint main(){char c;write(1,"r",1);return !read(0,&c,1);}\n'
        subprocess.run(["/usr/bin/cc", "-x", "c", "-", "-o", exe], input=source,
                       cwd=self.top, env=self.env, check=True, timeout=30)
        (path / "untouched").write_bytes(b"other product")
        with subprocess.Popen([exe], cwd=self.top, env=self.env, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE) as child:
            try:
                self.assertTrue(select.select([child.stdout], [], [], 10)[0])
                self.assertEqual(child.stdout.read(1), b"r")
                self.cli("clean", path)
                with self.future(), patch.object(tool, "_start", return_value=None):
                    tool.sweep()
                self.assertTrue(exe.exists())
                self.assertTrue((path / "untouched").exists())
            finally:
                child.communicate(b"x", timeout=10)
        self.cli("clean", path)
        self.assertFalse(path.exists())


if __name__ == "__main__":
    unittest.main()
