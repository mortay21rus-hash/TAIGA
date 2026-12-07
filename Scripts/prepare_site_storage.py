#!/usr/bin/env python3
"""Coordinate closed native website/session stores into one bound private result."""
import argparse
from contextlib import closing, contextmanager
from dataclasses import dataclass
import json
import math
import os
from pathlib import Path
import shutil
import sqlite3
import time
from tempfile import TemporaryDirectory

from merge_local_storage import merge as merge_local
from merge_quota_storage import merge as merge_quota, require_closed, synchronize
from merge_file_system import merge as merge_files
from merge_service_workers import merge as merge_workers
from merge_extension_storage import merge as merge_extensions
from merge_session_storage import merge as merge_session
import session_storage_package as session
import site_storage_transaction as site
import taiga_update as update
import update_platform as mac


@dataclass(frozen=True)
class Tools:
    local_storage: Path
    file_system: Path
    leveldb: Path
    session_codec: Path

    def fingerprints(self):
        result = {}
        for name, value in vars(self).items():
            path = Path(value)
            if path.is_symlink() or not path.is_file() or not os.access(path, os.X_OK):
                raise RuntimeError('Use ordinary executable native maintenance helpers')
            result[name] = {'path':str(path.resolve()), 'sha256':update.file_hash(path)}
        return result


def cookie_files(profile):
    result = {}
    for name in ('Cookies', 'Cookies-wal', 'Cookies-journal'):
        path = Path(profile) / name
        if path.exists() or path.is_symlink():
            session.require_regular_tree(path)
            if not path.is_file():
                raise RuntimeError('Expected ordinary committed cookie files')
            result[name] = update.file_hash(path)
    if 'Cookies' not in result:
        raise RuntimeError('A native cookie database is missing')
    return result


@contextmanager
def cookie_snapshot(profile):
    """Include committed WAL rows without SQLite touching original SHM bytes."""
    profile = Path(profile)
    before = cookie_files(profile)
    with TemporaryDirectory(prefix='taiga-private-cookie-snapshot-') as temporary:
        snapshot = Path(temporary)
        for name in before:
            update.copy(profile/name, snapshot/name)
        if (cookie_files(profile) != before
                or any(update.file_hash(snapshot/name) != value for name,value in before.items())):
            raise RuntimeError('The original cookie generation changed while copying it')
        yield snapshot/'Cookies'
        if cookie_files(profile) != before:
            raise RuntimeError('The original cookie generation changed during native validation')


def validate_cookie_receipt(app, source, baseline, cookie_data, profile, receipt):
    site.require_storage_owner(cookie_data, app)
    native = site.profile_directory(cookie_data, profile)
    if (not isinstance(receipt, dict) or receipt.get('version') != 1
            or receipt.get('application') != app.identity() or receipt.get('profile') != profile):
        raise RuntimeError('Cookie preparation identity/profile does not match')
    if receipt.get('sourceCookieFiles') != cookie_files(source):
        raise RuntimeError('The source cookie files changed after native preparation')
    if receipt.get('baselineCookieFiles') != cookie_files(baseline):
        raise RuntimeError('The baseline cookie files changed after native preparation')
    if receipt.get('cookieDatabaseFiles') != cookie_files(native):
        raise RuntimeError('The encrypted cookie preparation changed')
    proof = receipt.get('nativeReadback')
    fields = ('sourceCookies','baselineCookies','retainedDestinationOnly','cookies')
    if (not isinstance(proof, dict) or proof.get('verified') is not True
            or any(type(proof.get(key)) is not int or not 0 <= proof[key] <= 50000 for key in fields)
            or proof['cookies'] != proof['sourceCookies'] + proof['retainedDestinationOnly']
            or proof['retainedDestinationOnly'] > proof['baselineCookies']):
        raise RuntimeError('Incomplete native cookie readback evidence')
    when = proof.get('snapshotTimeUnix')
    if type(when) not in (int, float) or not math.isfinite(when) or not 0 < when <= time.time()+5:
        raise RuntimeError('Incomplete native cookie readback time')
    for label, root, field in (('source',source,'sourceCookies'), ('baseline',baseline,'baselineCookies')):
        with cookie_snapshot(root) as snapshot, closing(sqlite3.connect(snapshot.as_uri()+'?mode=ro', uri=True)) as db:
            db.execute('PRAGMA query_only=ON');db.execute('PRAGMA trusted_schema=OFF')
            columns = {row[1] for row in db.execute('PRAGMA table_info(cookies)')}
            if not {'is_persistent','expires_utc'} <= columns:
                raise RuntimeError('Unsupported native cookie lifetime schema')
            count = db.execute('SELECT count(*) FROM cookies WHERE is_persistent=0 OR expires_utc>?',
                               (int((when+11644473600)*1_000_000),)).fetchone()[0]
        if count != proof[field]:
            raise RuntimeError(f'Native {label} cookie count does not cover the unexpired original rows')
    site.validate_cookies(native / 'Cookies')
    with closing(sqlite3.connect((native / 'Cookies').as_uri() + '?mode=ro', uri=True)) as db:
        if db.execute('SELECT count(*) FROM cookies').fetchone()[0] != proof['cookies']:
            raise RuntimeError('The encrypted cookie row count differs from native readback')
    return proof


