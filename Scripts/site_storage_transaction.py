#!/usr/bin/env python3
"""Install prepared website storage into a stopped TAIGA profile with recovery."""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import sys

import taiga_update as update
import update_platform as mac
import session_storage_package as session
from session_storage_package import require_regular_tree


COMPONENTS = frozenset(('Cookies', 'IndexedDB', 'Local Storage', 'WebStorage', 'File System', 'Service Worker',
                        'Local Extension Settings', 'Sync Extension Settings'))


def profile_directory(data, profile):
    if profile not in mac.PROFILES:
        raise RuntimeError('Unknown TAIGA profile')
    engine = data / 'Chromium'
    folder = engine / ('Default' if profile == 'personal' else profile)
    if engine.is_symlink() or folder.is_symlink() or not folder.is_dir():
        raise RuntimeError('Expected an initialized, ordinary profile directory')
    return folder


def private_json(path):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)) as stream:
        if update.checked_file(stream.fileno()).st_size > 1024 * 1024:
            raise RuntimeError('Storage manifest exceeds the size limit')
        return json.load(stream)


def require_storage_owner(data, app):
    marker = private_json(data / 'storage-version.json')
    if marker != {'service': f'TAIGA {app.bundle} Storage v2 {app.digest}'}:
        raise RuntimeError('Prepared storage belongs to a different signed application')


def validate_cookies(path):
    with closing(sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)) as db:
        db.execute('PRAGMA trusted_schema=OFF')
        db.execute('PRAGMA query_only=ON')
        if db.execute('PRAGMA quick_check').fetchone() != ('ok',):
            raise RuntimeError('Prepared cookie database is damaged')
        if db.execute('SELECT count(*) FROM cookies WHERE length(value)>0 OR length(encrypted_value)=0').fetchone()[0]:
            raise RuntimeError('Prepared cookies must use the native encrypted store')


def prepare(app_path, prepared_data, profile, package_path, session_transfer=None, expected_baseline=None):
    app = mac.inspect_app(app_path)
    if app.bundle == 'app.taiga.browser.agent' and profile != 'agent':
        raise RuntimeError('TAIGA Agent only supports its agent profile')
    data = update.profile_root(app.bundle)
    prepared_data = Path(prepared_data).expanduser().resolve(strict=True)
    package = Path(package_path).expanduser().resolve()
    if any(update.paths_overlap(package, path) for path in (data, prepared_data, app.path)):
        raise RuntimeError('Storage package overlaps a profile or application')
    if update.paths_overlap(data, prepared_data) or update.paths_overlap(app.path, prepared_data):
        raise RuntimeError('Use a separate prepared profile')
    update.private_dir(prepared_data)
    with (update.exclusive(data / '.update.lock', create=True),
          update.exclusive(data / '.instance.lock'), update.exclusive(prepared_data / '.instance.lock')):
        update.require_clear_marker(data)
        update.require_clear_marker(prepared_data)
        mac.require_stopped(app)
        require_storage_owner(data, app)
        require_storage_owner(prepared_data, app)
        live_native = profile_directory(data, profile)
        source = profile_directory(prepared_data, profile)
        baseline = update.profile_hash(data, update.VOLATILE)
        if expected_baseline is not None and baseline != expected_baseline:
            raise RuntimeError('The bound preparation baseline changed before packaging')
        session_spec = None
        if session_transfer is not None:
            session_transfer = Path(session_transfer).expanduser().resolve(strict=True)
            if any(update.paths_overlap(session_transfer, p) for p in (data, prepared_data, app.path, package)):
                raise RuntimeError('Session transfer overlaps a profile, package or application')
            session_spec = session.prepare_session(session_transfer, live_native, source, data, profile, app)
        names = sorted(path.name for path in source.iterdir() if path.name in COMPONENTS)
        if session_spec is not None:
            names = sorted(set(names) | session.SESSION_COMPONENTS)
        if 'Cookies' not in names:
            raise RuntimeError('Prepared website storage requires Cookies')
        for name in names:
            require_regular_tree(source / name)
        validate_cookies(source / 'Cookies')
        before = {name: update.profile_hash(source / name) if (source / name).is_dir()
                  else update.file_hash(source / name) for name in names}
        package.mkdir(mode=0o700)
        destination = package / 'data'
        destination.mkdir(mode=0o700)
        for name in names:
            if session_spec is not None and name in session.SESSION_COMPONENTS:
                continue
            if name == 'Cookies':
                # SQLite's snapshot includes committed WAL rows. The package
                # contains one complete database independent of sidecar files.
                with (closing(sqlite3.connect((source / name).as_uri() + '?mode=ro', uri=True)) as origin,
                      closing(sqlite3.connect(destination / name)) as target):
                    origin.backup(target)
                (destination / name).chmod(0o600)
            else:
                update.copy(source / name, destination / name)
        session_record = session.copy_to_package(session_spec, package, destination) if session_spec is not None else None
        validate_cookies(destination / 'Cookies')
        after = {name: update.profile_hash(source / name) if (source / name).is_dir()
                 else update.file_hash(source / name) for name in names}
        if before != after or baseline != update.profile_hash(data, update.VOLATILE):
            raise RuntimeError('A profile changed during storage preparation')
        manifest = {
            'version': 1, 'application': app.identity(), 'bundle': app.bundle, 'profile': profile,
            'baseline': baseline, 'components': names, 'dataHash': update.profile_hash(destination),
        }
        if session_record is not None:
            manifest['session'] = session_record
            session.validate_payload(package / 'root-data', destination, session_record, profile, app)
        update.write_json(package / 'manifest.json', manifest)
        update.sync_dir(package)
    return package


