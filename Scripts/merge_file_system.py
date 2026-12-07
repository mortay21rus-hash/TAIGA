#!/usr/bin/env python3
"""Merge legacy sandbox file systems by their native, unversioned origin map."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

from merge_local_storage import snapshot
from merge_quota_storage import require_closed, synchronize, replace_copy
from site_storage_transaction import require_regular_tree
import taiga_update as update


def directory_number(value):
    if (not isinstance(value, str) or not re.fullmatch(r'[0-9]{3,10}', value)
            or int(value) >= (1 << 31) - 1 or value != f'{int(value):03d}'):
        raise RuntimeError('Invalid File System directory path')
    return int(value)


def layout(root):
    if root is None:
        return set()
    require_regular_tree(root)
    result = set()
    for path in root.iterdir():
        if not path.is_dir():
            raise RuntimeError('Unsupported File System entry')
        if path.name == 'Origins':
            continue
        directory_number(path.name)
        result.add(path.name)
    return result


def merge(tool, source, baseline, destination):
    source, destination = Path(source).absolute(), Path(destination).absolute()
    baseline = Path(baseline).absolute() if baseline is not None else None
    update.private_dir(destination.parent)
    inputs = [source, *([baseline] if baseline is not None else [])]
    if (destination.exists() or destination.is_symlink()
            or any(path.is_symlink() or not path.is_dir() or update.paths_overlap(path, destination) for path in inputs)
            or (baseline is not None and update.paths_overlap(source, baseline))):
        raise RuntimeError('Use separate cold file systems and a new private destination')
    source_ids, baseline_ids = layout(source), layout(baseline)
    for path in inputs:
        require_closed(path)
    before = {path: update.profile_hash(path) for path in inputs}
    with TemporaryDirectory(prefix='.taiga-file-system-', dir=destination.parent) as temporary:
        work = Path(temporary)
        prepared = work / 'merged'
        if baseline is not None:
            update.copy(baseline, prepared)
        else:
            prepared.mkdir(mode=0o700)
        snapshot(source / 'Origins', work / 'source-origins')
        if baseline is not None and (baseline / 'Origins').exists():
            snapshot(baseline / 'Origins', work / 'baseline-origins')
            shutil.copytree(work / 'baseline-origins', work / 'merged-origins')
        else:
            for name in ('baseline-origins', 'merged-origins'):
                (work / name).mkdir(mode=0o700)
        ceiling = max((-1, *(directory_number(value) for value in baseline_ids)))
        result = subprocess.run([str(Path(tool).resolve(strict=True)), str(work / 'source-origins'),
                                 str(work / 'baseline-origins'), str(work / 'merged-origins'), str(ceiling)],
                                capture_output=True, text=True, timeout=120)
        if result.returncode:
            raise RuntimeError('The native File System origin merge failed')
        proof = json.loads(result.stdout)
        moves = proof.get('moves')
        if (proof.get('verified') is not True or not isinstance(moves, list)
                or any(not isinstance(row, list) or len(row) != 2 for row in moves)
                or proof.get('sourceOrigins') != len(moves)):
            raise RuntimeError('Invalid native File System merge result')
        for row in moves:
            for value in row:
                directory_number(value)
        if (len({row[0] for row in moves}) != len(moves)
                or len({row[1] for row in moves}) != len(moves)):
            raise RuntimeError('Duplicate native File System merge paths')
        if not source_ids <= {row[0] for row in moves}:
            raise RuntimeError('Source File System has an unregistered directory')
        if (prepared / 'Origins').exists():
            shutil.rmtree(prepared / 'Origins')
        update.copy(work / 'merged-origins', prepared / 'Origins')
        for old, new in moves:
            target = prepared / new
            if old in source_ids:
                replace_copy(source / old, target)
            elif target.exists():
                shutil.rmtree(target)
        if any(update.profile_hash(path) != value for path, value in before.items()):
            raise RuntimeError('A cold File System changed during preparation')
        synchronize(prepared)
        prepared.rename(destination)
        update.sync_dir(destination.parent)
    return proof


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('tool', 'source', 'destination'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--baseline', type=Path)
    args = parser.parse_args()
    print(json.dumps(merge(args.tool, args.source, args.baseline, args.destination)))
