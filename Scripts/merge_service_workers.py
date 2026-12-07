#!/usr/bin/env python3
"""Merge cold native Service Worker stores without changing cached script bytes."""
from dataclasses import dataclass, field
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
from tempfile import TemporaryDirectory

from merge_local_storage import snapshot
from merge_quota_storage import varint, require_closed, read_quota, remap_cache, replace_copy, synchronize
from site_storage_transaction import require_regular_tree
import taiga_update as update

COUNTERS = (b'INITDATA_NEXT_REGISTRATION_ID', b'INITDATA_NEXT_VERSION_ID', b'INITDATA_NEXT_RESOURCE_ID')
VERSION = b'INITDATA_DB_VERSION'


def number(value):
    if (not isinstance(value, bytes) or not re.fullmatch(rb'0|[1-9][0-9]{0,18}', value)
            or int(value) >= (1 << 63) - 1):
        raise RuntimeError('Invalid Service Worker identifier')
    return int(value)


def protobuf(data, required):
    result, offset = {}, 0
    while offset < len(data):
        tag, offset = varint(data, offset)
        key, wire = tag >> 3, tag & 7
        if not 0 < key < (1 << 29):
            raise RuntimeError('Invalid Service Worker protobuf')
        if wire == 0:
            value, offset = varint(data, offset)
        elif wire == 2:
            size, offset = varint(data, offset)
            value, offset = data[offset:offset + size], offset + size
        elif wire in (1, 5):
            size = {1:8, 5:4}[wire]
            value, offset = data[offset:offset + size], offset + size
        else:
            raise RuntimeError('Unsupported Service Worker protobuf wire type')
        if offset > len(data) or (key in required and key in result):
            raise RuntimeError('Damaged Service Worker protobuf')
        if key in required:
            result[key] = value
    if not required <= result.keys():
        raise RuntimeError('Incomplete Service Worker protobuf')
    return result


@dataclass
class Index:
    registrations: dict = field(default_factory=dict)
    versions: dict = field(default_factory=dict)
    resources: dict = field(default_factory=dict)
    owners: dict = field(default_factory=dict)
    counters: tuple = (0, 0, 0)
    pending_gc: int = 0


