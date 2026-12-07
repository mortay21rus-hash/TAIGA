#!/usr/bin/env python3
"""Prepare merged Local Storage from closed browser databases using private copies."""
import argparse
from contextlib import ExitStack, contextmanager
from datetime import datetime, timedelta, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
from tempfile import TemporaryDirectory

from import_form_history import source_stamp
from taiga_update import private_dir, sync_dir

DATABASE_FILES = re.compile(r'(CURRENT|MANIFEST-[0-9]+|[0-9]+\.(?:log|ldb|sst))')


def entries(directory):
    result = {}
    for path in directory.iterdir():
        if DATABASE_FILES.fullmatch(path.name):
            value = path.lstat()
            if not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid():
                raise RuntimeError('Expected ordinary owned database files')
            result[path.name] = source_stamp(value)
    if 'CURRENT' not in result:
        raise RuntimeError('Missing LevelDB database')
    return result


@contextmanager
def closed_database(path):
    if path.is_symlink() or not path.is_dir():
        raise RuntimeError('Expected an ordinary database directory')
    descriptor = os.open(path / 'LOCK', os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        value = os.fstat(descriptor)
        if not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid():
            raise RuntimeError('Invalid database lock file')
        try:
            fcntl.lockf(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError('Close the browser before merging its Local Storage') from error
        yield
    finally:
        os.close(descriptor)


def snapshot(source, destination):
    before = entries(source)
    destination.mkdir(mode=0o700)
    for name in before:
        shutil.copy2(source / name, destination / name, follow_symlinks=False)
    if entries(source) != before:
        raise RuntimeError('Database changed while preparing a private snapshot')
    return before


def publish_database(prepared, destination):
    for path in prepared.iterdir():
        if path.is_file():
            descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
            try:
                os.fsync(descriptor)
            finally:
                os.close(descriptor)
    sync_dir(prepared)
    prepared.rename(destination)
    sync_dir(destination.parent)


def _merge(tool, source, baseline, destination, *, previous=None, audit=False):
    source, baseline = Path(source).resolve(strict=True), Path(baseline).resolve(strict=True)
    inputs = [source, baseline]
    if previous is not None:
        inputs.insert(0, Path(previous).resolve(strict=True))
    destination = Path(destination).absolute()
    private_dir(destination.parent)
    if (len(set(inputs)) != len(inputs) or destination.exists() or destination.is_symlink()
            or any(destination.is_relative_to(path) for path in inputs)):
        raise RuntimeError('Use distinct databases and a new private destination')
    with ExitStack() as locks:
        for path in sorted(inputs):
            locks.enter_context(closed_database(path))
        with TemporaryDirectory(prefix='.taiga-local-storage-', dir=destination.parent) as temporary:
            work = Path(temporary)
            copies = [work / str(index) for index in range(len(inputs))]
            stamps = [snapshot(path, copy) for path, copy in zip(inputs, copies)]
            if not audit:
                shutil.copytree(copies[-1], work / 'merged')
            mode = ['--audit-three-way' if audit else '--three-way'] if previous is not None else []
            arguments = [str(Path(tool).resolve(strict=True)), *mode, *map(str, copies)]
            if not audit:
                arguments.append(str(work / 'merged'))
            result = subprocess.run(arguments,
                                    capture_output=True, text=True, timeout=120)
            if result.returncode:
                raise RuntimeError('Native Local Storage delta failed' if previous is not None
                                   else 'Native Local Storage merge failed')
            proof = json.loads(result.stdout)
            if proof.get('verified') is not True:
                raise RuntimeError('Native Local Storage verification failed')
            if previous is not None:
                counts = ('previousRows', 'sourceRows', 'baselineRows', 'selectedPartitions',
                          'appliedPartitions', 'newPartitionsApplied', 'newPartitionsSelected',
                          'conflictingPartitionsRetained', 'alreadyMatchingPartitions',
                          'removedSourcePartitionsRetained', 'replacedRows', 'copiedRows')
                if (any(type(proof.get(key)) is not int or not 0 <= proof[key] <= 200000 for key in counts)
                        or proof.get('auditOnly') is not audit
                        or proof['appliedPartitions'] != (0 if audit else proof['selectedPartitions'])
                        or proof['newPartitionsApplied'] > proof['appliedPartitions']):
                    raise RuntimeError('Incomplete native Local Storage delta verification')
            if any(entries(path) != stamp for path, stamp in zip(inputs, stamps)):
                raise RuntimeError('A browser database changed during the merge')
            if audit:
                return proof
            publish_database(work / 'merged', destination)
    return proof


def merge(tool, source, baseline, destination):
    return _merge(tool, source, baseline, destination)


def merge_delta(tool, previous, source, baseline, destination):
    """Apply only source website partitions without an independent target change."""
    return _merge(tool, source, baseline, destination, previous=previous)


def audit_delta(tool, previous, source, baseline):
    with TemporaryDirectory(prefix='taiga-local-storage-delta-audit-') as temporary:
        return _merge(tool, source, baseline, Path(temporary) / 'unused', previous=previous, audit=True)


def _recent(tool, source, target, changed_after, destination=None):
    if changed_after.utcoffset() is None:
        raise ValueError('Use a Local Storage cutoff with an explicit time zone')
    cutoff = (changed_after - datetime(1601, 1, 1, tzinfo=timezone.utc)) // timedelta(microseconds=1)
    source, target = Path(source), Path(target)
    if source.is_symlink() or target.is_symlink() or source.resolve() == target.resolve():
        raise RuntimeError('Use two separate ordinary Local Storage databases')
    if destination is not None:
        destination = Path(destination).absolute()
        private_dir(destination.parent)
        if (destination.exists() or destination.is_symlink() or
                any(destination.resolve().is_relative_to(path.resolve()) for path in (source, target))):
            raise RuntimeError('Use a new private Local Storage destination')
    with ExitStack() as locks:
        inputs = sorted((source, target)) if destination is not None else [source]
        for path in inputs:
            locks.enter_context(closed_database(path))
        with TemporaryDirectory(prefix='taiga-local-storage-recent-', dir=destination.parent if destination else None) as temporary:
            work = Path(temporary)
            source_before = snapshot(source, work / 'source')
            target_before = snapshot(target, work / 'target')
            prepared = work / 'merged'
            mode = '--add-recent-missing' if destination else '--audit-recent'
            args = [str(Path(tool).resolve(strict=True)), mode, str(work / 'source'), str(work / 'target'), str(cutoff)]
            if destination is not None:
                shutil.copytree(work / 'target', prepared)
                args.append(str(prepared))
            result = subprocess.run(args,
                                    capture_output=True, timeout=120)
            if result.returncode:
                raise RuntimeError('Native Local Storage recent comparison failed')
            if entries(source) != source_before or entries(target) != target_before:
                raise RuntimeError('A database changed during the recent comparison')
            proof = json.loads(result.stdout)
            states = ('matchingPartitions', 'missingTargetPartitions', 'differentTargetPartitions')
            counts = (*states, 'sourceRecentPartitions', 'differentWithRecentTargetWrites',
                      'emptyRecentSourcePartitions', 'invalidWriteMetadata', 'missingWithTargetMetadata',
                      'appliedPartitions', 'addedRows')
            if (not isinstance(proof, dict) or set(proof) != {'verified', *counts} or proof['verified'] is not True or
                    any(type(proof[k]) is not int or not 0 <= proof[k] <= 200000 for k in counts) or
                    sum(proof[k] for k in states) != proof['sourceRecentPartitions'] or
                    proof['differentWithRecentTargetWrites'] > proof['differentTargetPartitions'] or
                    proof['missingWithTargetMetadata'] > proof['missingTargetPartitions']):
                raise RuntimeError('Incomplete Local Storage recent comparison')
            expected = proof['missingTargetPartitions'] - proof['missingWithTargetMetadata'] if destination else 0
            if proof['appliedPartitions'] != expected or bool(proof['addedRows']) != bool(expected):
                raise RuntimeError('Local Storage additions differ from the verified selection')
            if destination is not None:
                publish_database(prepared, destination)
            return proof


def audit_recent(tool, source, target, changed_after):
    """Compare fresh website partitions in stable, disposable snapshots."""
    return _recent(tool, source, target, changed_after)


def merge_recent_missing(tool, source, target, changed_after, destination):
    """Stage only absent website partitions without replacing current values."""
    return _recent(tool, source, target, changed_after, destination)


def verify_data(tool, source, destination):
    source, destination = Path(source).resolve(strict=True), Path(destination).resolve(strict=True)
    if source == destination:
        raise RuntimeError('Use distinct source and destination databases')
    with ExitStack() as locks:
        for path in sorted((source, destination)):
            locks.enter_context(closed_database(path))
        with TemporaryDirectory(prefix='taiga-storage-data-check-') as temporary:
            work = Path(temporary)
            source_before = snapshot(source, work / 'source')
            destination_before = snapshot(destination, work / 'destination')
            result = subprocess.run([str(Path(tool).resolve(strict=True)), '--verify-data',
                                     str(work / 'source'), str(work / 'destination')],
                                    capture_output=True, text=True, timeout=120)
            if result.returncode:
                raise RuntimeError('Native Local Storage data verification failed')
            proof = json.loads(result.stdout)
            if (proof.get('verified') is not True or entries(source) != source_before
                    or entries(destination) != destination_before):
                raise RuntimeError('A database changed during data verification')
    return proof


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', required=True, type=Path, help='LocalStorageMerge built against LevelDB and Snappy')
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--baseline', required=True, type=Path)
    operation = parser.add_mutually_exclusive_group(required=True)
    operation.add_argument('--destination', type=Path)
    operation.add_argument('--audit-after', type=datetime.fromisoformat,
                           help='Compare website partitions written after this ISO 8601 time with zone')
    args = parser.parse_args()
    if args.audit_after is not None:
        if args.baseline is None:
            parser.error('--audit-after needs --baseline')
        proof = audit_recent(args.tool, args.source, args.baseline, args.audit_after)
    else:
        proof = merge(args.tool, args.source, args.baseline, args.destination)
    print(json.dumps(proof))
