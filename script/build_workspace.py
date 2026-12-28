#!/usr/bin/env python3
"""Private, disposable macOS build directories for ReviewPlan.

Use create from a shell command substitution and clean from that shell's EXIT
trap. sweep is for abandoned workspaces, never for old DerivedData directories.
All destructive operations are relative to pinned directory descriptors.
"""
import argparse
from contextlib import contextmanager
import ctypes
import errno
import fcntl
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import stat
import struct
import sys
import time


REPOSITORY = Path(__file__).resolve().parents[1]
AREA = "ReviewPlan.noindex"
ISSUER = ".reviewplan-issuer-v1"
NO_INDEX = ".metadata_never_index"
PURPOSE = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,47}")
WORKSPACE = re.compile(PURPOSE.pattern + r"-[0-9a-f]{32}")
GRACE_NS = 15 * 60 * 1_000_000_000
DIRECTORY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


class UnsafeWorkspace(Exception):
    """A pathname or an ownership record could not be authenticated."""


def _require(condition):
    if not condition:
        raise UnsafeWorkspace("工作区身份或路径无法核对，已停止清理。")


def _libproc():
    if sys.platform != "darwin":
        raise UnsafeWorkspace("构建工作区需要 macOS。")
    return ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)


def _start(pid):
    """Return microsecond process identity, or None only for confirmed exit."""
    # macOS 64-bit sys/proc_info.h, struct proc_bsdinfo. Validate its size
    # and returned PID before using pbi_start_tvsec and pbi_start_tvusec.
    layout = struct.Struct("=12I48s6I2Q")
    buffer = ctypes.create_string_buffer(layout.size)
    query = _libproc().proc_pidinfo
    query.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
    ctypes.set_errno(0)
    count = query(pid, 3, 0, buffer, len(buffer))  # PROC_PIDTBSDINFO
    if count <= 0 and ctypes.get_errno() == errno.ESRCH:
        return None
    if count != layout.size:
        raise OSError("无法核对构建进程。")
    values = layout.unpack(buffer)
    _require(values[3] == pid and values[-2] > 0 and values[-1] < 1_000_000)
    return values[-2] * 1_000_000 + values[-1]


def _in_use(executable):
    """Check only this build's executable vnode. Never inspect command lines."""
    query = _libproc().proc_listpidspath
    query.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_char_p, ctypes.c_uint32,
                      ctypes.c_void_p, ctypes.c_int]
    pids = (ctypes.c_int * 8)()
    # PROC_ALL_PIDS, PROC_LISTPIDSPATH_EXCLUDE_EVTONLY. A negative return
    # means the check failed. In that case the bundle must also be retained.
    return query(1, 0, os.fsencode(executable), 2, pids, ctypes.sizeof(pids)) != 0


def _identity(info):
    return [info.st_dev, info.st_ino, int(info.st_birthtime * 1_000_000)]


def _check_entry(parent, name, fd):
    entry = os.stat(name, dir_fd=parent, follow_symlinks=False)
    _require(os.path.samestat(entry, os.fstat(fd)))


@contextmanager
def _directory(parent, name, *, create=False, private=False):
    if create:
        try:
            os.mkdir(name, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
    fd = os.open(name, DIRECTORY, dir_fd=parent)
    try:
        info = os.fstat(fd)
        _require(info.st_dev == os.fstat(parent).st_dev and info.st_uid == os.geteuid())
        if private:
            _require(not info.st_mode & 0o022)
        _check_entry(parent, name, fd)
        yield fd
    finally:
        os.close(fd)


def _write_new(parent, name, data):
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC
    fd = os.open(name, flags, 0o600, dir_fd=parent)
    try:
        if os.write(fd, data) != len(data):
            raise OSError("无法完整写入工作区记录。")
        os.fsync(fd)
    except BaseException:
        _check_entry(parent, name, fd)
        os.unlink(name, dir_fd=parent)
        raise
    finally:
        os.close(fd)


def _read(parent, name):
    info = os.stat(name, dir_fd=parent, follow_symlinks=False)
    _require(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid() and info.st_nlink == 1
             and not info.st_mode & 0o077 and info.st_size <= 2048)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=parent)
    try:
        _require(os.path.samestat(info, os.fstat(fd)))
        data = os.read(fd, 2049)
        _require(len(data) == info.st_size)
        return data
    finally:
        os.close(fd)


@contextmanager
def _locked(create):
    """Serialize creators, explicit cleanup and sweeping, including across shells."""
    project = os.open(REPOSITORY, DIRECTORY)
    try:
        with _directory(project, ".build", create=create, private=True) as build:
            with _directory(build, AREA, create=create, private=True) as root:
                fcntl.flock(root, fcntl.LOCK_EX)
                _check_entry(project, ".build", build)
                _check_entry(build, AREA, root)
                if create:
                    for name, payload in ((NO_INDEX, b""), (ISSUER, secrets.token_bytes(32))):
                        try:
                            _write_new(root, name, payload)
                        except FileExistsError:
                            pass
                _require(_read(root, NO_INDEX) == b"")
                secret = _read(root, ISSUER)
                _require(len(secret) == 32)
                yield root, secret
    finally:
        os.close(project)


def _receipt(name):
    return "." + name + ".owner"


def _location(name):
    return REPOSITORY / ".build" / AREA / name