def analyze(rows):
    result = Index()
    if not rows:
        return result
    if rows.get(VERSION) != b'2' or any(key not in rows for key in COUNTERS):
        raise RuntimeError('Unsupported Service Worker schema')
    result.counters = tuple(number(rows[key]) for key in COUNTERS)
    for key, value in rows.items():
        if key.startswith(b'REG:'):
            parts = key[4:].split(b'\0')
            if len(parts) != 2 or not parts[0]:
                raise RuntimeError('Invalid Service Worker registration key')
            owner, encoded = parts
            ident = number(encoded)
            record = protobuf(value, {1,2,3,4,5,6,7})
            version = record[4]
            if (record[1] != ident or type(version) is not int or not 0 <= version < (1 << 63) - 1
                    or not all(isinstance(record[i], bytes) and record[i] for i in (2,3))
                    or record[5] not in (0,1) or record[6] not in (0,1)
                    or ident in result.registrations or version in result.versions):
                raise RuntimeError('Invalid Service Worker registration metadata')
            result.registrations[ident] = owner
            result.versions[version] = owner
            result.owners[key] = owner
    origins, reverse, user_data, backreferences = set(), set(), set(), set()
    pending_ids = set()
    for key, value in rows.items():
        if key == VERSION or key in COUNTERS or key.startswith(b'REG:'):
            continue
        if key.startswith(b'INITDATA_UNIQUE_ORIGIN:'):
            owner = key[len(b'INITDATA_UNIQUE_ORIGIN:'):]
            if value or not owner:
                raise RuntimeError('Invalid Service Worker origin index')
            origins.add(owner)
        elif key.startswith(b'REGID_TO_ORIGIN:'):
            ident = number(key[len(b'REGID_TO_ORIGIN:'):])
            owner = result.registrations.get(ident)
            if owner is None or owner != value:
                raise RuntimeError('Invalid Service Worker registration index')
            reverse.add(ident)
        elif key.startswith(b'REG_USER_DATA:'):
            parts = key[len(b'REG_USER_DATA:'):].split(b'\0', 1)
            if len(parts) != 2:
                raise RuntimeError('Invalid Service Worker user data key')
            ident = number(parts[0])
            owner = result.registrations.get(ident)
            user_data.add((ident, parts[1]))
        elif key.startswith(b'REG_HAS_USER_DATA:'):
            parts = key[len(b'REG_HAS_USER_DATA:'):].rsplit(b'\0', 1)
            if len(parts) != 2 or value:
                raise RuntimeError('Invalid Service Worker user data index')
            ident = number(parts[1])
            owner = result.registrations.get(ident)
            backreferences.add((ident, parts[0]))
        elif key.startswith(b'RES:'):
            parts = key[4:].split(b'\0')
            if len(parts) != 2:
                raise RuntimeError('Invalid Service Worker resource key')
            version, ident = map(number, parts)
            owner = result.versions.get(version)
            record = protobuf(value, {1,2})
            if (record[1] != ident or not isinstance(record[2], bytes) or not record[2]
                    or (ident in result.resources and result.resources[ident] != owner)):
                raise RuntimeError('Invalid Service Worker resource metadata')
            result.resources[ident] = owner
        elif key.startswith((b'URES:', b'PRES:')):
            ident = number(key[5:])
            if value:
                raise RuntimeError('Invalid Service Worker pending resource')
            pending_ids.add(ident)
            result.pending_gc += 1
            continue
        else:
            raise RuntimeError('Unsupported Service Worker schema row')
        if owner is None:
            raise RuntimeError('Service Worker record has no registered owner')
        result.owners[key] = owner
    if (origins != set(result.registrations.values()) or reverse != set(result.registrations)
            or user_data != backreferences):
        raise RuntimeError('Inconsistent Service Worker registration index')
    maxima = (max(result.registrations, default=-1), max(result.versions, default=-1),
              max((*result.resources, *pending_ids), default=-1))
    if any(counter <= maximum for counter, maximum in zip(result.counters, maxima)):
        raise RuntimeError('Service Worker counter would reuse an existing identifier')
    return result


def merge_records(source, baseline):
    incoming, previous = analyze(source), analyze(baseline)
    # Installed extension workers belong to the target's registered packages.
    # Copying another browser's cached executable can silently replace a patched
    # worker even while its on-disk package and recorded fingerprint are correct.
    # Validate the whole input above, but transfer only website registrations.
    # Compatible extension values/IndexedDB/CacheStorage are separate data.
    source_owners = {owner for owner in incoming.registrations.values()
                     if owner.startswith((b'http://', b'https://'))}
    imported = [set(ident for ident, owner in mapping.items() if owner in source_owners)
                for mapping in (incoming.registrations, incoming.versions, incoming.resources)]
    retained = [set(ident for ident, owner in mapping.items() if owner not in source_owners)
                for mapping in (previous.registrations, previous.versions, previous.resources)]
    if any(new & keep for new, keep in zip(imported, retained)):
        # The actual Yandex/current TAIGA snapshots have no such collisions.
        # Refuse instead of relabeling immutable cached script entry keys.
        raise RuntimeError('Service Worker identifier collision between independent sites')
    result = {key: baseline[key] for key, owner in previous.owners.items() if owner not in source_owners}
    result.update({key:source[key] for key, owner in incoming.owners.items() if owner in source_owners})
    result[VERSION] = b'2'
    for key, source_counter, target_counter in zip(COUNTERS, incoming.counters, previous.counters):
        result[key] = str(max(source_counter, target_counter)).encode()
    analyze(result)
    return result, {'sourceRegistrations':len(imported[0]), 'retainedRegistrations':len(retained[0]),
                    'skippedNonWebsiteRegistrations':len(incoming.registrations)-len(imported[0]),
                    'sourceResources':sorted(imported[2]), 'retainedResources':sorted(retained[2]),
                    'discardedPendingGC':incoming.pending_gc + previous.pending_gc, 'verified':True}


