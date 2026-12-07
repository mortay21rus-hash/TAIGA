#!/usr/bin/env python3
"""Merge Chromium-family text-field suggestions into a stopped TAIGA profile."""
import argparse
from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import time

import update_platform as mac
from taiga_update import exclusive, marker_bytes, private_dir, profile_root


TABLE_COLUMNS = ('name', 'value', 'value_lower', 'date_created', 'date_last_used', 'count')
MAX_ROWS = 50_000
MAX_DATABASE_BYTES = 128 * 1024 * 1024
# Chromium's autocomplete retention period is 14 * 31 days.
RETENTION_SECONDS = 14 * 31 * 86400
CREDENTIAL_FIELD = re.compile(
    r'password|passwd|passphrase|(?:access|refresh|auth|security|csrf)token|'
    r'onetime(?:code|password)|verificationcode|securitycode|creditcard|cardnumber|'
    r'cardpin|pincode|пароль|кодподтверждения|кодизсмс'
)


@contextmanager
def profile_database(data, profile):
    if profile not in mac.PROFILES:
        raise RuntimeError('Unknown TAIGA profile')
    with exclusive(data / '.update.lock', create=True), exclusive(data / '.instance.lock') as marker:
        if marker_bytes(marker):
            raise RuntimeError('An interrupted update must be recovered before importing')
        engine = data / 'Chromium'
        folder = engine / ('Default' if profile == 'personal' else profile)
        database = folder / 'Web Data'
        if any(path.is_symlink() for path in (engine, folder, database)) or not database.is_file():
            raise RuntimeError('Expected an initialized TAIGA profile database')
        private_dir(folder)
        if mac.lsof_pids('-Fp', str(database)):
            raise RuntimeError('TAIGA still has the profile database open')
        yield database


def open_database(path, writable=False):
    if not path.is_file() or path.stat().st_size > MAX_DATABASE_BYTES:
        raise RuntimeError('Expected an existing Web Data database no larger than 128 MiB')
    return sqlite3.connect(path.resolve().as_uri() + ('?mode=rw' if writable else '?mode=ro'),
                           uri=True, timeout=0.5)


def source_stamp(value):
    return (value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns, value.st_ctime_ns)


def rollback_journal_stamp(source):
    for suffix in ('-wal', '-shm'):
        if os.path.lexists(source.with_name(source.name + suffix)):
            raise RuntimeError('A live snapshot requires rollback journal mode')
    try:
        value = source.with_name(source.name + '-journal').lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(value.st_mode) or value.st_size != 0:
        raise RuntimeError('The source rollback journal is in use')
    return source_stamp(value)


def stable_source_image(source):
    source = source.resolve(strict=True)
    journal = rollback_journal_stamp(source)
    with source.open('rb') as stream:
        first = os.fstat(stream.fileno())
        if not stat.S_ISREG(first.st_mode) or not 100 <= first.st_size <= MAX_DATABASE_BYTES:
            raise RuntimeError('Expected a bounded SQLite database for a live snapshot')
        image = stream.read(first.st_size + 1)
        stream.seek(0)
        # A changing file can yield a mix of old and new pages. Confirm a
        # second identical read and unchanged file and journal identities.
        if (stream.read(first.st_size + 1) != image or len(image) != first.st_size
                or source_stamp(first) != source_stamp(os.fstat(stream.fileno()))
                or source_stamp(first) != source_stamp(source.lstat())
                or rollback_journal_stamp(source) != journal):
            raise RuntimeError('The source changed during the snapshot')
    if image[:16] != b'SQLite format 3\0' or image[18:20] != b'\x01\x01':
        raise RuntimeError('A live snapshot requires rollback journal mode')
    page_size = int.from_bytes(image[16:18], 'big')
    if page_size == 1:
        page_size = 65536
    logical_size = int.from_bytes(image[28:32], 'big') * page_size
    if (not 512 <= page_size <= 65536 or page_size & (page_size - 1)
            or not page_size <= logical_size <= len(image)
            or image[24:28] != image[92:96] or len(image) % page_size
            or any(memoryview(image)[logical_size:])):
        raise RuntimeError('The source snapshot has an inconsistent SQLite header')
    return image[:logical_size]


