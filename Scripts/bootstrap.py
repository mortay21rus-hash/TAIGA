#!/usr/bin/env python3
"""Find the selected CEF SDK and return its matching static wrapper path."""

import fcntl
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import venv


VERSION = '156.0.15+gcf671c0+chromium-156.0.8078.80'
NAME = f'cef_binary_{VERSION}_macosarm64_minimal'
SHA1 = 'bcdd1877edb300b0fb91d8f71c0b14aae256cd0f'
WRAPPER = Path('libcef_dll_wrapper/libcef_dll_wrapper.a')
BUILD_ENVIRONMENT = ('CC', 'CXX', 'CFLAGS', 'CXXFLAGS', 'LDFLAGS', 'DEVELOPER_DIR',
                     'SDKROOT', 'MACOSX_DEPLOYMENT_TARGET', 'CMAKE_TOOLCHAIN_FILE')


def ensure_sdk(work, cef):
    if (cef / 'include/cef_app.h').is_file():
        return
    if cef != work / 'deps' / NAME:
        raise SystemExit(f'CEF SDK headers not found in {cef}')
    archive = work / (NAME + '.tar.bz2')
    if not archive.exists():
        print('Downloading official CEF arm64 SDK (135 MB)…', file=sys.stderr, flush=True)
        urllib.request.urlretrieve('https://cef-builds.spotifycdn.com/' + archive.name, archive)
    with archive.open('rb') as stream:
        if hashlib.file_digest(stream, 'sha1').hexdigest() != SHA1:
            raise SystemExit('CEF checksum mismatch; archive was not extracted.')
    cef.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(archive) as bundle:
        bundle.extractall(cef.parent, filter='data')


def wrapper_key(cef):
    inputs = [cef / 'CMakeLists.txt']
    for directory in ('include', 'libcef_dll', 'cmake'):
        inputs.extend(path for path in (cef / directory).rglob('*') if path.is_file())

    toolchain = [subprocess.check_output(['xcrun', *args], text=True).strip() for args in
                 (('clang++', '--version'), ('--sdk', 'macosx', '--show-sdk-path'))]
    environment = {name: os.environ.get(name) for name in BUILD_ENVIRONMENT}
    build_identity = ['taiga-cef-wrapper-arm64-release-v2', str(cef), toolchain, environment]
    digest = hashlib.sha256(json.dumps(build_identity).encode())
    for path in sorted(inputs):
        digest.update(str(path.relative_to(cef)).encode() + b'\0')
        with path.open('rb') as stream:
            digest.update(hashlib.file_digest(stream, 'sha256').digest())
    return digest.hexdigest()


def build_tools(work):
    cmake = shutil.which('cmake')
    ninja = shutil.which('ninja')
    if cmake and ninja:
        return cmake, ninja
    tools = work / 'tools'
    cmake, ninja = tools / 'bin/cmake', tools / 'bin/ninja'
    if os.access(cmake, os.X_OK) and os.access(ninja, os.X_OK):
        return cmake, ninja
    if not (tools / 'bin/python3').exists():
        venv.create(tools, with_pip=True)
    subprocess.run([tools / 'bin/python3', '-m', 'pip', 'install', 'cmake==4.4.4', 'ninja==1.13.2'],
                   check=True, stdout=sys.stderr)
    return cmake, ninja


def prepare_wrapper(work, cef):
    cache = work / 'cef-wrappers'
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / '.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        ensure_sdk(work, cef)
        key = wrapper_key(cef)
        archive = cache / (key + '.a')
        if archive.is_file():
            return archive

        cmake, ninja = build_tools(work)
        with tempfile.TemporaryDirectory(prefix='.build-', dir=cache) as stage:
            build = Path(stage)
            remap = shlex.quote(f'-ffile-prefix-map={cef}=/taiga/cef')
            environment = dict(os.environ, CXXFLAGS=' '.join(filter(None, (os.environ.get('CXXFLAGS'), remap))))
            subprocess.run([cmake, '-S', cef, '-B', build, '-G', 'Ninja', '-DPROJECT_ARCH=arm64',
                            '-DCMAKE_BUILD_TYPE=Release', f'-DCMAKE_MAKE_PROGRAM={ninja}'],
                           env=environment, check=True, stdout=sys.stderr)
            subprocess.run([cmake, '--build', build, '--target', 'libcef_dll_wrapper', '-j', '4'],
                           check=True, stdout=sys.stderr)
            if wrapper_key(cef) != key:
                raise SystemExit('CEF SDK or toolchain changed during the wrapper build.')
            (build / WRAPPER).replace(archive)
        return archive


if __name__ == '__main__':
    work, cef = (Path(value).resolve() for value in sys.argv[1:])
    print(prepare_wrapper(work, cef))