def database_rows(tool, folder):
    process = subprocess.run([str(tool), 'read', str(folder)], capture_output=True, timeout=120)
    if process.returncode or len(process.stdout) > 128 * 1024 * 1024:
        raise RuntimeError('Native private snapshot read failed')
    fields, offset = [], 0
    while offset < len(process.stdout):
        if len(process.stdout) - offset < 4:
            raise RuntimeError('Truncated private snapshot')
        size, = struct.unpack_from('<I', process.stdout, offset)
        offset += 4
        if size > 4 * 1024 * 1024 or offset + size > len(process.stdout):
            raise RuntimeError('Invalid private snapshot field')
        fields.append(process.stdout[offset:offset + size])
        offset += size
    if len(fields) % 2 or len(set(fields[::2])) != len(fields) // 2:
        raise RuntimeError('Invalid private snapshot rows')
    return dict(zip(fields[::2], fields[1::2]))


def write_database(tool, folder, rows):
    payload = bytearray()
    for key, value in sorted(rows.items()):
        for data in (key, value):
            if len(data) > 4 * 1024 * 1024:
                raise RuntimeError('Private snapshot field exceeds the size limit')
            payload.extend(struct.pack('<I', len(data)))
            payload.extend(data)
    if len(payload) > 128 * 1024 * 1024:
        raise RuntimeError('Private snapshot exceeds the size limit')
    process = subprocess.run([str(tool), 'write', str(folder)], input=payload, capture_output=True, timeout=120)
    if process.returncode or database_rows(tool, folder) != rows:
        raise RuntimeError('Native private snapshot write verification failed')


def copy_script(root, target, ident):
    key = str(ident).encode()
    hashed = f'{int.from_bytes(hashlib.sha1(key).digest()[:8], "little"):016x}'
    if not (root / (hashed + '_0')).is_file():
        raise RuntimeError('A registered Service Worker script is missing')
    count = 0
    for suffix in ('_0', '_1'):
        path = root / (hashed + suffix)
        if not path.exists():
            continue
        with path.open('rb') as stream:
            header = stream.read(24)
            if len(header) != 24:
                raise RuntimeError('Truncated Service Worker script header')
            magic, version, size, _key_hash, _padding = struct.unpack('<QIIII', header)
            if (magic != 0xfcfb6d1ba7725c30 or version != 5 or size != len(key) or stream.read(size) != key
                    or path.stat().st_size < 48 + size):
                raise RuntimeError('Service Worker script belongs to a different resource')
            stream.seek(-24, 2)
            footer = struct.unpack('<QIIII', stream.read(24))
            if footer[0] != 0xf4fa6f45970d41d8 or footer[1] & ~3:
                raise RuntimeError('Invalid Service Worker script footer')
        destination = target / path.name
        if destination.exists():
            raise RuntimeError('Service Worker script hash collision')
        update.copy(path, destination)
        if update.file_hash(path) != update.file_hash(destination):
            raise RuntimeError('Service Worker script copy differs')
        count += 1
    return count


