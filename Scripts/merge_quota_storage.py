#!/usr/bin/env python3
"""Reconcile quota-backed stores from two cold profiles into new private staging."""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

from site_storage_transaction import require_regular_tree
import taiga_update as update

COLUMNS = ('id', 'storage_key', 'host', 'name', 'use_count', 'last_accessed',
           'last_modified', 'expiration', 'quota', 'persistent', 'durability')
COMPONENTS = {'IndexedDB', 'FileSystem', 'CacheStorage'}
SIDECARS = ('-journal', '-wal', '-shm')
MAX_ID = (1 << 63) - 1


def require_closed(directory):
    result = subprocess.run(['/usr/sbin/lsof', '-nP', '-Fp', '+D', str(directory)],
                            capture_output=True, timeout=90)
    if result.returncode not in (0, 1) or result.stderr.strip():
        raise RuntimeError('Cannot verify closed website storage')
    if result.stdout.strip():
        raise RuntimeError('Close the browser before preparing its website storage')


def varint(data, offset):
    value = 0
    for shift in range(0, 70, 7):
        if offset >= len(data):
            break
        byte = data[offset]
        offset += 1
        if shift == 63 and byte > 1:
            break
        value |= (byte & 127) << shift
        if byte < 128:
            return value, offset
    raise RuntimeError('Invalid CacheStorage protobuf integer')


def encode_varint(value):
    result = bytearray()
    while value > 127:
        result.append((value & 127) | 128)
        value >>= 7
    result.append(value)
    return bytes(result)


def remap_cache(path, row, new_id):
    # content/browser/cache_storage/cache_storage.proto at the pinned revision.
    # Only top-level field 4 changes. Nested caches and unknown fields stay raw.
    if not path.is_file() or path.stat().st_size > 16 * 1024 * 1024:
        raise RuntimeError('Invalid CacheStorage index file')
    data = path.read_bytes()
    output, seen, offset = bytearray(), {}, 0
    while offset < len(data):
        start = offset
        tag, value_start = varint(data, offset)
        number, wire = tag >> 3, tag & 7
        if not 0 < number < (1 << 29):
            raise RuntimeError('Invalid CacheStorage protobuf field')
        if wire == 0:
            value, offset = varint(data, value_start)
        elif wire == 2:
            size, payload = varint(data, value_start)
            offset = payload + size
            value = data[payload:offset]
        elif wire in (1, 5):
            offset = value_start + {1: 8, 5: 4}[wire]
            value = None
        else:
            raise RuntimeError('Unsupported CacheStorage protobuf field')
        if offset > len(data):
            raise RuntimeError('Truncated CacheStorage protobuf field')
        if number in (3, 4, 5):
            if number in seen or wire != (2 if number == 3 else 0):
                raise RuntimeError('Ambiguous CacheStorage bucket identity')
            seen[number] = value
        output.extend(data[start:value_start] + encode_varint(new_id) if number == 4 else data[start:offset])
    if seen != {3: row[1].encode(), 4: row[0], 5: int(row[3] == '_default')}:
        raise RuntimeError('CacheStorage index belongs to a different bucket')
    path.write_bytes(output)


def bucket_id(name):
    if not re.fullmatch(r'[1-9][0-9]*', name) or len(name) > 19 or int(name) >= MAX_ID:
        raise RuntimeError('Invalid quota bucket directory')
    return int(name)


