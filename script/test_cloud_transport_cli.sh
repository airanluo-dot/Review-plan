#!/bin/bash
# Exercise the real read-only CLI, including file identities and nanosecond stamps.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
build=.build/transport-cli
swift build --scratch-path "$build" --product review-plan
binary="$(swift build --scratch-path "$build" --show-bin-path)/review-plan"
"$binary" validate --strict content Examples/v2
python3 -B - "$binary" <<'PY'
import hashlib, os, pathlib, shutil, stat, subprocess, sys, tempfile

def inventory(root):
    result = {}
    for entry in [root, *root.rglob("*")]:
        meta = entry.lstat()
        record = [meta.st_dev, meta.st_ino, meta.st_mode, meta.st_size, meta.st_mtime_ns, meta.st_ctime_ns]
        if stat.S_ISREG(meta.st_mode):
            sha = hashlib.sha256()
            with entry.open("rb") as source:
                for chunk in iter(lambda: source.read(512 << 10), b""):
                    sha.update(chunk)
            record.append(sha.hexdigest())
        elif stat.S_ISLNK(meta.st_mode):
            record.append(os.readlink(entry))
        result[entry.relative_to(root)] = record
    return result

def check(root, mode, expected):
    before = inventory(root)
    result = subprocess.run([sys.argv[1], "validate", "--strict", str(root / "content")], capture_output=True)
    if result.returncode != expected or inventory(root) != before:
        raise SystemExit(f"{mode} failed status or read-only check, status={result.returncode}")
    print(f"CLI {mode}: expected exit={expected}, observed={result.returncode}, original bytes, identities and dates unchanged")

with tempfile.TemporaryDirectory(prefix="transport-cli-run-", dir=".build") as temp:
    parent = pathlib.Path(temp)
    shutil.copytree("Docs/Sync/examples/vault/content", parent / "content")
    item = next((parent / "content").rglob("*.txt"))
    block = ("课堂资料🧮\n" * 65536).encode()
    with item.open("wb") as stream:
        for _ in range(130): stream.write(block)
    assert item.stat().st_size > 128 << 20
    print("CLI attachment length", item.stat().st_size)
    check(parent, "multibyte", 0)
    with item.open("ab") as stream: stream.write(b"\xe4\xb8")
    check(parent, "truncated UTF-8", 1)
    with item.open("ab") as stream: stream.write(b"\xad\x00")
    check(parent, "NUL", 1)
    other = parent / "outside.txt"
    item.rename(other)
    item.symlink_to(other.resolve())
    check(parent, "symbolic link", 1)
    item.unlink()
    check(parent, "missing original", 1)
PY
