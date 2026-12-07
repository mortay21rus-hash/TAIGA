"""macOS app identity, normal native shutdown and update verification."""
from dataclasses import dataclass
from hashlib import sha256
from http.client import HTTPException
import json
from pathlib import Path
import plistlib
import re
import subprocess
import time

from check_build_output import APP_FOLDERS as BUNDLES, code_hash
from taiga_mcp import LocalControl


PROFILES = {'personal', 'work', 'agent'}
TAB_FIELDS = ('id', 'url', 'pinned')
TILE_FIELDS = ('id', 'title', 'url', 'pinned', 'hasFavicon')
NATIVE_UNSAVED_WARNING_BUILD = 466


class UpdateDeferred(RuntimeError):
    """A normal quit could not finish before the installation."""


@dataclass(frozen=True)
class App:
    path: Path
    bundle: str
    build: int
    digest: str
    engine: dict

    @property
    def executable(self):
        return self.path / 'Contents/MacOS/TAIGA'

    def identity(self):
        return {'build': self.build, 'digest': self.digest, 'engine': self.engine}


def inspect_app(path):
    path = Path(path).expanduser()
    if path.is_symlink() or path.suffix != '.app':
        raise RuntimeError('Expected an ordinary TAIGA app bundle')
    path = path.resolve(strict=True)
    signature = subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(path)],
                               capture_output=True, timeout=45)
    if signature.returncode:
        raise RuntimeError('TAIGA app signature verification failed')
    info = plistlib.loads((path / 'Contents/Info.plist').read_bytes())
    bundle = info.get('CFBundleIdentifier')
    if bundle not in BUNDLES or info.get('CFBundleExecutable') != 'TAIGA':
        raise RuntimeError('Unsupported TAIGA bundle identity')
    if bundle == 'app.taiga.browser.agent' and info.get('TAIGASupportFolder') != BUNDLES[bundle]:
        raise RuntimeError('TAIGA Agent requires its own storage directory')
    for key in ('TAIGAStorageTransferVersion', 'TAIGAProfileLockVersion'):
        if type(info.get(key)) is not int or info[key] != 1:
            raise RuntimeError('Bundle lacks the coordinated update protocol')
    build = info.get('CFBundleVersion')
    digest = code_hash(path)
    engine = json.loads((path / 'Contents/Resources/engine.json').read_text())
    if not isinstance(engine, dict):
        raise RuntimeError('Invalid signed engine metadata')
    features = engine.get('features')
    version = engine.get('chromiumVersion')
    checksum = engine.get('frameworkSHA256')
    if (not digest or not isinstance(build, str) or not re.fullmatch(r'[1-9][0-9]*', build)
            or not isinstance(version, str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){3}', version)
            or not isinstance(checksum, str) or not re.fullmatch(r'[a-f0-9]{64}', checksum)
            or not isinstance(features, dict) or any(type(value) is not bool for value in features.values())
            or type(engine.get('proprietaryCodecs')) is not bool
            or ('verified' in engine and type(engine['verified']) is not bool)):
        raise RuntimeError('Invalid signed build or engine metadata')
    return App(path, bundle, int(build), digest, engine)


def data_directory(bundle):
    path = Path.home() / 'Library/Application Support' / BUNDLES[bundle]
    if path.is_symlink() or not path.is_dir():
        raise RuntimeError('Expected a standard TAIGA profile directory')
    return path.resolve(strict=True)


def process_stamp(pid):
    result = subprocess.run(['/bin/ps', '-p', str(pid), '-o', 'lstart=,comm='],
                            capture_output=True, text=True, timeout=5)
    return result.stdout.strip() if result.returncode == 0 else ''


def lsof_pids(*arguments):
    result = subprocess.run(['/usr/sbin/lsof', '-nP', *arguments], capture_output=True, text=True, timeout=10)
    if result.returncode not in (0, 1) or result.stderr.strip():
        raise RuntimeError('Could not determine the native process owner')
    return {int(line[1:]) for line in result.stdout.splitlines() if re.fullmatch(r'p[0-9]+', line)}


