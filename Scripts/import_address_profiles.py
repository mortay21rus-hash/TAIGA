#!/usr/bin/env python3
"""Add native local-contact records; never changes automatic-fill preferences."""
from contextlib import closing
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys

from import_form_history import profile_database, stable_source_image
import taiga_update as update
import update_platform as mac

SCHEMA_VERSION = '158'
MAX_BYTES = 128 * 1024 * 1024
MAX_PROFILES = 5000
MAX_TOKENS = MAX_PROFILES * 42
TABLES = ('addresses', 'address_type_tokens')
CONTACT_TYPES = frozenset((3, 4, 5, 7, 9, 14, 32, 33, 34, 35, 36, 60, 77, 79, 81,
    103, 104, 105, 107, 108, 109, 110, 116, 135, 136, 140, 141, 142, 143, 144,
    145, 151, 152, 153, 156, 157, 163, 164, 165, 201, 202, 207))
GUID = re.compile(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}')
COLUMNS = {
    'addresses': (('guid', 'VARCHAR', 0, 1), ('use_count', 'INTEGER', 1, 0),
        ('use_date', 'INTEGER', 1, 0), ('date_modified', 'INTEGER', 1, 0),
        ('language_code', 'VARCHAR', 0, 0), ('label', 'VARCHAR', 0, 0),
        ('initial_creator_id', 'INTEGER', 0, 0), ('record_type', 'INTEGER', 0, 0)),
    'address_type_tokens': (('guid', 'VARCHAR', 0, 1), ('type', 'INTEGER', 0, 2),
        ('value', 'VARCHAR', 0, 0), ('verification_status', 'INTEGER', 0, 0),
        ('observations', 'BLOB', 0, 0)),
}


def _file(path):
    path = Path(path).expanduser().absolute()
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
            or not 100 <= info.st_size <= MAX_BYTES):
        raise RuntimeError('Expected a bounded ordinary owned contact database')
    for suffix in ('-wal', '-shm'):
        if path.with_name(path.name + suffix).exists():
            raise RuntimeError('Close and checkpoint the contact database first')
    journal = path.with_name(path.name + '-journal')
    if journal.exists() or journal.is_symlink():
        marker = journal.lstat()
        if not stat.S_ISREG(marker.st_mode) or marker.st_uid != os.getuid() or marker.st_size:
            raise RuntimeError('Recover the native database before importing contacts')
    return path.resolve(strict=True)


def _schema(db, *, source):
    db.execute('PRAGMA trusted_schema=OFF')
    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'")}
    if source and tables != {'meta', *TABLES}:
        raise RuntimeError('A native contact capsule may contain only its two data tables and metadata')
    meta = dict(db.execute("SELECT key,value FROM meta WHERE key IN ('version','last_compatible_version')"))
    if meta != {'version': SCHEMA_VERSION, 'last_compatible_version': SCHEMA_VERSION}:
        raise RuntimeError('Unsupported native contact database version')
    for table, expected in COLUMNS.items():
        kind = db.execute('SELECT type,sql FROM sqlite_schema WHERE name=?', (table,)).fetchone()
        if not kind or kind[0] != 'table' or not kind[1].upper().startswith('CREATE TABLE'):
            raise RuntimeError('Expected an ordinary native contact table')
        columns = db.execute('PRAGMA table_xinfo(' + table + ')').fetchall()
        if (tuple((c[1], c[2].upper(), c[3], c[5]) for c in columns) != expected
                or any(c[6] for c in columns)
                or db.execute('PRAGMA foreign_key_list(' + table + ')').fetchall()
                or db.execute("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND tbl_name=?", (table,)).fetchone()):
            raise RuntimeError('Unsupported contact schema, relationship or trigger')
    if db.execute('PRAGMA quick_check').fetchone() != ('ok',):
        raise RuntimeError('Damaged native contact database')


def _text(value, *, nullable=False):
    if nullable and value is None:
        return
    if not isinstance(value, str) or '\0' in value:
        raise RuntimeError('Invalid native contact text')
    try:
        if len(value.encode('utf-16-le')) > 4096:
            raise RuntimeError('Native contact text exceeds its limit')
    except UnicodeError:
        raise RuntimeError('Invalid native contact encoding') from None


def _rows(db, *, source):
    profiles = db.execute('SELECT * FROM addresses ORDER BY guid LIMIT ?', (MAX_PROFILES + 1,)).fetchall()
    tokens = db.execute('SELECT * FROM address_type_tokens ORDER BY guid,type LIMIT ?', (MAX_TOKENS + 1,)).fetchall()
    if len(profiles) > MAX_PROFILES or len(tokens) > MAX_TOKENS:
        raise RuntimeError('Native contact row count exceeds its limit')
    grouped = {p[0]: [] for p in profiles}
    for p in profiles:
        if (not isinstance(p[0], str) or not GUID.fullmatch(p[0])
                or any(type(p[i]) is not int or not -(1 << 63) <= p[i] < (1 << 63) for i in (1, 2, 3))
                or p[1] < 0 or p[6] is not None and (type(p[6]) is not int or not 0 <= p[6] < (1 << 31))
                or p[7] not in (0, 1, 2, 3, 4) or source and p[7] != 0):
            raise RuntimeError('Invalid or nonlocal incoming contact profile')
        _text(p[4], nullable=True)
        _text(p[5], nullable=True)
    for token in tokens:
        guid, field, value, status, observations = token
        if (guid not in grouped or type(field) is not int or field not in CONTACT_TYPES
                or status is not None and (type(status) is not int or not 0 <= status <= 5)
                or observations is not None and (not isinstance(observations, bytes) or len(observations) > 65536)):
            raise RuntimeError('Invalid, orphaned or noncontact native token')
        _text(value, nullable=True)
        grouped[guid].append(token)
    if any(not grouped[p[0]] for p in profiles):
        raise RuntimeError('A native contact profile has no tokens')
    return {p[0]: p for p in profiles}, grouped