def read_package(package, app):
    package = Path(package).expanduser().resolve(strict=True)
    update.private_dir(package)
    record = private_json(package / 'manifest.json')
    if not isinstance(record, dict):
        raise RuntimeError('Invalid storage manifest')
    names = record.get('components')
    if (type(record.get('version')) is not int or record['version'] != 1 or record.get('bundle') != app.bundle
            or record.get('application') != app.identity() or not isinstance(record.get('profile'), str)
            or record['profile'] not in mac.PROFILES or not isinstance(record.get('baseline'), str)
            or (app.bundle == 'app.taiga.browser.agent' and record['profile'] != 'agent')
            or not re.fullmatch(r'[a-f0-9]{64}', record['baseline'])
            or not isinstance(names, list) or not all(isinstance(name, str) for name in names)
            or names != sorted(set(names)) or 'Cookies' not in names or not set(names) <= COMPONENTS | session.SESSION_COMPONENTS):
        raise RuntimeError('Storage package identity or component list is invalid')
    source = package / 'data'
    require_regular_tree(source)
    if sorted(path.name for path in source.iterdir()) != names or update.profile_hash(source) != record.get('dataHash'):
        raise RuntimeError('Storage package failed integrity verification')
    validate_cookies(source / 'Cookies')
    if record.get('session') is not None:
        if not session.SESSION_COMPONENTS <= set(names):
            raise RuntimeError('Session package is missing its native components')
        session.validate_payload(package / 'root-data', source, record['session'], record['profile'], app)
    elif set(names) & session.SESSION_COMPONENTS or (package / 'root-data').exists():
        raise RuntimeError('Native session components require matching root session metadata')
    return package, record