def executable_owners(app):
    if not app.executable.exists():
        return {}
    owners = {}
    for pid in lsof_pids('-Fp', str(app.executable)):
        stamp = process_stamp(pid)
        if stamp.endswith(' ' + str(app.executable)):
            owners[pid] = stamp
    return owners


def require_stopped(app):
    if executable_owners(app):
        raise RuntimeError('The installed TAIGA process is still running')


@dataclass(frozen=True)
class Owner:
    app: App
    control: LocalControl
    pid: int
    stamp: str

    def check(self):
        listeners = lsof_pids('-a', f'-iTCP@127.0.0.1:{self.control.port}', '-sTCP:LISTEN', '-Fp')
        if listeners != {self.pid} or process_stamp(self.pid) != self.stamp:
            raise RuntimeError('The native control owner changed')

    def status(self):
        self.check()
        value = self.control.command('status', {})
        if (value['build'] != str(self.app.build) or value['profile'] not in PROFILES
                or (self.app.bundle == 'app.taiga.browser.agent' and value['profile'] != 'agent')
                or type(value.get('profileLockVersion')) is not int or value['profileLockVersion'] != 1):
            raise RuntimeError('Running TAIGA identity or update protocol does not match')
        return value


def running_owner(app, data, allow_cold=False):
    processes = executable_owners(app)
    if not processes and allow_cold:
        return None
    if len(processes) != 1:
        raise RuntimeError('Expected exactly one running owner of the installed bundle')
    path = data / 'control.json'
    if path.is_symlink():
        raise RuntimeError('Unsafe native control file')
    pid, stamp = next(iter(processes.items()))
    owner = Owner(app, LocalControl(path), pid, stamp)
    owner.status()
    return owner


def live_state(owner, include_tabs=False):
    profile = owner.status()['profile']
    control = owner.control.command
    extensions = control('extensions', {})
    if extensions.get('loading') or not extensions.get('available'):
        raise RuntimeError('Extension catalog is still loading or unavailable')
    geometry = control('geometry', {})
    if geometry.get('keychainUIBlocked') is not True:
        raise RuntimeError('Native protected-storage interaction is not blocked')
    mini = control('miniapps', {})
    state = {
        'profile': profile,
        'settings': control('settings', {}),
        'bookmarks': control('bookmarks', {'operation': 'library'}),
        'extensions': sorted(({key: entry[key] for key in ('id', 'version', 'enabled')}
                              for entry in extensions['extensions']), key=lambda entry: entry['id']),
        'miniapps': {
            'showRail': mini['showRail'],
            'preferVoice': mini['preferVoice'],
            'chatWidth': mini.get('chatWidth', mini['assistant']['width']),
            'apps': [{key: entry[key] for key in ('id', 'title', 'url', 'width')} for entry in mini['apps']],
        },
        'frame': geometry['window'],
    }
    assistant_id = mini['assistant'].get('id', 'chatgpt')
    if assistant_id != 'chatgpt':
        state['miniapps']['assistantID'] = assistant_id
    if owner.app.build >= 171:
        tiles = control('start_tiles', {'operation': 'list'})
        if tiles['profile'] != profile:
            raise RuntimeError('New-tab shortcuts belong to a different profile')
        state['startTiles'] = {
            'customized': tiles['customized'],
            'tiles': [{key: tile[key] for key in TILE_FIELDS} for tile in tiles['tiles']],
        }
    if owner.app.engine['features'].get('siteZoomImport'):
        zoom = control('site_zoom', {'operation': 'list'})
        if zoom['profile'] != profile:
            raise RuntimeError('Website zoom belongs to a different profile')
        state['siteZoom'] = {'defaultLevel': zoom['defaultLevel'], 'entries': zoom['entries']}
    if include_tabs:
        rows = control('tabs', {})
        state['tabs'] = [{key: entry[key] for key in TAB_FIELDS} for entry in rows]
        selected = [entry['id'] for entry in rows if entry['active']]
        if len(selected) != 1:
            raise RuntimeError('Native tab selection is unavailable')
        state['selected'] = selected[0]
    if mini['profile'] != profile or owner.status()['profile'] != profile:
        raise RuntimeError('The active profile changed during verification')
    return state