def read_quota(path):
    with closing(sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)) as db:
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('PRAGMA query_only=ON')
        if db.execute('PRAGMA quick_check').fetchone() != ('ok',):
            raise RuntimeError('Damaged quota database')
        objects = db.execute("SELECT type,name FROM sqlite_master WHERE type IN ('table','view','trigger')").fetchall()
        if set(objects) != {('table', 'meta'), ('table', 'buckets'), ('table', 'sqlite_sequence')}:
            raise RuntimeError('Unsupported quota schema')
        meta = dict(db.execute('SELECT key,value FROM meta'))
        if str(meta.get('version')) != '11' or str(meta.get('last_compatible_version')) != '11':
            raise RuntimeError('Unsupported quota version')
        columns = db.execute('PRAGMA table_info(buckets)').fetchall()
        if tuple(row[1] for row in columns) != COLUMNS:
            raise RuntimeError('Unsupported quota columns')
        rows = db.execute('SELECT ' + ','.join(COLUMNS) + ' FROM buckets ORDER BY id').fetchall()
        keys = set()
        for row in rows:
            if (any(type(row[i]) is not int for i in (0, *range(4, 11)))
                    or any(not isinstance(row[i], str) or not row[i] for i in (1, 3))
                    or not isinstance(row[2], str) or not 0 < row[0] < MAX_ID
                    or row[4] < 0 or row[8] < 0 or row[9] not in (0, 1) or row[10] not in (0, 1)
                    or (row[1], row[3]) in keys):
                raise RuntimeError('Invalid quota bucket metadata')
            keys.add((row[1], row[3]))
        sequence = db.execute("SELECT seq FROM sqlite_sequence WHERE name='buckets'").fetchall()
        if len(sequence) > 1 or (sequence and (type(sequence[0][0]) is not int or not 0 <= sequence[0][0] < MAX_ID)):
            raise RuntimeError('Invalid quota sequence')
        return rows, sequence[0][0] if sequence else 0


def layout(profile):
    root = profile / 'WebStorage'
    require_regular_tree(root)
    ids = set()
    for item in root.iterdir():
        if item.name in {'QuotaManager', *('QuotaManager' + suffix for suffix in SIDECARS)}:
            if not item.is_file():
                raise RuntimeError('Expected ordinary quota files')
            continue
        ident = bucket_id(item.name)
        if not item.is_dir() or not {p.name for p in item.iterdir()} <= COMPONENTS:
            raise RuntimeError('Unsupported quota bucket content')
        if any(not p.is_dir() for p in item.iterdir()):
            raise RuntimeError('Expected bucket component directories')
        ids.add(ident)
    return ids


def legacy_groups(root):
    groups = {}
    if not root.exists():
        return groups
    require_regular_tree(root)
    for path in root.iterdir():
        match = re.fullmatch(r'(.+)\.indexeddb\.(leveldb|blob)', path.name)
        if not match or not path.is_dir():
            raise RuntimeError('Unsupported legacy IndexedDB store')
        groups.setdefault(match[1], []).append(path)
    return groups


def replace_copy(source, destination):
    if destination.is_dir():
        shutil.rmtree(destination)
    update.copy(source, destination)
    if update.profile_hash(source) != update.profile_hash(destination):
        raise RuntimeError('Copied website storage failed verification')


