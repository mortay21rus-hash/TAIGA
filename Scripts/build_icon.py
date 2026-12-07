#!/usr/bin/env python3
"""Package the generated reference artwork into a classic macOS .icns."""
import argparse
import pathlib
import shutil
import subprocess
import tempfile

source = pathlib.Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--work-dir', type=pathlib.Path)
parser.add_argument('--preview', type=pathlib.Path)
parser.add_argument('--output', type=pathlib.Path, default=source/'Resources/AppIcon.icns')
args = parser.parse_args()
if args.work_dir:
    args.work_dir.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(prefix='taiga-icon-', dir=args.work_dir) as folder:
    root = pathlib.Path(folder)
    preview = root/'TAIGA.png'
    subprocess.run(['xcrun', 'swift', str(source/'Scripts/Icon.swift'),
                    str(source/'Resources/AppIconArtwork.png'), str(preview)], check=True)
    iconset = root/'TAIGA.iconset'
    iconset.mkdir()
    for size in [16, 32, 128, 256, 512]:
        for scale in [1, 2]:
            pixels = size*scale
            name = f'icon_{size}x{size}'+('@2x' if scale == 2 else '')+'.png'
            subprocess.run(['sips', '-z', str(pixels), str(pixels), str(preview),
                            '--out', str(iconset/name)], check=True, stdout=subprocess.DEVNULL)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    packaged = root/'AppIcon.icns'
    subprocess.run(['iconutil', '-c', 'icns', str(iconset), '-o', str(packaged)], check=True)
    shutil.copy2(packaged, args.output)
    if args.preview:
        args.preview.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(preview, args.preview)
print(args.output)