def download_snapshot(rows, *, from_disk=False):
    if not isinstance(rows, list):
        raise RuntimeError('Invalid download history')
    ids = set()
    records = []
    for row in rows:
        if (not isinstance(row, dict)
                or not all(isinstance(row.get(key), str) for key in ('id', 'name', 'path'))
                or type(row.get('complete')) is not bool or type(row.get('cancelled')) is not bool
                or type(row.get('percent')) is not int or not row['id'] or row['id'] in ids):
            raise RuntimeError('Invalid download history row')
        ids.add(row['id'])
        if from_disk and row.get('removedFromList') is True:
            continue
        terminal = row['complete'] or row['cancelled']
        name = row['name'] or Path(row['path']).name or 'Файл'
        # Startup marks unfinished rows interrupted and reconnects them. The
        # current engine session, resume availability and partial progress can
        # change while the native service reconnects.
        interrupted = not terminal if from_disk else row.get('interrupted') is True
        records.append([row['id'], name, row['path'], row['complete'], row['cancelled'],
                        interrupted, row['percent'] if terminal else None,
                        row.get('sourceState'), row.get('sourceStartMicroseconds'),
                        row.get('nativeStart')])
    payload = json.dumps(records, ensure_ascii=False, separators=(',', ':')).encode()
    return {row[0] for row in records}, {'count': len(records), 'sha256': sha256(payload).hexdigest()}


def native_unsaved_warning(owner, *, timeout=1):
    if owner.app.build < NATIVE_UNSAVED_WARNING_BUILD:
        return False
    result = owner.control.command('cdp', {
        'method': 'TAIGA.beforeUnload', 'params': {'operation': 'status'},
    }, timeout=timeout)
    return isinstance(result, dict) and result.get('open') is True


def wait_for_owner_exit(owner, quit_timeout):
    deadline = time.monotonic() + quit_timeout
    while process_stamp(owner.pid) == owner.stamp:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise UpdateDeferred('Normal quit timed out. Check the browser for an unsaved page dialog.')
        try:
            warning = native_unsaved_warning(owner, timeout=min(.4, remaining))
        except (OSError, HTTPException, RuntimeError):
            # The listener can close before the process exits.
            warning = False
        if warning:
            raise UpdateDeferred('TAIGA is waiting at an unsaved page warning.')
        time.sleep(min(.2, max(0, deadline - time.monotonic())))


def stop_owner(owner, candidate, quit_timeout):
    if owner is None:
        return {}
    owner.check()
    control = owner.control.command
    if native_unsaved_warning(owner):
        raise UpdateDeferred('TAIGA already has an unsaved page warning.')
    job = control('authorize_update', {'path': str(candidate)})
    job_id = job.get('id')
    if not isinstance(job_id, str) or not job_id:
        raise RuntimeError('Native authorization did not return a job ID')
    deadline = time.monotonic() + 30
    while job.get('status') == 'pending' and time.monotonic() < deadline:
        time.sleep(0.2)
        job = control('authorize_update', {})
        if job.get('id') != job_id:
            raise RuntimeError('Native authorization job changed')
    if job.get('status') != 'authorized' or job.get('code') != 0:
        raise RuntimeError('Native signed key handoff failed or timed out')
    state = live_state(owner)
    state['_downloadIDs'], _ = download_snapshot(control('downloads', {}))
    if owner.status()['profile'] != state['profile']:
        raise RuntimeError('The active profile changed before shutdown')
    owner.check()
    if control('quit', {}).get('requested') is not True:
        raise RuntimeError('TAIGA did not acknowledge the normal quit request')
    wait_for_owner_exit(owner, quit_timeout)
    return state


