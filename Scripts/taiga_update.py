#!/usr/bin/env python3
"""Install, verify, roll back or recover a signed local TAIGA update."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import uuid

import update_platform as mac


COORDINATION = {'.instance.lock', '.update.lock'}
VOLATILE = COORDINATION | {'control.json'}


def checked_file(fd):
    value = os.fstat(fd)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or value.st_nlink != 1 or value.st_mode & 0o077):
        raise RuntimeError('Unsafe private update file')
    return value


@contextmanager
def exclusive(path, create=False):
    flags = os.O_RDWR | os.O_CLOEXEC | os.O_NOFOLLOW
    fd = os.open(path, flags | (os.O_CREAT if create else 0), 0o600)
    try:
        checked_file(fd)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError('Another browser or update process owns the profile') from error
        yield fd
    finally:
        os.close(fd)


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_json(path, value):
    with tempfile.NamedTemporaryFile(dir=path.parent, mode='w', delete=False) as stream:
        temporary = Path(stream.name)
        try:
            json.dump(value, stream, ensure_ascii=False)
            stream.flush()
            os.fsync(stream.fileno())
            os.replace(temporary, path)
            sync_dir(path.parent)
        finally:
            temporary.unlink(missing_ok=True)


def private_dir(path):
    value = path.lstat()
    if (not stat.S_ISDIR(value.st_mode) or value.st_uid != os.getuid()
            or value.st_mode & 0o077):
        raise RuntimeError('Use a private directory for update backups')


def profile_root(bundle):
    data = mac.data_directory(bundle)
    value = data.lstat()
    if not stat.S_ISDIR(value.st_mode) or value.st_uid != os.getuid() or value.st_mode & 0o022:
        raise RuntimeError('Unsafe TAIGA profile directory')
    return data


def marker_bytes(fd):
    return os.pread(fd, 128, 0)


def require_clear_marker(data):
    fd = os.open(data / '.instance.lock', os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        checked_file(fd)
        if marker_bytes(fd):
            raise RuntimeError('A previous transaction requires explicit recovery')
    finally:
        os.close(fd)


def select_storage_owner(data, bundle, digest, alternate=None):
    # Native authorization can write the candidate's service selector before
    # the app moves. Both service names are bound to verified signed binaries.
    marker = data / 'storage-version.json'
    wanted = {'service': f'TAIGA {bundle} Storage v2 {digest}'}
    fd = os.open(marker, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    with os.fdopen(fd, 'rb') as stream:
        if checked_file(stream.fileno()).st_size > 4096:
            raise RuntimeError('Invalid protected storage marker')
        value = json.loads(stream.read(4097))
    if value == wanted:
        return
    if alternate is None or value != {'service': f'TAIGA {bundle} Storage v2 {alternate}'}:
        raise RuntimeError('Protected storage belongs to a different signed app')
    write_json(marker, wanted)


def copy(source, destination):
    if destination.exists() or destination.is_symlink():
        raise RuntimeError('Update staging destination already exists')
    subprocess.run(['/bin/cp', '-cRpP', str(source), str(destination)],
                   capture_output=True, check=True, timeout=300)


def entries(directory, excluded):
    return sorted((path for path in directory.iterdir() if path.name not in excluded),
                  key=lambda path: path.name)


def copy_profile(source, destination, excluded=VOLATILE):
    destination.mkdir(mode=0o700)
    for path in entries(source, excluded):
        copy(path, destination / path.name)
    sync_dir(destination)


def file_hash(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def profile_hash(root, excluded=frozenset()):
    digest = hashlib.sha256()

    def walk(directory, ignore):
        for path in entries(directory, ignore):
            mode = path.lstat().st_mode
            if stat.S_ISDIR(mode):
                value = None
            elif stat.S_ISLNK(mode):
                value = os.readlink(path)
            elif stat.S_ISREG(mode):
                value = file_hash(path)
            else:
                raise RuntimeError('Unsupported file in the cold profile backup')
            digest.update(json.dumps([str(path.relative_to(root)), mode, value]).encode())
            if stat.S_ISDIR(mode):
                walk(path, frozenset())

    walk(root, excluded)
    return digest.hexdigest()


def require_app(path, bundle, identity):
    app = mac.inspect_app(path)
    if app.bundle != bundle or app.identity() != identity:
        raise RuntimeError('Signed app identity does not match the transaction')
    return app


def paths_overlap(first, second):
    return first.is_relative_to(second) or second.is_relative_to(first)


class Transaction:
    def __init__(self, journal, record):
        self.journal = journal
        self.record = record
        self.app = Path(record['app'])
        self.bundle = record['bundle']
        self.data = profile_root(self.bundle)
        self.folder = journal.parent
        self.stage = self.app.parent / ('.taiga-update-' + record['id'])
        self.marker = (record['id'] + '\n').encode()

    @classmethod
    def create(cls, current, target, backups):
        data = profile_root(current.bundle)
        root = Path(backups or data.with_name(data.name + ' Update Backups')).expanduser()
        if root.is_symlink():
            raise RuntimeError('Unsafe update backup path')
        root = root.resolve()
        for path in (current.path, target.path, data):
            if root == path or root.is_relative_to(path):
                raise RuntimeError('Backup path overlaps an app or live profile')
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        private_dir(root)
        identifier = uuid.uuid4().hex
        folder = root / identifier
        folder.mkdir(mode=0o700)
        sync_dir(root)
        record = {'version': 1, 'id': identifier, 'app': str(current.path),
                  'bundle': current.bundle, 'before': current.identity(), 'after': target.identity()}
        transaction = cls(folder / 'journal.json', record)
        transaction.checkpoint('preparing')
        print(f'Journal: {transaction.journal}', file=sys.stderr, flush=True)
        transaction.stage.mkdir(mode=0o700)
        sync_dir(transaction.stage.parent)
        return transaction

    @classmethod
    def load(cls, journal):
        path = Path(journal).expanduser()
        if path.name != 'journal.json' or path.parent.is_symlink():
            raise RuntimeError('Invalid update journal path')
        path = path.parent.resolve(strict=True) / path.name
        private_dir(path.parent)
        private_dir(path.parent.parent)
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
        with os.fdopen(fd) as stream:
            checked_file(stream.fileno())
            record = json.load(stream)
        identifier = record['id']
        app = Path(record['app'])
        if (record.get('version') != 1 or record.get('bundle') not in mac.BUNDLES
                or not re.fullmatch(r'[a-f0-9]{32}', identifier) or identifier != path.parent.name
                or not app.is_absolute() or app.resolve() != app or app.suffix != '.app'):
            raise RuntimeError('Invalid update journal identity')
        return cls(path, record)

    def checkpoint(self, phase):
        self.record['phase'] = phase
        write_json(self.journal, self.record)

    def snapshot(self, current, live):
        backup = self.folder / 'profile'
        copy_profile(self.data, backup)
        digest = profile_hash(backup)
        if digest != profile_hash(self.data, VOLATILE):
            raise RuntimeError('Cold profile backup does not match the source')
        defaults = self.folder / 'defaults.plist'
        mac.export_defaults(self.bundle, defaults)
        defaults.chmod(0o600)
        copy(current.path, self.folder / 'previous.app')
        require_app(self.folder / 'previous.app', self.bundle, self.record['before'])
        state = mac.cold_state(backup, defaults, live, self.bundle)
        write_json(self.folder / 'before-state.json', state)
        self.record['backup'] = {'profile': digest, 'defaults': file_hash(defaults),
                                 'state': file_hash(self.folder / 'before-state.json')}
        return state

    def validate_backup(self):
        proof = self.record['backup']
        profile = self.folder / 'profile'
        private_dir(profile)
        if (profile_hash(profile) != proof['profile']
                or file_hash(self.folder / 'defaults.plist') != proof['defaults']
                or file_hash(self.folder / 'before-state.json') != proof['state']):
            raise RuntimeError('Cold update backup failed integrity verification')
        return require_app(self.folder / 'previous.app', self.bundle, self.record['before'])

    def begin(self, fd, expected):
        value = checked_file(fd)
        if marker_bytes(fd):
            raise RuntimeError('The profile has an unfinished transaction')
        write_json(self.folder / 'expected.json', expected)
        self.record['expectedDigest'] = file_hash(self.folder / 'expected.json')
        self.record['lock'] = [value.st_dev, value.st_ino]
        self.checkpoint('prepared')
        if os.pwrite(fd, self.marker, 0) != len(self.marker):
            raise RuntimeError('Incomplete update marker write')
        os.fsync(fd)

    def finish(self, fd, phase):
        if marker_bytes(fd) != self.marker:
            raise RuntimeError('The transaction marker changed')
        sync_dir(self.app.parent)
        sync_dir(self.data)
        self.checkpoint(phase)
        os.ftruncate(fd, 0)
        os.fsync(fd)


def swap_app(destination, incoming, displaced):
    if destination.exists():
        destination.rename(displaced)
        sync_dir(displaced.parent)
        sync_dir(destination.parent)
    try:
        incoming.rename(destination)
    except OSError:
        if displaced.exists() and not destination.exists():
            displaced.rename(destination)
        raise
    sync_dir(incoming.parent)
    sync_dir(destination.parent)


def prepare_profile(transaction, source, digest):
    root = Path(tempfile.mkdtemp(prefix='.taiga-profile-' + transaction.record['id'] + '-',
                                 dir=transaction.data.parent))
    copy_profile(source, root / 'incoming', frozenset())
    if profile_hash(root / 'incoming') != digest:
        raise RuntimeError('Staged profile backup does not match its source')
    (root / 'displaced').mkdir(mode=0o700)
    transaction.record.setdefault('retainedProfiles', []).append(str(root))
    sync_dir(root)
    sync_dir(root.parent)
    return root


def restore_profile(transaction, prepared, defaults):
    transaction.checkpoint('restoring_profile')
    displaced = prepared / 'displaced'
    incoming = prepared / 'incoming'
    for path in entries(transaction.data, COORDINATION):
        path.rename(displaced / path.name)
    sync_dir(displaced)
    for path in entries(incoming, frozenset()):
        path.rename(transaction.data / path.name)
    sync_dir(incoming)
    sync_dir(transaction.data)
    mac.import_defaults(transaction.bundle, defaults)


def run_update(current, target, backups, timeout, prior=None):
    if current.bundle != target.bundle:
        raise RuntimeError('Candidate bundle identity differs from the installed app')
    if current.path == target.path or current.digest == target.digest:
        raise RuntimeError('Select a different signed candidate')
    if prior is None:
        if current.engine.get('verified') is True and target.engine.get('verified') is not True:
            raise RuntimeError('Candidate would replace a verified engine with an unverified engine')
        old_version = tuple(map(int, current.engine['chromiumVersion'].split('.')))
        new_version = tuple(map(int, target.engine['chromiumVersion'].split('.')))
        features = current.engine['features']
        if (target.build <= current.build or new_version < old_version
                or (current.engine['proprietaryCodecs'] and not target.engine['proprietaryCodecs'])
                or any(value and not target.engine['features'].get(key) for key, value in features.items())):
            raise RuntimeError('Candidate is older or loses a signed engine capability')
    data = profile_root(current.bundle)
    if (paths_overlap(current.path, data) or paths_overlap(target.path, data)
            or paths_overlap(current.path, target.path)):
        raise RuntimeError('Installed app, candidate and profile paths must not overlap')
    with exclusive(data / '.update.lock', create=True):
        require_clear_marker(data)
        require_app(current.path, current.bundle, current.identity())
        owner = mac.running_owner(current, data, allow_cold=prior is not None)
        if prior is not None:
            prior.validate_backup()
        select_storage_owner(data, current.bundle, current.digest)
        txn = Transaction.create(current, target, backups)
        incoming = txn.stage / 'incoming.app'
        copy(target.path, incoming)
        require_app(incoming, txn.bundle, txn.record['after'])
        sync_dir(txn.stage)
        txn.checkpoint('staged')
        try:
            live = mac.stop_owner(owner, incoming, timeout)
        except mac.UpdateDeferred:
            txn.record['stageRemoved'] = prune_deferred_stage(txn, target.path)
            txn.checkpoint('deferred')
            raise
        finally:
            select_storage_owner(data, txn.bundle, current.digest, target.digest)
        with exclusive(data / '.instance.lock') as fd:
            mac.require_stopped(current)
            require_app(current.path, txn.bundle, txn.record['before'])
            require_app(incoming, txn.bundle, txn.record['after'])
            prepared = prepare_profile(txn, prior.folder / 'profile', prior.record['backup']['profile']) if prior else None
            before_state = txn.snapshot(current, live)
            expected = before_state if prior is None else json.loads((prior.folder / 'before-state.json').read_text())
            txn.begin(fd, expected)
            try:
                swap_app(txn.app, incoming, txn.stage / 'displaced.app')
            except OSError:
                # A restored bundle plus an untouched profile is safe to reopen.
                require_app(txn.app, txn.bundle, txn.record['before'])
                txn.finish(fd, 'aborted')
                raise
            if prepared is not None:
                restore_profile(txn, prepared, prior.folder / 'defaults.plist')
            require_app(txn.app, txn.bundle, txn.record['after'])
            select_storage_owner(data, txn.bundle, target.digest, current.digest)
            txn.finish(fd, 'installed')
    return txn.journal


def install(app, candidate, backups=None, quit_timeout=30):
    return run_update(mac.inspect_app(app), mac.inspect_app(candidate), backups, quit_timeout)


def rollback(journal, quit_timeout=30):
    prior = Transaction.load(journal)
    if prior.record['phase'] not in ('installed', 'verified'):
        raise RuntimeError('Only a completed installation can be rolled back')
    current = require_app(prior.app, prior.bundle, prior.record['after'])
    previous = prior.validate_backup()
    return run_update(current, previous, prior.folder.parent, quit_timeout, prior)


def recover(journal):
    txn = Transaction.load(journal)
    with exclusive(txn.data / '.update.lock'), exclusive(txn.data / '.instance.lock') as fd:
        value = checked_file(fd)
        if marker_bytes(fd) != txn.marker or txn.record.get('lock') != [value.st_dev, value.st_ino]:
            raise RuntimeError('Journal does not match the outstanding profile marker')
        previous = txn.validate_backup()
        private_dir(txn.stage)
        if txn.app.exists() or txn.app.is_symlink():
            current = mac.inspect_app(txn.app)
            if current.bundle != txn.bundle or current.identity() not in (txn.record['before'], txn.record['after']):
                raise RuntimeError('Installed bundle does not belong to the interrupted transaction')
            mac.require_stopped(current)
        stage = Path(tempfile.mkdtemp(prefix='recover-', dir=txn.stage))
        incoming = stage / 'incoming.app'
        copy(previous.path, incoming)
        require_app(incoming, txn.bundle, txn.record['before'])
        prepared = prepare_profile(txn, txn.folder / 'profile', txn.record['backup']['profile'])
        txn.checkpoint('recovering')
        swap_app(txn.app, incoming, stage / 'displaced.app')
        restore_profile(txn, prepared, txn.folder / 'defaults.plist')
        require_app(txn.app, txn.bundle, txn.record['before'])
        select_storage_owner(txn.data, txn.bundle, previous.digest, txn.record['after']['digest'])
        txn.finish(fd, 'recovered')
    return txn.journal


def navigated_tabs_proof(expected, actual, control):
    """Keep strict identity/order/pins; prove old URLs in native history.

    Used only with explicit --allow-navigation. Never revisits a page or changes
    playback merely to recreate a launch-time checkpoint.
    """
    if not isinstance(expected,list) or not isinstance(actual,list) or len(expected)!=len(actual):
        return None
    if any({k:v for k,v in old.items() if k!='url'} !=
           {k:v for k,v in new.items() if k!='url'} for old,new in zip(expected,actual)):
        return None
    changed=[]
    for old,new in zip(expected,actual):
        if old.get('url')==new.get('url'):
            continue
        if not all(isinstance(x.get('url'),str) for x in (old,new)):
            return None
        try:
            history=control.command('cdp',{'tab':new['id'],'method':'Page.getNavigationHistory'})
            entries=history['entries'];index=history['currentIndex']
            if (type(index) is not int or not 0<=index<len(entries)
                    or entries[index].get('url')!=new['url']
                    or not any(e.get('url')==old['url'] for e in entries)):
                return None
        except (RuntimeError,OSError,KeyError,TypeError,ValueError):
            return None
        changed.append(new['id'])
    return changed


def prune_stopped_app_copy(txn, name, identity, retained):
    """Remove a staging directory containing only a stopped, verified duplicate."""
    if not txn.stage.exists():
        return False
    try:
        private_dir(txn.stage)
        if {path.name for path in txn.stage.iterdir()} != {name}:
            return False
        staged = txn.stage / name
        if staged.is_symlink():
            return False
        require_app(retained, txn.bundle, identity)
        duplicate = require_app(staged, txn.bundle, identity)
        mac.require_stopped(duplicate)
        if mac.lsof_pids('+D', str(txn.stage), '-Fp'):
            return False
        shutil.rmtree(txn.stage)
        sync_dir(txn.stage.parent)
        return True
    except (OSError, RuntimeError):
        return False


def prune_deferred_stage(txn, candidate):
    if txn.record['phase'] != 'staged':
        return False
    try:
        require_clear_marker(txn.data)
        require_app(txn.app, txn.bundle, txn.record['before'])
    except (OSError, RuntimeError):
        return False
    return prune_stopped_app_copy(txn, 'incoming.app', txn.record['after'], candidate)


def prune_verified_stage(txn):
    if txn.record['phase'] != 'verified':
        return False
    return prune_stopped_app_copy(txn, 'displaced.app', txn.record['before'], txn.folder / 'previous.app')


def added_settings_defaults(before, after):
    """Accept only known additive feature defaults; every prior choice stays exact."""
    legacy = {'sidebar', 'theme', 'wallpaper', 'shade', 'showBookmarks', 'sleepMinutes', 'autoTranslate'}
    first = {'restoreSession': True, 'homePage': 'https://ya.ru/',
             'showHomeButton': False, 'searchEngine': 'yandex'}
    if not isinstance(before, dict) or not isinstance(after, dict):
        return None
    additions = [
        first, {'localSuggestions': True}, {'tabWrapMode': 'expand', 'blurPanels': False},
        {'clock': {'font': 'system', 'weight': 'thin', 'width': 100, 'transparency': 0, 'glass': 50}},
        {'startPageFrost': 35, 'clockUsesPageFrost': True, 'wallpaperPreset': 'automatic', 'wallpaperSeason': 'automatic'},
    ]
    keys = legacy.copy()
    for fields in additions:
        if keys == before.keys():
            break
        keys.update(fields)
    else:
        return None
    defaults = {}
    for fields in additions:
        if fields.keys() <= keys:
            continue
        defaults.update(fields)
        if keys | defaults.keys() == after.keys():
            expected = before | defaults
            # Comparing encoded values also distinguishes nested booleans from integers.
            if json.dumps(expected, sort_keys=True) == json.dumps(after, sort_keys=True):
                return sorted(defaults)
            break
    return None


def verify(journal, allow_navigation=False):
    txn = Transaction.load(journal)
    with exclusive(txn.data / '.update.lock'):
        require_clear_marker(txn.data)
        phase = txn.record['phase']
        if phase not in ('installed', 'verified', 'recovered', 'recovered_verified'):
            raise RuntimeError('Update has not reached a launchable phase')
        recovered = phase.startswith('recovered')
        expected_file = txn.folder / ('before-state.json' if recovered else 'expected.json')
        digest = txn.record['backup']['state'] if recovered else txn.record['expectedDigest']
        if file_hash(expected_file) != digest:
            raise RuntimeError('Expected state failed integrity verification')
        app = require_app(txn.app, txn.bundle, txn.record['before' if recovered else 'after'])
        owner = mac.running_owner(app, txn.data)
        actual = mac.live_state(owner, include_tabs=True)
        expected = json.loads(expected_file.read_text())
        if 'addressShortcuts' in expected:
            actual['addressShortcuts'] = mac.address_shortcut_state(txn.data)
        if 'bookmarkFavicons' in expected:
            actual['bookmarkFavicons'] = mac.bookmark_favicon_state(txn.data)
        if 'downloads' in expected:
            _, actual['downloads'] = mac.download_snapshot(owner.control.command('downloads', {}))
            if owner.status()['profile'] != actual['profile']:
                raise RuntimeError('The active profile changed while verifying downloads')
        changed = sorted(key for key, value in expected.items() if actual.get(key) != value)
        settings_defaults = None
        if 'settings' in changed:
            settings_defaults = added_settings_defaults(expected['settings'], actual.get('settings'))
            if settings_defaults is not None:
                changed.remove('settings')
        navigated = []
        if allow_navigation and 'tabs' in changed:
            proof = navigated_tabs_proof(expected['tabs'], actual['tabs'], owner.control)
            if proof is not None:
                navigated = proof
                changed.remove('tabs')
                if owner.status()['profile'] != actual['profile']:
                    raise RuntimeError('The active profile changed during native navigation proof')
        if changed:
            raise RuntimeError('Runtime checkpoint differs in: ' + ', '.join(changed))
        txn.checkpoint('recovered_verified' if recovered else 'verified')
        prune_verified_stage(txn)
        receipt = {'build': app.build, 'profile': actual['profile'], 'tabs': len(actual['tabs']),
                   'extensions': len(actual['extensions']), 'phase': txn.record['phase']}
        if settings_defaults is not None:
            receipt['addedSettingsDefaults'] = settings_defaults
        if navigated:
            receipt['navigatedTabs'] = navigated
            receipt['originalURLsRetainedInNativeHistory'] = True
        if 'downloads' in expected:
            receipt['downloads'] = actual['downloads']['count']
        return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    install_args = sub.add_parser('install')
    install_args.add_argument('--app', type=Path, required=True)
    install_args.add_argument('--candidate', type=Path, required=True)
    install_args.add_argument('--backups', type=Path)
    engine_args = sub.add_parser('check-engine', help='Compare signed apps with the official Mac Extended release')
    engine_args.add_argument('--app', type=Path, action='append', required=True,
                             help='Installed app to check. Repeat to check both profiles.')
    engine_args.add_argument('--write-candidate-pin', type=Path,
                             help='Write a new same-branch source pin when one is available.')
    for command in ('verify', 'rollback', 'recover'):
        args = sub.add_parser(command)
        args.add_argument('--journal', type=Path, required=True)
        if command == 'verify':
            args.add_argument('--allow-navigation', action='store_true', help='Prove continued navigation using native history; keep other fields exact')
        if command == 'rollback':
            args.add_argument('--quit-timeout', type=float, default=30)
    install_args.add_argument('--quit-timeout', type=float, default=30)
    args = parser.parse_args()
    timeout = getattr(args, 'quit_timeout', 30)
    if not 1 <= timeout <= 300:
        parser.error('--quit-timeout must be between 1 and 300 seconds')
    try:
        if args.command == 'install':
            result = install(args.app, args.candidate, args.backups, timeout)
        elif args.command == 'rollback':
            result = rollback(args.journal, timeout)
        elif args.command == 'recover':
            result = recover(args.journal)
        elif args.command == 'check-engine':
            from engine_release import check_engine_release
            report = check_engine_release(args.app)
            if args.write_candidate_pin is not None and report['candidatePin'] is not None:
                with args.write_candidate_pin.open('x', encoding='utf-8') as stream:
                    json.dump(report['candidatePin'], stream, indent=2)
                    stream.write('\n')
                report['candidatePinFile'] = str(args.write_candidate_pin)
            print(json.dumps(report))
            return 0
        else:
            print(json.dumps(verify(args.journal, args.allow_navigation)))
            return 0
        print(json.dumps({'journal': str(result), 'phase': 'waiting_for_launch'}))
        return 0
    except KeyboardInterrupt:
        print('Update interrupted. The journal records the recovery state.', file=sys.stderr)
        return 130
    except mac.UpdateDeferred as error:
        print(f'Update deferred: {error}', file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as error:
        print(f'Update stopped: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
