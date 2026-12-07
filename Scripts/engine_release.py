"""Compare signed apps and the build pin with official Mac release metadata."""
from dataclasses import asdict, replace
from datetime import datetime, timezone
import json
import re
from urllib.request import HTTPRedirectHandler, Request, build_opener

from build_codec_engine import DEFAULT_PIN
from update_platform import inspect_app


DASH = 'https://chromiumdash.appspot.com/fetch_releases?channel=Extended&platform=Mac&num=8'
CEF_INDEX = 'https://cef-builds.spotifycdn.com/index.json'
CHROMIUM_TAGS = 'https://chromium.googlesource.com/chromium/src/+/refs/tags/'
VERSION = re.compile(r'[0-9]{1,8}(?:\.[0-9]{1,8}){3}')
COMMIT = re.compile(r'[0-9a-f]{40}')
CEF_VERSION = re.compile(r'([0-9]+\.[0-9]+\.[0-9]+)\+g[0-9a-f]{7,40}\+chromium-(.+)')
MAX_RELEASE_BYTES = 32 * 1024 * 1024


class DirectResponse(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def fetch_json(url, *, gitiles=False):
    request = Request(url, headers={'Cache-Control': 'no-cache'})
    with build_opener(DirectResponse()).open(request, timeout=25) as response:
        data = response.read(MAX_RELEASE_BYTES + 1)
        if response.status != 200 or len(data) > MAX_RELEASE_BYTES:
            raise RuntimeError('Invalid response from the release server')
    if gitiles:
        prefix = b")]}'\n"
        if not data.startswith(prefix):
            raise RuntimeError('Invalid Chromium tag response')
        data = data[len(prefix):]
    return json.loads(data)


def version_key(value):
    if not isinstance(value, str) or not VERSION.fullmatch(value):
        raise ValueError('Invalid Chromium release version')
    return tuple(map(int, value.split('.')))


def latest_extended_release(rows):
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        raise ValueError('Invalid Chromium Dash release list')
    releases = []
    for row in rows:
        if row.get('channel') != 'Extended' or row.get('platform') != 'Mac':
            continue
        version, published = row['version'], row['time']
        commit = row['hashes']['chromium']
        if not isinstance(commit, str) or not COMMIT.fullmatch(commit):
            raise ValueError('Extended Stable release lacks a complete Chromium revision')
        if type(published) is not int or not 0 < published < 253402300799999:
            raise ValueError('Invalid Extended Stable release timestamp')
        releases.append((published, version_key(version), version, commit))
    if not releases:
        raise RuntimeError('Official feed returned no Mac Extended Stable releases')
    published, _, version, commit = max(releases)
    return {'version': version, 'commit': commit,
            'publishedAtUTC': datetime.fromtimestamp(published / 1000, timezone.utc).isoformat()}


def cef_release_summary(index, target):
    rows = index['macosarm64']['versions']
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        raise ValueError('Invalid CEF Apple Silicon release list')
    stable = []
    for row in rows:
        if row.get('channel') != 'stable':
            continue
        name, version = row['cef_version'], row['chromium_version']
        match = CEF_VERSION.fullmatch(name)
        if match is None or match[2] != version:
            raise ValueError('CEF release version and Chromium version disagree')
        stable.append((version_key(version), tuple(map(int, match[1].split('.'))),
                       {'cefVersion': name, 'version': version}))
    if not stable:
        raise RuntimeError('CEF index returned no stable Apple Silicon releases')

    def newest(entries):
        return max(entries, key=lambda entry: entry[:2])[2] if entries else None

    branch = version_key(target)[:3]
    return {'latestStableArm64': newest(stable),
            'latestOnExtendedBranch': newest([row for row in stable if row[0][:3] == branch])}


def release_status(version, commit, release):
    installed, target = version_key(version), version_key(release['version'])
    if installed < target:
        return 'behind'
    if installed > target:
        return 'ahead'
    return 'current' if commit == release['commit'] else 'revisionMismatch'


def check_engine_release(paths, *, pin=DEFAULT_PIN):
    apps = [inspect_app(path) for path in paths]
    release = latest_extended_release(fetch_json(DASH))
    version = release['version']
    tag_url = CHROMIUM_TAGS + version + '?format=JSON'
    if fetch_json(tag_url, gitiles=True)['commit'] != release['commit']:
        raise RuntimeError('Chromium Dash revision and the official release tag disagree')
    cef = cef_release_summary(fetch_json(CEF_INDEX), version)
    pin_status = release_status(pin.chromium_version, pin.chromium_commit, release)
    branch_changed = version_key(version)[:3] != version_key(pin.chromium_version)[:3]
    candidate = None
    if pin_status == 'behind' and not branch_changed:
        candidate = asdict(replace(pin, chromium_version=version, chromium_commit=release['commit']))
    return {
        'checkedAtUTC': datetime.now(timezone.utc).isoformat(),
        'channel': 'Mac Extended Stable',
        'release': release,
        'cef': cef,
        'sourcePin': {**asdict(pin), 'status': pin_status},
        'branchChangeRequired': pin_status == 'behind' and branch_changed,
        'candidatePin': candidate,
        'applications': [{
            'bundle': app.bundle, 'build': app.build, 'version': app.engine['chromiumVersion'],
            'commit': app.engine.get('chromiumCommit'), 'acceptedEngine': app.engine.get('verified') is True,
            'status': release_status(app.engine['chromiumVersion'], app.engine.get('chromiumCommit'), release),
        } for app in apps],
        'sources': {'extendedStable': DASH, 'chromiumTag': tag_url, 'cefAppleSilicon': CEF_INDEX},
    }