def export_defaults(bundle, path):
    subprocess.run(['/usr/bin/defaults', 'export', bundle, str(path)],
                   capture_output=True, check=True, timeout=20)


def import_defaults(bundle, path):
    subprocess.run(['/usr/bin/defaults', 'import', bundle, str(path)],
                   capture_output=True, check=True, timeout=20)


def profile_file_fingerprints(data, stem, description):
    result = {}
    for profile in sorted(PROFILES):
        path = data / f'{stem}-{profile}.json'
        if path.is_symlink():
            raise RuntimeError(f'Unsafe {description} file')
        if path.exists():
            result[profile] = sha256(path.read_bytes()).hexdigest()
    return result


def address_shortcut_state(data):
    return profile_file_fingerprints(data, 'address-shortcuts', 'address suggestions')


def bookmark_favicon_state(data):
    return profile_file_fingerprints(data, 'bookmark-favicons', 'bookmark icons')


def cold_state(data, defaults_path, live, bundle):
    defaults = plistlib.loads(defaults_path.read_bytes())
    profile = 'agent' if bundle == 'app.taiga.browser.agent' else defaults.get('TAIGA.profile', 'personal')
    if profile not in PROFILES or live.get('profile', profile) != profile:
        raise RuntimeError('Saved profile differs from the running profile checkpoint')
    session = json.loads((data / f'session-{profile}.json').read_text())
    tabs = [{key: entry[key] for key in TAB_FIELDS} for entry in session['tabs']]
    ids = [entry['id'] for entry in tabs]
    if not ids or len(set(ids)) != len(ids) or session.get('selected') not in ids:
        raise RuntimeError('Saved session lacks a valid native selection')
    state = dict(live, profile=profile, tabs=tabs, selected=session['selected'])
    download_file = data / f'downloads-{profile}.json'
    try:
        downloads = json.loads(download_file.read_text())
    except FileNotFoundError:
        downloads = []
    saved_ids, state['downloads'] = download_snapshot(downloads, from_disk=True)
    if not state.pop('_downloadIDs', set()).issubset(saved_ids):
        raise RuntimeError('Downloads are missing from the saved profile checkpoint')
    for key, name in (('settings', 'preferences.json'), ('bookmarks', f'bookmark-library-{profile}.json')):
        path = data / name
        if path.exists():
            state[key] = json.loads(path.read_text())
    if favicons := bookmark_favicon_state(data):
        state['bookmarkFavicons'] = favicons
    if shortcuts := address_shortcut_state(data):
        state['addressShortcuts'] = shortcuts
    if 'startTiles' in live:
        tiles = data / f'start-tiles-{profile}.json'
        if tiles.exists():
            rows = json.loads(tiles.read_text())
            state['startTiles'] = {
                'customized': True,
                'tiles': [{key: tile[key] for key in TILE_FIELDS if key != 'hasFavicon'} |
                          {'hasFavicon': tile.get('favicon') is not None} for tile in rows],
            }
        elif live['startTiles']['customized']:
            raise RuntimeError('The saved list of new-tab shortcuts is missing')
    frame = defaults.get('NSWindow Frame TAIGA Main Window')
    if frame:
        state['frame'] = dict(zip(('x', 'y', 'width', 'height'), map(float, frame.split()[:4]), strict=True))
    miniapps = data / f'miniapps-{profile}.json'
    if miniapps.exists():
        mini = json.loads(miniapps.read_text())
        def clamp_width(value):
            return min(900, max(332, value))

        state['miniapps'] = {
            'showRail': mini.get('showRail', True),
            'preferVoice': mini.get('preferVoice', True),
            'chatWidth': clamp_width(mini.get('chatWidth', 400)),
            'apps': [dict(id=entry['id'], title=entry['title'], url=entry['url'],
                          width=clamp_width(entry.get('width', 400))) for entry in mini['apps']],
        }
        assistant_id = mini.get('assistantID', 'chatgpt')
        if assistant_id != 'chatgpt':
            state['miniapps']['assistantID'] = assistant_id
    return state