@contextmanager
def open_source(source, snapshot):
    with closing(sqlite3.connect(':memory:') if snapshot else open_database(source)) as db:
        if snapshot:
            if not hasattr(db, 'deserialize'):
                raise RuntimeError('This SQLite build does not support in-memory snapshots')
            db.deserialize(stable_source_image(source))
        db.execute('PRAGMA query_only=ON')
        db.execute('BEGIN')
        require_autofill_schema(db)
        if snapshot and db.execute("PRAGMA integrity_check('autofill')").fetchall() != [('ok',)]:
            raise RuntimeError('The source snapshot failed the autofill integrity check')
        yield db


def require_autofill_schema(db):
    db.execute('PRAGMA trusted_schema=OFF')
    kind = db.execute("SELECT sql FROM sqlite_schema WHERE type='table' AND name='autofill'").fetchone()
    if not kind or not kind[0].upper().startswith('CREATE TABLE '):
        raise RuntimeError('Unsupported autofill schema')
    columns = db.execute('PRAGMA table_xinfo(autofill)').fetchall()
    if (tuple(column[1] for column in columns) != TABLE_COLUMNS
            or tuple(column[5] for column in columns) != (1, 2, 0, 0, 0, 0)
            or any(column[6] for column in columns)
            or db.execute("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND tbl_name='autofill'").fetchone()):
        raise RuntimeError('Unsupported autofill schema')


def eligible(row, cutoff):
    name, value, lower, created, last_used, count = row
    if not all(isinstance(item, str) and item.strip() and '\0' not in item
               and len(item.encode('utf-16-le')) <= 2048 for item in (name, value, lower)):
        return False
    words = re.findall(r'[^\W_]+', name.casefold())
    if {'otp', 'pin', 'cvv', 'cvc', 'token', 'secret', 'pwd'}.intersection(words) or CREDENTIAL_FIELD.search(''.join(words)):
        return False
    return (all(isinstance(item, int) for item in (created, last_used, count))
            and 0 < created <= last_used <= 253402300799 and last_used >= cutoff
            and 0 < count <= 2147483647)


def merge_form_history(source, destination, *, apply, now=None, snapshot_source=False):
    if source.samefile(destination):
        raise RuntimeError('Source and destination must be separate databases')
    cutoff = (int(time.time()) if now is None else now) - RETENTION_SECONDS
    summary = dict(eligible=0, added=0, kept=0, skipped=0)
    try:
        with open_source(source, snapshot_source) as origin, closing(open_database(destination, apply)) as target, target:
            target.execute('BEGIN IMMEDIATE' if apply else 'BEGIN')
            require_autofill_schema(target)
            fields = ', '.join(TABLE_COLUMNS)
            for index, row in enumerate(origin.execute(f'SELECT {fields} FROM autofill LIMIT ?', (MAX_ROWS + 1,))):
                if index == MAX_ROWS:
                    raise RuntimeError('Too many form history entries for one import')
                if not eligible(row, cutoff):
                    summary['skipped'] += 1
                    continue
                summary['eligible'] += 1
                if target.execute('SELECT 1 FROM autofill WHERE name=? AND value=?', row[:2]).fetchone():
                    summary['kept'] += 1
                    continue
                if apply:
                    target.execute(f'INSERT INTO autofill ({fields}) VALUES (?, ?, ?, ?, ?, ?)', row)
                summary['added'] += 1
    except sqlite3.Error as error:
        code = getattr(error, 'sqlite_errorcode', 0) & 0xff
        if code in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
            raise RuntimeError('Web Data is in use. Quit the source browser and TAIGA normally, then retry.') from None
        raise RuntimeError('Could not complete the form history transaction') from None
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path, help='installed signed TAIGA bundle')
    parser.add_argument('--source', required=True, type=Path, help='source Web Data file')
    parser.add_argument('--profile', choices=sorted(mac.PROFILES), default='personal')
    parser.add_argument('--apply', action='store_true', help='commit the import, otherwise preview counts')
    parser.add_argument('--stable-source-snapshot', action='store_true',
                        help='read a verified in-memory source image in rollback journal mode')
    args = parser.parse_args()
    try:
        app = mac.inspect_app(args.app)
        data = profile_root(app.bundle)
        with profile_database(data, args.profile) as destination:
            mac.require_stopped(app)
            result = merge_form_history(args.source, destination, apply=args.apply,
                                        snapshot_source=args.stable_source_snapshot)
    except (OSError, RuntimeError) as error:
        print(f'Form history import stopped: {error}', file=sys.stderr)
        return 1
    print(json.dumps({'profile': args.profile, 'applied': args.apply, **result}))
    return 0


if __name__ == '__main__':
    sys.exit(main())
