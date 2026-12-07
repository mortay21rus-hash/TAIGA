#!/usr/bin/env python3
"""Merge exact Yandex site decisions and file picker folders into a stopped TAIGA profile."""
import argparse
from contextlib import contextmanager
import ipaddress
import json
import os
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit

import update_platform as mac
from import_form_history import source_stamp
from taiga_update import checked_file, exclusive, marker_bytes, private_dir, profile_root, sync_dir, write_json

CATEGORIES = ('media_stream_mic', 'clipboard', 'loopback_network')
PICKER_DIRECTORY = 'file_system_last_picked_directory'
SOURCE_FIELDS = {'setting', 'last_modified', 'last_visit', 'last_used'}
MAX_PREFERENCES_BYTES = 16 * 1024 * 1024
LABEL = re.compile(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')
DEFAULT_PICKER = 'default-id'
PICKER_ID = re.compile(r'default-id|custom-id-[A-Za-z0-9_-]{1,32}')
PICKER_FIELDS = {'path', 'path-type', 'display-name', 'timestamp'}
MAX_CUSTOM_PICKERS = 32


@contextmanager
def profile_preferences(data, profile):
    if profile not in mac.PROFILES:
        raise RuntimeError('Unknown TAIGA profile')
    with exclusive(data / '.update.lock', create=True), exclusive(data / '.instance.lock') as marker:
        if marker_bytes(marker):
            raise RuntimeError('An interrupted update must be recovered before importing')
        engine = data / 'Chromium'
        folder = engine / ('Default' if profile == 'personal' else profile)
        if engine.is_symlink():
            raise RuntimeError('Expected an initialized TAIGA profile')
        private_dir(folder)
        yield folder / 'Preferences'


def checked_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError('Duplicate preference')
    return result


def read_preferences(path):
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC), 'rb') as stream:
        first = checked_file(stream.fileno())
        if first.st_size > MAX_PREFERENCES_BYTES:
            raise RuntimeError('Preferences exceeds the import size limit')
        data = stream.read(MAX_PREFERENCES_BYTES + 1)
        if (len(data) != first.st_size or source_stamp(first) != source_stamp(os.fstat(stream.fileno()))
                or source_stamp(first) != source_stamp(path.lstat())):
            raise RuntimeError('Preferences changed during the import')
    try:
        value = json.loads(data, object_pairs_hook=checked_object)
    except (ValueError, RecursionError) as error:
        raise RuntimeError('Invalid Preferences file') from error
    if not isinstance(value, dict):
        raise RuntimeError('Invalid Preferences file')
    return value, data, first


def exact_pattern(pattern, *, allow_loopback=False):
    origin, _, secondary = pattern.partition(',')
    if secondary != '*':
        return False
    try:
        url = urlsplit(origin)
        host, port = url.hostname, url.port
        if not host or not port:
            return False
        if url.scheme != 'https' and not (
            allow_loopback and url.scheme == 'http' and host in ('localhost', '127.0.0.1', '::1')
        ):
            return False
        if ':' in host:
            host = f'[{ipaddress.IPv6Address(host).compressed}]'
        elif host.rsplit('.', 1)[-1].isdigit():
            host = str(ipaddress.IPv4Address(host))
        elif len(host) > 253 or not all(LABEL.fullmatch(part) for part in host.split('.')):
            return False
        return origin == f'{url.scheme}://{host}:{port}'
    except ValueError:
        return False


def section(root, key, *, create=False):
    value = root.setdefault(key, {}) if create else root.get(key, {})
    if not isinstance(value, dict):
        raise RuntimeError('Unsupported site settings schema')
    return value


def valid_picker_directory(entry):
    if not isinstance(entry, dict) or not entry.keys() <= PICKER_FIELDS:
        return False
    path, name = entry.get('path'), entry.get('display-name', '')
    kind, timestamp = entry.get('path-type'), entry.get('timestamp', '0')
    if not isinstance(path, str) or not path.startswith('/') or path.startswith('//'):
        return False
    if not isinstance(name, str) or type(kind) is not int or kind != 0:
        return False
    if not isinstance(timestamp, str) or not re.fullmatch(r'[0-9]{1,19}', timestamp):
        return False
    try:
        return (len(path.encode('utf-8')) <= 4096 and len(name.encode('utf-8')) <= 4096
                and '\0' not in path and '\0' not in name and path == os.path.normpath(path)
                and int(timestamp) < 2**63)
    except UnicodeEncodeError:
        return False


