"""Build a read-only Finder image and verify the installed bytes on a Mac."""
from pathlib import Path
from tempfile import TemporaryDirectory
import hashlib
import os
import plistlib
import subprocess
import sys

from dmgbuild import build_dmg
from ds_store import DSStore

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'script'))
from inspect_release import main as inspect_app, release_version, require

APP = 'ReviewPlan.app'
VOLUME = 'ReviewPlan'
POSITIONS = {APP: (155, 175), 'Applications': (485, 175)}
DISKUTIL = '/usr/sbin/diskutil'


def run(*args):
    return subprocess.run([str(arg) for arg in args], check=True)


def contents(folder):
    files = {}
    for item in folder.rglob('*'):
        require(not item.is_symlink(), 'Unexpected link in application')
        if item.is_file():
            files[item.relative_to(folder)] = hashlib.sha256(item.read_bytes()).digest()
    return files


def verify_install(image, original, workspace):
    raw = subprocess.check_output([DISKUTIL, 'image', 'attach', '--plist', '--nobrowse', str(image)])
    entries = plistlib.loads(raw)['system-entities']
    device = entries[0]['dev-entry']
    try:
        mounts = [Path(e['mount-point']) for e in entries if e.get('mount-point')]
        require(len(mounts) == 1, 'Expected one installer volume')
        volume = mounts[0]
        require(os.statvfs(volume).f_flag & getattr(os, "ST_RDONLY", 1), 'Mounted image is writable')
        require({p.name for p in volume.iterdir() if not p.name.startswith('.')} == set(POSITIONS),
                'Installer must show only the app and the Applications shortcut')
        require(os.readlink(volume / 'Applications') == '/Applications', 'Incorrect drop target')
        require((volume / '.background.tiff').is_file(), 'Missing Retina installer art')
        require((volume / '.VolumeIcon.icns').is_file(), 'Missing volume icon')
        with DSStore.open(str(volume / '.DS_Store'), 'r') as store:
            require(all(store[k]['Iloc'] == v for k, v in POSITIONS.items()), 'Incorrect icon positions')
            require(store['.']['icvp']['backgroundType'] == 2, 'Missing Finder background')
            require(store['.']['icvp']['iconSize'] == 120, 'Incorrect icon size')
            require(not store['.']['bwsp']['ShowToolbar'], 'Unexpected toolbar')
        print('Verified read-only DMG, Finder layout and /Applications shortcut.', flush=True)

        # Never overwrite an existing installation or write to the user's Applications.
        destination = workspace / 'Applications' / APP
        destination.parent.mkdir()
        run('/usr/bin/ditto', volume / APP, destination)
        require(contents(original) == contents(destination), 'App changed during packaging or installation')
        inspect_app(destination)
        if os.getenv('GITHUB_ACTIONS') == 'true' and os.getenv('RUNNER_ENVIRONMENT') == 'github-hosted':
            env = dict(os.environ, TEST_RUNNER_REVIEWPLAN_VOLUME=str(volume),
                       TEST_RUNNER_REVIEWPLAN_APP=str(destination))
            subprocess.run([str(ROOT / 'script' / 'verify_mac.sh'), 'installer'], env=env, check=True, cwd=ROOT)
    finally:
        run(DISKUTIL, 'eject', device)
    print('Verified installed copy, code signature and entitlements.', flush=True)


def main():
    require(sys.platform == 'darwin', 'A Mac is required to build the installer.')
    require(len(sys.argv) == 2, 'usage: package.py /path/to/ReviewPlan.app')
    app = Path(sys.argv[1]).resolve(strict=True)
    require(app.name == APP, 'Unexpected bundle name')
    inspect_app(app)
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    version = release_version(info)
    output = app.parent / f"ReviewPlan-{version}-macOS27-arm64.dmg"
    require(not output.exists() and not output.is_symlink(), 'An installer already exists here')
    with TemporaryDirectory(prefix='ReviewPlan-DMG-') as tmp:
        workspace = Path(tmp)
        background = workspace / 'Installer.tiff'
        image = workspace / output.name
        run('/usr/bin/xcrun', 'swift', Path(__file__).with_name('Background.swift'), background)
        build_dmg(str(image), VOLUME, settings={
            'format': 'UDZO', 'filesystem': 'HFS+', 'shrink': False,
            'files': [str(app)], 'symlinks': {'Applications': '/Applications'},
            'icon': str(app / 'Contents/Resources/ReviewPlan.icns'),
            'background': str(background), 'window_rect': ((168, 132), (640, 380)),
            'icon_locations': POSITIONS, 'icon_size': 120, 'text_size': 14,
            # Let Finder follow the user's extension setting. SetFile -a E
            # adds FinderInfo to the signed bundle, breaking strict verification.
            'show_icon_preview': False,
        }, lookForHiDPI=False)
        verify_install(image, app, workspace)
        digest = hashlib.sha256(image.read_bytes()).hexdigest()
        run('/usr/bin/ditto', image, output)
        require(hashlib.sha256(output.read_bytes()).hexdigest() == digest,
                'The final disk image differs from the installer verified in Finder')
        print(digest, output.name)


if __name__ == '__main__':
    main()