def source_inputs(source, source_session, favicon_cache):
    result = {}
    names = site.COMPONENTS | session.SESSION_COMPONENTS | {'Secure Preferences'}
    for name in sorted(names):
        path = source / name
        if path.exists() or path.is_symlink():
            session.require_regular_tree(path)
            result[name] = update.profile_hash(path) if path.is_dir() else update.file_hash(path)
    result['sessionFile'] = update.file_hash(source_session)
    result['cookieFiles'] = cookie_files(source)
    if favicon_cache is not None:
        path = Path(favicon_cache)
        if path.exists():
            session.require_regular_tree(path)
            result['favicons'] = update.file_hash(path)
    return result


def replace(source, destination):
    if destination.is_dir():
        shutil.rmtree(destination)
    elif destination.exists():
        destination.unlink()
    update.copy(source, destination)


def prepare(app_path, source_profile, baseline_data, cookie_data, cookie_receipt, profile,
            source_session, source_identity, tools, extension_ids, destination, favicon_cache=None):
    app = mac.inspect_app(app_path)
    session.require_session_engine(app)
    source, baseline_data, cookie_data, source_session = [Path(path).resolve(strict=True)
                                                        for path in (source_profile, baseline_data, cookie_data, source_session)]
    destination = Path(destination)
    if destination.is_symlink() or destination.exists():
        raise RuntimeError('Use a new ordinary preparation destination')
    destination = destination.resolve()
    update.private_dir(destination.parent)
    baseline = site.profile_directory(baseline_data, profile)
    if (app.bundle == 'app.taiga.browser.agent' and profile != 'agent'
            or update.paths_overlap(baseline_data, cookie_data)
            or update.paths_overlap(source, baseline)
            or any(update.paths_overlap(destination, path) for path in (source, baseline_data, cookie_data, source_session, app.path))):
        raise RuntimeError('Use separate source, baseline, cookie preparation and output paths')
    update.private_dir(cookie_data)
    receipt = session.read_json(Path(cookie_receipt), 1024 * 1024)
    helper_hashes = tools.fingerprints()
    with (update.exclusive(baseline_data / '.update.lock', create=True),
          update.exclusive(baseline_data / '.instance.lock'), update.exclusive(cookie_data / '.instance.lock')):
        mac.require_stopped(app)
        update.require_clear_marker(baseline_data)
        update.require_clear_marker(cookie_data)
        site.require_storage_owner(baseline_data, app)
        for root in (source, baseline, site.profile_directory(cookie_data, profile)):
            require_closed(root)
        cookie_proof = validate_cookie_receipt(app, source, baseline, cookie_data, profile, receipt)
        original = source_inputs(source, source_session, favicon_cache)
        baseline_hash = update.profile_hash(baseline_data, update.VOLATILE)
        with TemporaryDirectory(prefix='.taiga-store-preparation-', dir=destination.parent) as temporary:
            work = Path(temporary)
            result = work / 'result';result.mkdir(mode=0o700)
            data = result / 'data'
            update.copy_profile(baseline_data, data)
            (data / '.instance.lock').touch(mode=0o600)
            native = site.profile_directory(data, profile)
            local = merge_local(tools.local_storage, source/'Local Storage/leveldb', baseline/'Local Storage/leveldb', work/'local')
            replace(work/'local', native/'Local Storage/leveldb')
            quota = merge_quota(source, baseline, work/'quota')
            for name in ('WebStorage','IndexedDB'):
                replace(work/'quota'/name, native/name)
            filesystem = None
            if (source/'File System').exists():
                filesystem = merge_files(tools.file_system, source/'File System',
                    baseline/'File System' if (baseline/'File System').exists() else None, work/'files')
                replace(work/'files', native/'File System')
            workers = merge_workers(tools.leveldb, source, baseline, work/'quota', work/'workers')
            replace(work/'workers', native/'Service Worker')
            extensions = merge_extensions(tools.leveldb, source, baseline, work/'extensions', extension_ids)
            for name in ('Local Extension Settings','Sync Extension Settings'):
                replace(work/'extensions'/name, native/name)
            transfer = result / 'session-transfer'
            sessions = merge_session(tools.leveldb, source/'Session Storage', baseline/'Session Storage',
                source_session, source_identity, tools.session_codec, baseline/'Preferences', transfer, favicon_cache)
            # Keep baseline Session Storage/preferences in data until the existing
            # package composer joins this explicit transfer with saved tabs.
            cookie_native = site.profile_directory(cookie_data, profile)
            for suffix in ('','-wal','-shm','-journal'):
                (native / ('Cookies'+suffix)).unlink(missing_ok=True)
            with (closing(sqlite3.connect((cookie_native/'Cookies').as_uri()+'?mode=ro', uri=True)) as origin,
                  closing(sqlite3.connect(native/'Cookies')) as target):
                origin.backup(target)
            (native/'Cookies').chmod(0o600)
            site.validate_cookies(native/'Cookies')
            if (original != source_inputs(source, source_session, favicon_cache)
                    or baseline_hash != update.profile_hash(baseline_data, update.VOLATILE)
                    or helper_hashes != tools.fingerprints() or mac.inspect_app(app.path) != app):
                raise RuntimeError('An original profile, helper or application changed during preparation')
            validate_cookie_receipt(app, source, baseline, cookie_data, profile, receipt)
            record = {'version':1,'application':app.identity(),'profile':profile,'source':str(source),
                'sourceSession':str(source_session),'faviconCache':str(favicon_cache) if favicon_cache is not None else None,
                'baselineData':str(baseline_data),'baselineHash':baseline_hash,'sourceInputs':original,'helpers':helper_hashes,
                'preparedHash':update.profile_hash(data, update.VOLATILE),'sessionHash':update.profile_hash(transfer),
                'counts':{'sourceCookieCount':cookie_proof['sourceCookies'],
                          'retainedDestinationCookies':cookie_proof['retainedDestinationOnly'],
                          'sourceLocalRows':local['sourceRows'],'sourceBuckets':quota['sourceBuckets'],
                          'sourceFileSystemOrigins':filesystem['sourceOrigins'] if filesystem else 0,
                          'sourceWorkerRegistrations':workers['sourceRegistrations'],
                          'extensionStores':extensions['sourceStores'],'extensionRows':extensions['sourceRows'],
                          'importedSessionTabs':sessions['importedTabs']},'verifiedPreparation':True}
            update.write_json(result/'manifest.json', record)
            synchronize(result)
            result.rename(destination)
            update.sync_dir(destination.parent)
    return record['counts']


