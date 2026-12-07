"""Version/revision-bound V8 builtins profiles from the public upstream bucket."""
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
import urllib.request

BUCKET = 'https://storage.googleapis.com/chromium-v8-builtins-pgo/by-version/'


def fetch_public(url, limit):
    with urllib.request.urlopen(url, timeout=25) as response:
        if not response.geturl().startswith(BUCKET):
            raise RuntimeError('Unexpected V8 profile download destination')
        data = response.read(limit + 1)
        if len(data) > limit:
            raise RuntimeError('V8 profile download exceeds the size limit')
        checksums = dict(item.strip().split('=', 1) for item in response.headers.get('x-goog-hash', '').split(',') if '=' in item)
        if 'md5' in checksums and base64.b64encode(hashlib.md5(data).digest()).decode() != checksums['md5']:
            raise RuntimeError('V8 profile download checksum mismatch')
        return data


def ensure_v8_profiles(chromium, fetcher=fetch_public):
    chromium = Path(chromium)
    v8 = chromium / 'v8'
    header = (v8 / 'include/v8-version.h').read_text()
    version = '.'.join(re.search(r'^#define ' + key + r' (\d+)\s*$', header, re.M).group(1)
                       for key in ['V8_MAJOR_VERSION', 'V8_MINOR_VERSION', 'V8_BUILD_NUMBER', 'V8_PATCH_LEVEL'])
    revision = re.search(r"'v8_revision': '([a-f0-9]{40})'", (chromium / 'DEPS').read_text()).group(1)
    head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=v8, text=True).strip()
    if head != revision:
        raise RuntimeError('V8 checkout does not match Chromium DEPS')
    folder = v8 / 'tools/builtins-pgo/profiles'
    if folder.is_symlink():
        raise RuntimeError('V8 profile directory must not be a symlink')
    folder.mkdir(parents=True, exist_ok=True)
    meta_path = folder / 'meta.json'
    receipt_path = folder / '.taiga-profile-hashes.json'
    try:
        meta = json.loads(meta_path.read_text())
        receipt = json.loads(receipt_path.read_text())
        names = meta['profile']
        valid_names = isinstance(names, list) and 1 <= len(names) <= 8 and 'x64' in names and all(isinstance(name, str) and re.fullmatch(r'[a-z0-9_-]{1,32}', name) for name in names)
        if (meta['version'] == version and meta['revision'] == revision and valid_names
                and receipt['version'] == version and receipt['revision'] == revision
                and all(hashlib.sha256((folder / (name + '.profile')).read_bytes()).hexdigest() == receipt['files'][name] for name in names)):
            return {**receipt, 'downloaded': False}
    except (OSError, ValueError, KeyError, TypeError):
        pass
    base = BUCKET + version + '/'
    raw_meta = fetcher(base + 'meta.json', 65_536)
    meta = json.loads(raw_meta)
    if not isinstance(meta, dict):
        raise RuntimeError('Invalid upstream V8 profile metadata')
    names = meta.get('profile')
    if (meta.get('version') != version or meta.get('revision') != revision
            or not isinstance(names, list) or not 1 <= len(names) <= 8 or 'x64' not in names
            or not all(isinstance(name, str) and re.fullmatch(r'[a-z0-9_-]{1,32}', name) for name in names)
            or len(set(names)) != len(names)):
        raise RuntimeError('Upstream V8 profile version/revision does not match this checkout')
    with tempfile.TemporaryDirectory(prefix='.taiga-pgo-', dir=folder.parent) as temporary:
        stage = Path(temporary)
        def download(name):
            data = fetcher(base + name + '.profile', 32 * 1024 * 1024)
            if not data:
                raise RuntimeError('Upstream V8 profile is empty')
            (stage / (name + '.profile')).write_bytes(data)
            return name, hashlib.sha256(data).hexdigest()
        with ThreadPoolExecutor(max_workers=4) as pool:
            hashes = dict(pool.map(download, names))
        receipt = {'version': version, 'revision': revision, 'files': hashes}
        (stage / 'meta.json').write_bytes(raw_meta)
        (stage / receipt_path.name).write_text(json.dumps(receipt, sort_keys=True) + '\n')
        for name in names:
            (stage / (name + '.profile')).replace(folder / (name + '.profile'))
        (stage / 'meta.json').replace(meta_path)
        (stage / receipt_path.name).replace(receipt_path)
    return {**receipt, 'downloaded': True}
