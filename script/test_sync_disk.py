"""Mount a new single APFS test image under .build, eject that exact device."""
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import uuid

diskutil = "/usr/sbin/diskutil"
project = pathlib.Path(__file__).resolve().parents[1]
base = (project / ".build").resolve(strict=True)
if base.parent != project or len(sys.argv) != 2:
    raise SystemExit("Expected project's local .build directory")
probe = pathlib.Path(sys.argv[1]).resolve(strict=True)
if base not in probe.parents or probe.name != "CloudDiskProbe":
    raise SystemExit("Unexpected test executable")

nonce = str(uuid.uuid4()).upper()
folder = base / ("DiskPressure-" + nonce)
folder.mkdir(mode=0o700)
volume = folder / "TestVolume"
image = folder / "TestVolume.dmg"
device = None
attached = False
try:
    subprocess.run([diskutil, "image", "create", "blank", "--size", "134217728",
                    "--fs", "APFS", "--volumeName", "RPFixture-" + nonce[:8], image], check=True)
    raw = subprocess.check_output([diskutil, "image", "attach", "--plist", "--nobrowse",
                                   "--mountPoint", volume, image])
    attached = True
    rows = plistlib.loads(raw)["system-entities"]
    mounts = [pathlib.Path(row["mount-point"]).resolve() for row in rows if row.get("mount-point")]
    if mounts != [volume] or volume.stat().st_dev == base.stat().st_dev:
        raise RuntimeError("Unique isolated test volume required")
    # APFS may return the mounted volume first. The rows have no guaranteed
    # ordering. Select the device by its exact generated mount point.
    device = volume
    for row in rows:
        node = row.get("dev-entry", "")
        if row.get("content-hint") == "GUID_partition_scheme" and re.fullmatch(r"/dev/disk[1-9]\d*", node):
            device = node
            break
    size = os.statvfs(volume)
    if not 48 << 20 < size.f_frsize * size.f_blocks <= 128 << 20:
        raise RuntimeError("Refusing unexpected volume capacity")
    label = "RPFixture-" + nonce[:8]
    info = plistlib.loads(subprocess.check_output([diskutil, "info", "-plist", volume]))
    if info.get("VolumeName") != label or info.get("FilesystemType", "").lower() != "apfs":
        raise RuntimeError("Volume name or file system does not match this fixture")
    (volume / "test-owner").write_text(nonce, encoding="ascii")
    subprocess.run([probe, volume, nonce], check=True)
finally:
    if device is not None:
        subprocess.run([diskutil, "eject", device], check=True)
        attached = False
    if not attached and not volume.is_mount() and folder.parent == base:
        shutil.rmtree(folder)
