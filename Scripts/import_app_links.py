"""Keep exact Yandex app-link choices ready for confirmation in TAIGA."""
import argparse
import json
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit

from import_site_permissions import exact_pattern, read_preferences, section, source_stamp
from taiga_update import exclusive, marker_bytes, profile_root, write_json
import update_platform as mac


SCHEME = re.compile(r'[a-z][a-z0-9+.-]{0,63}')
BROWSER_SCHEMES = frozenset('http https file about blob data javascript chrome chrome-extension chrome-untrusted '
                            'chrome-search chrome-error chrome-native devtools view-source taiga'.split())


def canonical_https_origin(origin):
    try:
        url = urlsplit(origin)
        if url.scheme != 'https' or not url.hostname:
            return False
        port = url.port if url.port is not None else 443
        host = f'[{url.hostname}]' if ':' in url.hostname else url.hostname
        authority = host if port == 443 else f'{host}:{port}'
        return port > 0 and origin == f'https://{authority}' and exact_pattern(f'https://{host}:{port},*')
    except ValueError:
        return False


def merge_app_links(source, destination, *, apply=False):
    source_data, _, stamp = read_preferences(source)
    if destination.exists() or destination.is_symlink():
        existing, _, target_stamp = read_preferences(destination)
    else:
        existing, target_stamp = {}, None
    allowed = section(section(source_data, 'protocol_handler'), 'allowed_origin_protocol_pairs')
    report = dict(add=0, keepSame=0, keepDifferent=0, unsupported=0)
    for origin, schemes in allowed.items():
        if not isinstance(schemes, dict) or not canonical_https_origin(origin):
            report['unsupported'] += max(1, len(schemes)) if isinstance(schemes, dict) else 1
            continue
        local = section(existing, origin)
        for scheme, remembered in schemes.items():
            if remembered is not True or not SCHEME.fullmatch(scheme) or scheme in BROWSER_SCHEMES:
                report['unsupported'] += 1
            elif scheme in local:
                row = local[scheme]
                known = isinstance(row, dict) and row.get('state') in ('imported', 'confirmed')
                report['keepSame' if known else 'keepDifferent'] += 1
            else:
                section(existing, origin, create=True)[scheme] = {'state': 'imported'}
                report['add'] += 1
    if apply and report['add']:
        current_stamp = destination.lstat() if destination.exists() or destination.is_symlink() else None
        if (source_stamp(source.lstat()) != source_stamp(stamp)
                or (source_stamp(current_stamp) if current_stamp else None)
                != (source_stamp(target_stamp) if target_stamp else None)):
            raise RuntimeError('An app-link settings file changed during the import')
        write_json(destination, existing)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path, help='signed TAIGA bundle')
    parser.add_argument('--source', required=True, type=Path, help='Yandex Preferences file')
    parser.add_argument('--profile', choices=sorted(mac.PROFILES), default='personal')
    parser.add_argument('--apply', action='store_true', help='save into the stopped profile')
    args = parser.parse_args()
    try:
        app = mac.inspect_app(args.app)
        if app.bundle == 'app.taiga.browser.agent' and args.profile != 'agent':
            raise RuntimeError('TAIGA Agent only exposes the Agent profile')
        data = profile_root(app.bundle)
        destination = data / f'app-links-{args.profile}.json'
        if args.apply:
            with exclusive(data / '.update.lock', create=True), exclusive(data / '.instance.lock') as marker:
                if marker_bytes(marker):
                    raise RuntimeError('An interrupted update must be recovered before importing')
                mac.require_stopped(app)
                result = merge_app_links(args.source, destination, apply=True)
        else:
            result = merge_app_links(args.source, destination)
    except (OSError, RuntimeError, ValueError) as error:
        print(f'App-link import stopped: {error}', file=sys.stderr)
        return 1
    print(json.dumps({'profile': args.profile, 'applied': args.apply, **result}))
    return 0


if __name__ == '__main__':
    sys.exit(main())
