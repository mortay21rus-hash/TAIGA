#!/usr/bin/env python3
"""Prepare enabled extensions' local/sync value stores from cold private copies."""
import argparse
import base64
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
from tempfile import TemporaryDirectory

from merge_local_storage import closed_database, snapshot
from merge_quota_storage import require_closed, synchronize
from merge_service_workers import database_rows, write_database
from session_storage_package import unique_json, require_regular_tree
import taiga_update as update

AREAS = ('Local Extension Settings', 'Sync Extension Settings')
IDENTIFIER = re.compile(r'[a-p]{32}')


def read_metadata(path, limit):
    # Installed public manifests are normally 0644; update journals require a
    # stricter mode and must not be used as their reader.
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC), 'rb') as stream:
        before = os.fstat(stream.fileno())
        if (not stat.S_ISREG(before.st_mode) or before.st_uid not in (0, os.getuid())
                or before.st_mode & 0o022 or before.st_size > limit):
            raise RuntimeError('Unsafe extension metadata file')
        data = stream.read(limit + 1)
        after = os.fstat(stream.fileno())
        if len(data) > limit or (before.st_ino, before.st_size, before.st_mtime_ns) != (after.st_ino, after.st_size, after.st_mtime_ns):
            raise RuntimeError('Extension metadata changed while being read')
    value = json.loads(data, object_pairs_hook=unique_json)
    if not isinstance(value, dict):
        raise RuntimeError('Expected extension metadata objects')
    return value


def extension_version(profile, identifier):
    preferences = read_metadata(profile / 'Secure Preferences', 32 * 1024 * 1024)
    extensions = preferences.get('extensions')
    settings = extensions.get('settings') if isinstance(extensions, dict) else None
    if not isinstance(settings, dict):
        raise RuntimeError('Invalid installed extension metadata')
    row = settings.get(identifier)
    if (not isinstance(row, dict) or row.get('state', 1) != 1
            or row.get('disable_reasons') not in (None, [], 0)):
        raise RuntimeError('Select only enabled extensions in both browsers')
    raw = row.get('path')
    if not isinstance(raw, str) or not raw:
        raise RuntimeError('The extension has no installed code path')
    folder = Path(raw) if Path(raw).is_absolute() else profile / 'Extensions' / raw
    if folder.resolve(strict=True) != folder.absolute():
        raise RuntimeError('The installed extension code path is a symbolic link')
    manifest = read_metadata(folder / 'manifest.json', 2 * 1024 * 1024)
    stored = row.get('manifest') or {}
    if not isinstance(stored, dict):
        raise RuntimeError('Invalid installed extension manifest metadata')
    version = manifest.get('version')
    if (manifest.get('manifest_version') != 3 or not isinstance(version, str)
            or not re.fullmatch(r'(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){0,3}', version)
            or any(int(part) > 65535 for part in version.split('.'))
            or stored.get('version', version) != version):
        raise RuntimeError('The extension manifest or installed version is inconsistent')
    key = manifest.get('key', stored.get('key'))
    try:
        if not isinstance(key, str) or not 0 < len(key) <= 16384:
            raise ValueError('missing key')
        public = base64.b64decode(key, validate=True)
        identity = ''.join(chr(97 + int(nibble, 16)) for nibble in hashlib.sha256(public).hexdigest()[:32])
    except (ValueError, TypeError):
        raise RuntimeError('Invalid installed extension public-key identity') from None
    if not public or identity != identifier:
        raise RuntimeError('Installed extension public-key identity does not match its data')
    return version


def areas_stamp(profile):
    result = {'preferences': update.file_hash(profile / 'Secure Preferences')}
    for area in AREAS:
        root = profile / area
        if not root.exists() and not root.is_symlink():
            result[area] = None
            continue
        require_regular_tree(root)
        if not root.is_dir() or any(not IDENTIFIER.fullmatch(p.name) or not p.is_dir() for p in root.iterdir()):
            raise RuntimeError('Unexpected extension value-store layout')
        result[area] = update.profile_hash(root)
    return result


def validate_values(rows):
    def invalid_number(_value):
        raise ValueError('nonfinite JSON number')
    try:
        for key, value in rows.items():
            key.decode('utf-8')
            json.loads(value.decode('utf-8'), parse_constant=invalid_number)
    except (ValueError, UnicodeError, RecursionError):
        raise RuntimeError('Invalid JSON in the selected extension value store') from None


