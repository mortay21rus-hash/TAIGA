#!/usr/bin/env python3
"""Keep the signed storage owner available until a replacement is authorized."""
import argparse
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys

APP_FOLDERS = {
    'app.taiga.browser': 'TAIGA',
    'app.taiga.browser.dev': 'TAIGA Development',
    'app.taiga.browser.agent': 'TAIGA Agent',
}


def code_hash(app):
    result = subprocess.run(['/usr/bin/codesign', '-d', '--verbose=4', str(app)], capture_output=True, text=True)
    match = re.search(r'(?m)^CDHash=([a-fA-F0-9]{40,64})$', result.stderr)
    return match[1].lower() if result.returncode == 0 and match else None


def check_output(app, directory, bundle_id):
    if not app.exists():
        return
    try:
        info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        raise RuntimeError('Папка назначения уже существует и не является готовым приложением. Выбери новый TAIGA_APP_OUTPUT.') from error
    if info.get('CFBundleIdentifier') != bundle_id:
        raise RuntimeError('В папке назначения находится другое приложение. Выбери новый TAIGA_APP_OUTPUT.')
    marker = directory / 'storage-version.json'
    if not marker.exists():
        if (directory / 'Chromium').exists():
            raise RuntimeError('Прежняя сборка может владеть ключом существующего профиля. Сохрани её и выбери новый TAIGA_APP_OUTPUT.')
        return
    try:
        value = json.loads(marker.read_text())
        service = value.get('service') if isinstance(value, dict) else None
        owner = re.fullmatch(re.escape('TAIGA ' + bundle_id + ' Storage v2 ') + r'([a-fA-F0-9]{40,64})', service or '')
    except (OSError, ValueError, TypeError) as error:
        raise RuntimeError('Не удалось определить владельца хранилища. Сохрани прежнее приложение и выбери новый TAIGA_APP_OUTPUT.') from error
    signature = code_hash(app)
    if not owner or not signature:
        raise RuntimeError('Не удалось проверить владельца хранилища. Сохрани прежнее приложение и выбери новый TAIGA_APP_OUTPUT.')
    if signature == owner[1].lower():
        raise RuntimeError('Эта сборка владеет ключом сохранённых данных. Собери кандидат в новом TAIGA_APP_OUTPUT и передай ему ключ через прежнее приложение.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=pathlib.Path, required=True)
    parser.add_argument('--bundle-id', required=True)
    parser.add_argument('--data-dir', type=pathlib.Path)
    args = parser.parse_args()
    name = APP_FOLDERS.get(args.bundle_id, 'TAIGA Development' if args.bundle_id.endswith('.dev') else 'TAIGA')
    directory = args.data_dir or pathlib.Path(os.environ.get('TAIGA_DATA_DIR') or pathlib.Path.home() / 'Library/Application Support' / name)
    check_output(args.app, directory, args.bundle_id)


if __name__ == '__main__':
    try:
        main()
    except RuntimeError as error:
        print(error, file=sys.stderr)
        sys.exit(1)