def synchronize(root):
    for item in root.rglob('*'):
        if item.is_file():
            with item.open('rb') as stream:
                os.fsync(stream.fileno())
    for item in sorted((p for p in root.rglob('*') if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
        update.sync_dir(item)
    update.sync_dir(root)


def merge(source, baseline, destination):
    source, baseline, destination = map(lambda p: Path(p).absolute(), (source, baseline, destination))
    update.private_dir(destination.parent)
    if (destination.exists() or destination.is_symlink() or source.is_symlink() or baseline.is_symlink()
            or any(update.paths_overlap(a, b) for a, b in
                   ((source, baseline), (source, destination), (baseline, destination)))):
        raise RuntimeError('Use separate cold profiles and a new private destination')
    for profile in (source, baseline):
        if not profile.is_dir():
            raise RuntimeError('Expected an ordinary cold profile')
        for name in ('WebStorage', 'IndexedDB'):
            if (profile / name).exists() or (profile / name).is_symlink():
                require_regular_tree(profile / name)
    watched = [p / name for p in (source, baseline) for name in ('WebStorage', 'IndexedDB') if (p / name).exists()]
    for directory in watched:
        require_closed(directory)
    before = {path: update.profile_hash(path) for path in watched}
    source_ids, baseline_ids = layout(source), layout(baseline)
    source_rows, _ = read_quota(source / 'WebStorage/QuotaManager')
    baseline_rows, sequence = read_quota(baseline / 'WebStorage/QuotaManager')
    if not source_ids <= {row[0] for row in source_rows}:
        raise RuntimeError('Source has an unregistered quota bucket')
    source_groups = legacy_groups(source / 'IndexedDB')
    legacy_groups(baseline / 'IndexedDB')
    ceiling = max(sequence, *baseline_ids, *(row[0] for row in baseline_rows), 0)
    by_key = {(row[1], row[3]): row[0] for row in baseline_rows}
    mapped = []
    with TemporaryDirectory(prefix='.taiga-quota-', dir=destination.parent) as temporary:
        prepared = Path(temporary) / 'merged'
        prepared.mkdir(mode=0o700)
        update.copy(baseline / 'WebStorage', prepared / 'WebStorage')
        dbpath = prepared / 'WebStorage/QuotaManager'
        dbpath.unlink()
        for suffix in SIDECARS:
            dbpath.with_name(dbpath.name + suffix).unlink(missing_ok=True)
        with (closing(sqlite3.connect((baseline / 'WebStorage/QuotaManager').as_uri() + '?mode=ro', uri=True)) as origin,
              closing(sqlite3.connect(dbpath)) as db):
            origin.backup(db)
            for row in source_rows:
                key = (row[1], row[3])
                ident = by_key.get(key)
                if ident is None:
                    ceiling += 1
                    if ceiling >= MAX_ID:
                        raise RuntimeError('Quota bucket IDs exhausted')
                    ident = ceiling
                    db.execute('INSERT INTO buckets VALUES(' + ','.join('?' for _ in COLUMNS) + ')', (ident, *row[1:]))
                else:
                    db.execute('UPDATE buckets SET ' + ','.join(column + '=?' for column in COLUMNS[1:]) + ' WHERE id=?',
                               (*row[1:], ident))
                mapped.append((row[0], ident))
            db.commit()
        copied = 0
        cache_indexes = 0
        source_by_id = {row[0]: row for row in source_rows}
        for old_id, new_id in mapped:
            origin = source / 'WebStorage' / str(old_id)
            if not origin.exists():
                continue
            target = prepared / 'WebStorage' / str(new_id)
            target.mkdir(mode=0o700, exist_ok=True)
            for component in origin.iterdir():
                replace_copy(component, target / component.name)
                if component.name == 'CacheStorage':
                    remap_cache(target / component.name / 'index.txt', source_by_id[old_id], new_id)
                    cache_indexes += 1
                copied += 1
        if (baseline / 'IndexedDB').exists():
            update.copy(baseline / 'IndexedDB', prepared / 'IndexedDB')
        else:
            (prepared / 'IndexedDB').mkdir(mode=0o700)
        for key, members in source_groups.items():
            for suffix in ('leveldb', 'blob'):
                old = prepared / 'IndexedDB' / (key + '.indexeddb.' + suffix)
                if old.exists():
                    shutil.rmtree(old)
            for member in members:
                replace_copy(member, prepared / 'IndexedDB' / member.name)
        actual, _ = read_quota(dbpath)
        expected = {row[0]: row for row in baseline_rows}
        expected.update({new_id: (new_id, *row[1:]) for row, (_, new_id) in zip(source_rows, mapped)})
        if actual != [expected[key] for key in sorted(expected)]:
            raise RuntimeError('Merged quota identities failed verification')
        if any(update.profile_hash(path) != digest for path, digest in before.items()):
            raise RuntimeError('A cold profile changed during storage preparation')
        synchronize(prepared)
        prepared.rename(destination)
        update.sync_dir(destination.parent)
    return {'sourceBuckets': len(source_rows), 'existingBuckets': len(baseline_rows),
            'newBuckets': len(expected) - len(baseline_rows), 'copiedBucketComponents': copied,
            'legacyIDBStores': len(source_groups), 'remappedCacheIndexes': cache_indexes,
            'idMapping': mapped, 'verified': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('source', 'baseline', 'destination'):
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(merge(args.source, args.baseline, args.destination)))