def merge(tool, source_profile, baseline_profile, destination, extension_ids):
    identifiers = tuple(extension_ids)
    if (not identifiers or len(identifiers) > 256
            or any(not isinstance(value, str) or not IDENTIFIER.fullmatch(value) for value in identifiers)
            or len(set(identifiers)) != len(identifiers)):
        raise RuntimeError('Select unique explicit extension identifiers')
    roots = []
    for path in (source_profile, baseline_profile):
        path = Path(path)
        if path.is_symlink() or not path.is_dir():
            raise RuntimeError('Use ordinary cold browser profiles')
        roots.append(path.resolve(strict=True))
    source, baseline = roots
    destination = Path(destination)
    if destination.is_symlink():
        raise RuntimeError('Use an ordinary new destination')
    destination = destination.resolve()
    update.private_dir(destination.parent)
    if (update.paths_overlap(source, baseline) or destination.exists() or destination.is_symlink()
            or any(update.paths_overlap(destination, root) for root in roots)):
        raise RuntimeError('Use separate profiles and a new private destination')
    versions = {}
    for identifier in identifiers:
        old, new = (extension_version(root, identifier) for root in roots)
        if old != new:
            raise RuntimeError('Extension versions must match before transferring settings')
        versions[identifier] = old
    for root in roots:
        require_closed(root)
    initial = [areas_stamp(root) for root in roots]
    with ExitStack() as locks:
        databases = []
        for root in roots:
            for area in AREAS:
                directory = root / area
                if directory.exists():
                    databases.extend(path for path in directory.iterdir()
                                     if root == baseline or path.name in identifiers)
        for database in sorted(databases):
            locks.enter_context(closed_database(database))
        if initial != [areas_stamp(root) for root in roots]:
            raise RuntimeError('Extension data changed before its cold snapshot')
        with TemporaryDirectory(prefix='.taiga-extension-storage-', dir=destination.parent) as temporary:
            work = Path(temporary)
            staged = work / 'result'
            staged.mkdir(mode=0o700)
            proof = {'version':1, 'extensions':versions, 'sourceStores':0, 'sourceRows':0,
                     'retainedMissingSourceAreas':0, 'source':initial[0], 'baseline':initial[1], 'stores':[]}
            for area in AREAS:
                incoming = source / area
                previous = baseline / area
                output = staged / area
                if previous.exists():
                    update.copy(previous, output)
                else:
                    output.mkdir(mode=0o700)
                for identifier in identifiers:
                    origin = incoming / identifier
                    target = output / identifier
                    if not origin.exists():
                        proof['retainedMissingSourceAreas'] += int(target.exists())
                        continue
                    copied = work / (identifier + '-' + str(proof['sourceStores']))
                    stamp = snapshot(origin, copied)
                    rows = database_rows(tool, copied)
                    validate_values(rows)
                    if target.exists():
                        shutil.rmtree(target)
                    write_database(tool, target, rows)
                    proof['stores'].append({'area':area, 'id':identifier, 'rows':len(rows), 'snapshot':stamp})
                    proof['sourceStores'] += 1
                    proof['sourceRows'] += len(rows)
                proof.setdefault('dataHashes', {})[area] = update.profile_hash(output)
            if initial != [areas_stamp(root) for root in roots]:
                raise RuntimeError('Extension data changed during transfer preparation')
            if any(extension_version(root, identifier) != versions[identifier] for root in roots for identifier in identifiers):
                raise RuntimeError('Installed extension code changed during preparation')
            proof['verified'] = True
            update.write_json(staged / 'manifest.json', proof)
            synchronize(staged)
            staged.rename(destination)
            update.sync_dir(destination.parent)
    return proof


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--source-profile', type=Path, required=True)
    parser.add_argument('--baseline-profile', type=Path, required=True)
    parser.add_argument('--destination', type=Path, required=True)
    parser.add_argument('--extension-id', action='append', required=True)
    args = parser.parse_args()
    print(json.dumps(merge(args.tool, args.source_profile, args.baseline_profile, args.destination, args.extension_id)))


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(str(error)) from error