def merge(tool, source, baseline, quota, destination):
    tool = Path(tool).resolve(strict=True)
    source, baseline, quota, destination = [Path(p).absolute() for p in (source, baseline, quota, destination)]
    update.private_dir(destination.parent)
    paths = (source, baseline, quota, destination)
    if (destination.exists() or destination.is_symlink() or any(p.is_symlink() for p in paths)
            or any(update.paths_overlap(a, b) for i,a in enumerate(paths) for b in paths[i+1:])):
        raise RuntimeError('Use distinct cold profiles, prepared quota and a new private destination')
    roots = [p / 'Service Worker' for p in (source, baseline)]
    for root in roots:
        if root.exists():
            require_regular_tree(root)
            if not {p.name for p in root.iterdir()} <= {'Database', 'ScriptCache', 'CacheStorage'}:
                raise RuntimeError('Unsupported Service Worker directory')
            require_closed(root)
    before = {root:update.profile_hash(root) if root.exists() else None for root in roots}
    quota_files = [p / 'WebStorage/QuotaManager' for p in (source, baseline, quota)]
    for profile in (source, baseline, quota):
        require_regular_tree(profile / 'WebStorage')
        require_closed(profile / 'WebStorage')
    quota_before = {p:update.file_hash(p) for p in quota_files}
    source_quota, _ = read_quota(source / 'WebStorage/QuotaManager')
    baseline_quota, _ = read_quota(baseline / 'WebStorage/QuotaManager')
    staged_quota, _ = read_quota(quota / 'WebStorage/QuotaManager')
    by_key = {(r[1],r[3]):r for r in staged_quota}
    with TemporaryDirectory(prefix='.taiga-service-workers-', dir=destination.parent) as temporary:
        work = Path(temporary)
        records = []
        for index, root in enumerate(roots):
            if (root / 'Database').exists():
                copy = work / f'database-{index}'
                snapshot(root / 'Database', copy)
                records.append(database_rows(tool, copy))
            else:
                records.append({})
        merged, proof = merge_records(*records)
        prepared = work / 'prepared'
        prepared.mkdir(mode=0o700)
        write_database(tool, prepared / 'Database', merged)
        cache = prepared / 'CacheStorage'
        cache.mkdir(mode=0o700)
        legacy_caches = 0
        # Baseline first, then source replaces matching origin hashes.
        for root, quota_rows in ((roots[1], baseline_quota), (roots[0], source_quota)):
            if not (root / 'CacheStorage').exists():
                continue
            by_id = {r[0]:r for r in quota_rows}
            for folder in (root / 'CacheStorage').iterdir():
                if not folder.is_dir() or not re.fullmatch(r'[a-f0-9]{40}', folder.name):
                    raise RuntimeError('Unsupported legacy CacheStorage directory')
                index = folder / 'index.txt'
                if not index.is_file() or index.stat().st_size > 16 * 1024 * 1024:
                    raise RuntimeError('Invalid legacy CacheStorage index')
                identity = protobuf(index.read_bytes(), {3,4,5})
                row = by_id.get(identity[4])
                if row is None or row[3] != '_default' or '^' in row[1] or (row[1],row[3]) not in by_key:
                    raise RuntimeError('Legacy CacheStorage has no matching quota identity')
                target = cache / folder.name
                replace_copy(folder, target)
                remap_cache(target / 'index.txt', row, by_key[(row[1],row[3])][0])
                legacy_caches += 1
        scripts = prepared / 'ScriptCache'
        scripts.mkdir(mode=0o700)
        files = 0
        for root, ids in ((roots[0],proof['sourceResources']), (roots[1],proof['retainedResources'])):
            for ident in ids:
                files += copy_script(root / 'ScriptCache', scripts, ident)
        if files:
            # The small backend format marker stays; the real index is rebuilt
            # by Chromium from the preserved immutable entry files.
            marker = next((p / 'ScriptCache/index' for p in roots if (p / 'ScriptCache/index').is_file()), None)
            if marker is None:
                raise RuntimeError('Service Worker script cache format marker is missing')
            update.copy(marker, scripts / 'index')
        if (any((update.profile_hash(root) if root.exists() else None) != value for root,value in before.items())
                or any(update.file_hash(p) != value for p,value in quota_before.items())):
            raise RuntimeError('A cold Service Worker profile changed during preparation')
        synchronize(prepared)
        prepared.rename(destination)
        update.sync_dir(destination.parent)
    return {**proof, 'copiedScriptFiles':files, 'processedLegacyCacheIndexes':legacy_caches}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('tool', 'source', 'baseline', 'quota', 'destination'):
        parser.add_argument('--' + name, type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(merge(args.tool, args.source, args.baseline, args.quota, args.destination)))