def merge_picker_directories(source, destination):
    folders = section(source, PICKER_DIRECTORY)
    installed = section(destination, PICKER_DIRECTORY)
    shared_scope = any(not exact_pattern(pattern, allow_loopback=True) for pattern in installed)
    counts = dict(add=0, keepSame=0, keepDifferent=0, covered=0, unsupported=0)
    for pattern, row in folders.items():
        if (not exact_pattern(pattern, allow_loopback=True) or not isinstance(row, dict)
                or not row.keys() <= SOURCE_FIELDS or not isinstance(row.get('setting'), dict)):
            counts['unsupported'] += 1
            continue
        target = installed.get(pattern, {'setting': {}})
        current = target.get('setting') if isinstance(target, dict) else None
        if not isinstance(current, dict) or any(not PICKER_ID.fullmatch(key) for key in current):
            counts['covered'] += len(row['setting'])
            continue
        custom_count = len(current) - (DEFAULT_PICKER in current)
        for key, entry in row['setting'].items():
            if not PICKER_ID.fullmatch(key) or not valid_picker_directory(entry):
                counts['unsupported'] += 1
            elif key in current:
                same = valid_picker_directory(current[key]) and current[key]['path'] == entry['path']
                counts['keepSame' if same else 'keepDifferent'] += 1
            elif (pattern not in installed and shared_scope) or (
                key != DEFAULT_PICKER and custom_count >= MAX_CUSTOM_PICKERS
            ):
                counts['covered'] += 1
            else:
                current[key] = entry
                installed[pattern] = target
                counts['add'] += 1
                custom_count += key != DEFAULT_PICKER
    if counts['add']:
        destination[PICKER_DIRECTORY] = installed
    return counts


def merge_site_permissions(source, destination, *, backup=None):
    if source.samefile(destination):
        raise RuntimeError('Source and destination must be different Preferences files')
    origin, _, source_stat = read_preferences(source)
    target, original, target_stat = read_preferences(destination)
    source_profile = section(origin, 'profile')
    target_profile = section(target, 'profile', create=True)
    old = section(section(source_profile, 'content_settings'), 'exceptions')
    existing = section(section(target_profile, 'content_settings', create=True), 'exceptions', create=True)
    defaults = section(target_profile, 'default_content_setting_values')
    managed_defaults = section(target_profile, 'managed_default_content_settings')
    report = {}
    for category in CATEGORIES:
        decisions = section(old, category)
        current = existing.get(category, {})
        if not isinstance(current, dict):
            raise RuntimeError('Unsupported destination site settings schema')
        covered = category in defaults or category in managed_defaults or any(
            not exact_pattern(pattern) for pattern in current)
        counts = dict(add=0, keepSame=0, keepDifferent=0, covered=0, unsupported=0)
        for pattern, decision in decisions.items():
            setting = decision.get('setting') if isinstance(decision, dict) else None
            if (not exact_pattern(pattern) or type(setting) is not int or setting not in (1, 2)
                    or not decision.keys() <= SOURCE_FIELDS):
                counts['unsupported'] += 1
            elif pattern in current:
                item = current[pattern]
                current_setting = item.get('setting') if isinstance(item, dict) else None
                same = type(current_setting) is int and current_setting == setting
                counts['keepSame' if same else 'keepDifferent'] += 1
            elif covered:
                counts['covered'] += 1
            else:
                counts['add'] += 1
                existing.setdefault(category, {})[pattern] = {'setting': setting}
        report[category] = counts
    report[PICKER_DIRECTORY] = merge_picker_directories(old, existing)

    if backup is not None and any(counts['add'] for counts in report.values()):
        private_dir(backup.parent)
        if (source_stamp(source.lstat()) != source_stamp(source_stat)
                or source_stamp(destination.lstat()) != source_stamp(target_stat)):
            raise RuntimeError('A Preferences file changed before the import could be saved')
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC
        with os.fdopen(os.open(backup, flags, 0o600), 'wb') as stream:
            stream.write(original)
            stream.flush()
            os.fsync(stream.fileno())
        sync_dir(backup.parent)
        write_json(destination, target)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path, help='stopped signed TAIGA bundle')
    parser.add_argument('--source', required=True, type=Path, help='source Preferences file')
    parser.add_argument('--profile', choices=sorted(mac.PROFILES), default='personal')
    parser.add_argument('--backup', type=Path,
                        help='apply and save the original Preferences here, otherwise preview counts')
    args = parser.parse_args()
    try:
        app = mac.inspect_app(args.app)
        if app.bundle == 'app.taiga.browser.agent' and args.profile != 'agent':
            raise RuntimeError('TAIGA Agent only exposes the Agent profile')
        with profile_preferences(profile_root(app.bundle), args.profile) as destination:
            mac.require_stopped(app)
            result = merge_site_permissions(args.source, destination, backup=args.backup)
    except (OSError, RuntimeError) as error:
        print(f'Site permission import stopped: {error}', file=sys.stderr)
        return 1
    print(json.dumps({'profile': args.profile, 'applied': args.backup is not None, 'categories': result}))
    return 0


if __name__ == '__main__':
    sys.exit(main())