def install(app_path, package_path, backups=None):
    app = mac.inspect_app(app_path)
    data = update.profile_root(app.bundle)
    package, record = read_package(package_path, app)
    if any(update.paths_overlap(package, path) for path in (data, app.path)):
        raise RuntimeError('Storage package overlaps a profile or application')
    with update.exclusive(data / '.update.lock', create=True), update.exclusive(data / '.instance.lock') as fd:
        update.require_clear_marker(data)
        mac.require_stopped(app)
        require_storage_owner(data, app)
        profile_directory(data, record['profile'])
        if update.profile_hash(data, update.VOLATILE) != record['baseline']:
            raise RuntimeError('The destination profile changed after storage preparation')
        transaction = update.Transaction.create(app, app, backups)
        transaction.record['operation'] = 'site_storage'
        transaction.record['profile'] = record['profile']
        expected = transaction.snapshot(app, {})
        if transaction.record['backup']['profile'] != record['baseline']:
            raise RuntimeError('The destination profile changed during its backup')
        prepared = update.prepare_profile(transaction, transaction.folder / 'profile', record['baseline'])
        incoming = profile_directory(prepared / 'incoming', record['profile'])
        # Copy the validated package into transaction-owned staging before the
        # durable marker allows any part of the live profile to be moved.
        update.copy(package / 'data', transaction.stage / 'site-data')
        staged = transaction.stage / 'site-data'
        require_regular_tree(staged)
        if update.profile_hash(staged) != record['dataHash']:
            raise RuntimeError('Storage package changed while being staged')
        for name in record['components']:
            destination = incoming / name
            if destination.is_symlink():
                raise RuntimeError('Unexpected symbolic link in destination storage')
            if destination.is_dir():
                shutil.rmtree(destination)
            elif destination.exists():
                destination.unlink()
            update.copy(staged / name, destination)
        if record.get('session') is not None:
            update.copy(package / 'root-data', transaction.stage / 'site-root-data')
            session.validate_payload(transaction.stage / 'site-root-data', staged, record['session'], record['profile'], app)
            update.write_json(prepared / 'incoming' / record['session']['file'],
                              session.read_json(transaction.stage / 'site-root-data' / record['session']['file'], 20 * 1024 * 1024))
            expected = mac.cold_state(prepared / 'incoming', transaction.folder / 'defaults.plist', {}, app.bundle)
        # A copied main database must not be paired with the old WAL/journal.
        for suffix in ('-wal', '-shm', '-journal'):
            (incoming / ('Cookies' + suffix)).unlink(missing_ok=True)
        update.require_app(app.path, app.bundle, app.identity())
        if update.profile_hash(data, update.VOLATILE) != record['baseline']:
            raise RuntimeError('The destination profile changed before installation')
        transaction.begin(fd, expected)
        update.restore_profile(transaction, prepared, transaction.folder / 'defaults.plist')
        transaction.finish(fd, 'installed')
    return transaction.journal


def rollback(journal_path, backups=None):
    prior = update.Transaction.load(journal_path)
    if prior.record.get('operation') != 'site_storage' or prior.record['phase'] not in ('installed', 'verified'):
        raise RuntimeError('Expected a completed website storage transaction')
    app = update.require_app(prior.app, prior.bundle, prior.record['after'])
    data = update.profile_root(app.bundle)
    with update.exclusive(data / '.update.lock', create=True), update.exclusive(data / '.instance.lock') as fd:
        update.require_clear_marker(data)
        mac.require_stopped(app)
        prior.validate_backup()
        transaction = update.Transaction.create(app, app, backups or prior.folder.parent)
        transaction.record['operation'] = 'site_storage'
        transaction.record['restores'] = str(prior.journal)
        transaction.snapshot(app, {})
        prepared = update.prepare_profile(transaction, prior.folder / 'profile', prior.record['backup']['profile'])
        expected = private_json(prior.folder / 'before-state.json')
        transaction.begin(fd, expected)
        update.restore_profile(transaction, prepared, prior.folder / 'defaults.plist')
        transaction.finish(fd, 'installed')
    return transaction.journal


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='operation', required=True)
    prepare_command = commands.add_parser('prepare', help='Package already merged stores from a stopped native profile')
    prepare_command.add_argument('--app', type=Path, required=True)
    prepare_command.add_argument('--prepared-data', type=Path, required=True)
    prepare_command.add_argument('--profile', choices=sorted(mac.PROFILES), required=True)
    prepare_command.add_argument('--package', type=Path, required=True)
    prepare_command.add_argument('--session-transfer', type=Path)
    install_command = commands.add_parser('install', help='Install against the exact cold destination checkpoint')
    install_command.add_argument('--app', type=Path, required=True)
    install_command.add_argument('--package', type=Path, required=True)
    restore_command = commands.add_parser('rollback', help='Restore the retained profile and keep the current generation')
    restore_command.add_argument('journal', type=Path)
    for command in (install_command, restore_command):
        command.add_argument('--backups', type=Path)
    arguments = parser.parse_args()
    if arguments.operation == 'prepare':
        result = prepare(arguments.app, arguments.prepared_data, arguments.profile, arguments.package, arguments.session_transfer)
    elif arguments.operation == 'install':
        result = install(arguments.app, arguments.package, arguments.backups)
    else:
        result = rollback(arguments.journal, arguments.backups)
    print(result)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, sqlite3.Error) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