def package(app_path, preparation, package_path):
    app = mac.inspect_app(app_path)
    preparation = Path(preparation).resolve(strict=True)
    update.private_dir(preparation)
    record = session.read_json(preparation/'manifest.json', 1024 * 1024)
    current = update.profile_root(app.bundle)
    if (record.get('version') != 1 or record.get('application') != app.identity()
            or record.get('verifiedPreparation') is not True or record.get('baselineData') != str(current)
            or record.get('baselineHash') != update.profile_hash(current, update.VOLATILE)
            or record.get('preparedHash') != update.profile_hash(preparation/'data', update.VOLATILE)
            or record.get('sessionHash') != update.profile_hash(preparation/'session-transfer')):
        raise RuntimeError('The bound preparation or current baseline changed before packaging')
    favicon = record.get('faviconCache')
    if record.get('sourceInputs') != source_inputs(Path(record['source']), Path(record['sourceSession']), Path(favicon) if favicon else None):
        raise RuntimeError('The original source changed before packaging')
    for entry in record.get('helpers', {}).values():
        if update.file_hash(Path(entry['path'])) != entry['sha256']:
            raise RuntimeError('A native maintenance helper changed before packaging')
    return site.prepare(app.path, preparation/'data', record['profile'], package_path,
                        session_transfer=preparation/'session-transfer', expected_baseline=record['baselineHash'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='operation', required=True)
    create = commands.add_parser('prepare')
    for name in ('app','source-profile','baseline-data','cookie-data','cookie-receipt','source-session','destination'):
        create.add_argument('--'+name, type=Path, required=True)
    create.add_argument('--profile', choices=sorted(mac.PROFILES), required=True)
    create.add_argument('--source-identity', required=True)
    create.add_argument('--extension-id', action='append', required=True)
    create.add_argument('--favicon-cache', type=Path)
    for name in Tools.__annotations__:
        create.add_argument('--'+name.replace('_','-'), type=Path, required=True)
    pack = commands.add_parser('package')
    for name in ('app','preparation','package'):
        pack.add_argument('--'+name, type=Path, required=True)
    args = parser.parse_args()
    if args.operation == 'package':
        print(package(args.app,args.preparation,args.package))
    else:
        tools = Tools(**{name:getattr(args,name) for name in Tools.__annotations__})
        print(json.dumps(prepare(args.app,args.source_profile,args.baseline_data,args.cookie_data,args.cookie_receipt,
            args.profile,args.source_session,args.source_identity,tools,args.extension_id,args.destination,args.favicon_cache)))


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(str(error)) from error