def create(purpose):
    _require(PURPOSE.fullmatch(purpose))
    with _locked(True) as (root, secret):
        pid = os.getppid()
        start = _start(pid)
        _require(pid > 1 and start is not None and os.getppid() == pid)
        name = purpose + "-" + secrets.token_hex(16)
        os.mkdir(name, 0o700, dir_fd=root)
        with _directory(root, name, private=True) as fd:
            record = [1, name, _identity(os.fstat(root)), _identity(os.fstat(fd)),
                      os.geteuid(), pid, start, time.time_ns()]
            payload = json.dumps(record, separators=(",", ":")).encode("ascii")
            # Outside the workspace so Xcode may clear its output. Keep the
            # signed receipt until the directory is gone, even after SIGKILL.
            try:
                _write_new(root, _receipt(name), hmac.digest(secret, payload, "sha256") + payload)
            except BaseException:
                _check_entry(root, name, fd)
                os.rmdir(name, dir_fd=root)
                raise
        return _location(name)


def _verify(root, secret, name):
    data = _read(root, _receipt(name))
    mac, payload = data[:32], data[32:]
    _require(hmac.compare_digest(mac, hmac.digest(secret, payload, "sha256")))
    record = json.loads(payload)
    _require(record[:3] == [1, name, _identity(os.fstat(root))] and record[4] == os.geteuid())
    return record[3], record[5], record[6], record[7]


def _busy(fd, path, cutoff):
    """Preflight the whole tree before deleting even one file."""
    info = os.fstat(fd)
    if cutoff and max(info.st_mtime_ns, info.st_ctime_ns) > cutoff:
        return True
    macos = path.name == "MacOS" and path.parent.name == "Contents"
    flat_bundle = path.suffix.lower() == ".app"
    with os.scandir(fd) as entries:
        for entry in entries:
            data = entry.stat(follow_symlinks=False)
            _require(data.st_dev == info.st_dev)
            if cutoff and max(data.st_mtime_ns, data.st_ctime_ns) > cutoff:
                return True
            if stat.S_ISDIR(data.st_mode):
                with _directory(fd, entry.name) as child:
                    if _busy(child, path / entry.name, cutoff):
                        return True
            elif stat.S_ISREG(data.st_mode) and (macos or (flat_bundle and data.st_mode & 0o111)):
                if _in_use(path / entry.name):
                    return True
    return False


def _erase(fd):
    # Never resolve a child symlink, including framework links in .app bundles.
    device = os.fstat(fd).st_dev
    for name in os.listdir(fd):
        info = os.stat(name, dir_fd=fd, follow_symlinks=False)
        _require(info.st_dev == device)
        if stat.S_ISDIR(info.st_mode):
            with _directory(fd, name) as child:
                _require(os.path.samestat(info, os.fstat(child)))
                _erase(child)
                _check_entry(fd, name, child)
                os.rmdir(name, dir_fd=fd)
        else:
            os.unlink(name, dir_fd=fd)


def _remove(root, secret, name, sweeping):
    _require(WORKSPACE.fullmatch(name))
    try:
        actual = os.stat(name, dir_fd=root, follow_symlinks=False)
    except FileNotFoundError:
        # May have exited between rmdir and receipt removal. A repeated
        # cleanup is harmless, but an unsigned file must never be unlinked.
        try:
            _verify(root, secret, name)
        except FileNotFoundError:
            return True
    else:
        expected, owner, start, created = _verify(root, secret, name)
        _require(stat.S_ISDIR(actual.st_mode) and _identity(actual) == expected)
        cutoff = time.time_ns() - GRACE_NS if sweeping else 0
        if sweeping and created > cutoff:
            return False
        if _start(owner) == start and (sweeping or os.getppid() != owner):
            return False
        with _directory(root, name, private=True) as fd:
            _require(_identity(os.fstat(fd)) == expected)
            if _busy(fd, _location(name), cutoff):
                return False
            _check_entry(root, name, fd)
            _erase(fd)
            _check_entry(root, name, fd)
            os.rmdir(name, dir_fd=root)
    os.unlink(_receipt(name), dir_fd=root)
    return True


def clean(path):
    raw = os.fspath(path)
    raw = raw[:-1] if raw.endswith("/") else raw
    name = os.path.basename(raw)
    _require(WORKSPACE.fullmatch(name) and raw == str(_location(name)))
    with _locked(False) as (root, secret):
        return _remove(root, secret, name, False)


def sweep():
    # An untouched checkout does not need to create any directories.
    try:
        with _locked(False) as (root, secret):
            for entry in os.listdir(root):
                if not (entry.startswith(".") and entry.endswith(".owner")):
                    continue
                name = entry[1:-len(".owner")]
                try:
                    _remove(root, secret, name, True)
                except (OSError, UnsafeWorkspace):
                    # An inaccessible or changed candidate is never trusted.
                    continue
    except FileNotFoundError:
        pass


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("create").add_argument("purpose")
    commands.add_parser("clean").add_argument("path")
    commands.add_parser("sweep")
    args = parser.parse_args(argv)
    try:
        if args.action == "create":
            print(create(args.purpose))
        elif args.action == "clean":
            if not clean(args.path):
                print("工作区仍在构建或使用中，已保留。", file=sys.stderr)
        else:
            sweep()
        return 0
    except (OSError, UnsafeWorkspace, RecursionError) as error:
        message = error.strerror or "工作区无法安全访问。" if isinstance(error, OSError) else str(error)
        print("ReviewPlan: " + message, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