def _identity(profile, tokens):
    return (profile[4] or '', profile[5] or '',
        tuple((t[1], t[2]) for t in tokens if t[2] not in (None, '')))


def _others(db):
    result = {}
    names = [r[0] for r in db.execute("SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")]
    for name in names:
        if name in TABLES:
            continue
        quoted = '"' + name.replace('"', '""') + '"'
        hashes = sorted(hashlib.sha256(repr(tuple(r)).encode()).hexdigest()
            for r in db.execute('SELECT * FROM ' + quoted))
        result[name] = (len(hashes), hashlib.sha256(''.join(hashes).encode()).hexdigest())
    return result


def merge_address_profiles(source, destination, *, apply, expected_source=None, expected_destination=None):
    """Store native local data only, preserving disabled automatic-fill policies.

    The caller must stop the owning browser and hold its coordinated profile
    locks. The CLI enforces that contract. No address preference is touched.
    """
    source, destination = _file(source), _file(destination)
    if source.samefile(destination):
        raise RuntimeError('Use separate contact source and destination databases')
    source_hash = update.file_hash(source)
    destination_hash = update.file_hash(destination)
    if (expected_source is not None and source_hash != expected_source
            or expected_destination is not None and destination_hash != expected_destination):
        raise RuntimeError('Bound contact source or destination changed')
    try:
        image = stable_source_image(source)
        with closing(sqlite3.connect(':memory:')) as incoming:
            incoming.deserialize(image)
            incoming.execute('PRAGMA query_only=ON')
            _schema(incoming, source=True)
            source_profiles, source_tokens = _rows(incoming, source=True)
        with closing(sqlite3.connect(destination.as_uri() + ('?mode=rw' if apply else '?mode=ro'), uri=True, timeout=.5)) as db:
            if not apply:
                db.execute('PRAGMA query_only=ON')
            db.execute('BEGIN IMMEDIATE' if apply else 'BEGIN')
            try:
                _schema(db, source=False)
                target_profiles, target_tokens = _rows(db, source=False)
                before_other = _others(db)
                identities = {_identity(p, target_tokens[g]) for g, p in target_profiles.items() if p[7] == 0}
                additions = []
                for guid, profile in source_profiles.items():
                    identity = _identity(profile, source_tokens[guid])
                    if guid in target_profiles:
                        if (target_profiles[guid][7] != 0
                                or _identity(target_profiles[guid], target_tokens[guid]) != identity):
                            raise RuntimeError('An independent contact uses a conflicting native identifier')
                    elif identity not in identities:
                        additions.append(guid)
                        identities.add(identity)
                if apply:
                    for guid in additions:
                        db.execute('INSERT INTO addresses VALUES(' + ','.join('?' for _ in COLUMNS['addresses']) + ')', source_profiles[guid])
                        db.executemany('INSERT INTO address_type_tokens VALUES(' + ','.join('?' for _ in COLUMNS['address_type_tokens']) + ')', source_tokens[guid])
                    actual_profiles, actual_tokens = _rows(db, source=False)
                    if (any(actual_profiles.get(g) != p or actual_tokens.get(g) != target_tokens[g]
                            for g, p in target_profiles.items())
                            or any(actual_profiles.get(g) != source_profiles[g] or actual_tokens.get(g) != source_tokens[g] for g in additions)
                            or _others(db) != before_other):
                        raise RuntimeError('Contact import preservation check failed')
                if update.file_hash(source) != source_hash:
                    raise RuntimeError('Contact source changed during import')
                if apply:
                    db.commit()
                else:
                    db.rollback()
                return {'sourceProfiles': len(source_profiles), 'sourceTokens': sum(map(len, source_tokens.values())),
                    'existingProfiles': len(target_profiles), 'added': len(additions),
                    'kept': len(source_profiles) - len(additions), 'applied': apply,
                    'independentExistingDataPreserved': True, 'automaticFillPreferencesChanged': False}
            except BaseException:
                db.rollback()
                raise
    except sqlite3.Error:
        raise RuntimeError('Native contact import failed; its transaction was rolled back') from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--profile', choices=sorted(mac.PROFILES), default='personal')
    parser.add_argument('--expected-source-sha256')
    parser.add_argument('--expected-destination-sha256')
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    try:
        if args.apply and any(not value or not re.fullmatch('[0-9a-f]{64}', value)
                for value in (args.expected_source_sha256, args.expected_destination_sha256)):
            raise RuntimeError('An applied contact import requires both bound database hashes')
        app = mac.inspect_app(args.app)
        if app.bundle == 'app.taiga.browser.agent' and args.profile != 'agent':
            raise RuntimeError('TAIGA Agent supports only its separate agent profile')
        data = update.profile_root(app.bundle)
        with profile_database(data, args.profile) as destination:
            mac.require_stopped(app)
            from site_storage_transaction import require_storage_owner
            require_storage_owner(data, app)
            result = merge_address_profiles(args.source, destination, apply=args.apply,
                expected_source=args.expected_source_sha256, expected_destination=args.expected_destination_sha256)
        print(json.dumps({'profile': args.profile, **result}))
        return 0
    except (OSError, RuntimeError):
        print('Native contact import stopped; private values were not logged', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
