from pathlib import Path
import os
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'Scripts/bootstrap.py'


class WrapperBuildTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.work = self.root / 'work'
        tools = self.root / 'tools'
        tools.mkdir()
        self.log = self.root / 'build.log'
        self.env = {**os.environ, 'PATH': str(tools) + os.pathsep + os.environ['PATH'],
                    'TAIGA_TEST_WRAPPER_LOG': str(self.log)}
        for tool, script in {
            'cmake': '''
from pathlib import Path
import os
import sys
args = sys.argv[1:]
if '-S' in args:
    build = Path(args[args.index('-B')+1])
    build.mkdir(parents=True, exist_ok=True)
    (build / 'source').write_text(args[args.index('-S')+1])
else:
    build = Path(args[args.index('--build')+1])
    source = Path((build / 'source').read_text())
    archive = build / 'libcef_dll_wrapper/libcef_dll_wrapper.a'
    archive.parent.mkdir(parents=True, exist_ok=True)
    archive.write_bytes((source / 'include/cef_app.h').read_bytes())
    with open(os.environ['TAIGA_TEST_WRAPPER_LOG'], 'a') as log:
        log.write(str(source) + '\\n')
''',
            'ninja': 'pass\n',
            'xcrun': 'import sys\nprint(" ".join(sys.argv[1:]))\n',
        }.items():
            path = tools / tool
            path.write_text(f'#!{sys.executable}\n' + script)
            path.chmod(0o700)

    def make_sdk(self, name, content):
        sdk = self.root / name
        for folder in ('include', 'cmake', 'libcef_dll'):
            (sdk / folder).mkdir(parents=True)
        (sdk / 'CMakeLists.txt').write_text('wrapper fixture')
        (sdk / 'include/cef_app.h').write_text(content)
        return sdk

    def bootstrap(self, sdk):
        return subprocess.check_output([sys.executable, SCRIPT, self.work, sdk],
                                       env=self.env, text=True).strip()

    def test_reuses_only_the_matching_sdk_archive(self):
        first = self.make_sdk('cef-one', 'SDK one')
        second = self.make_sdk('cef-two', 'SDK two')
        first_archive = self.bootstrap(first)
        second_archive = self.bootstrap(second)
        self.assertEqual(self.log.read_text().splitlines(), [str(first), str(second)])
        self.assertEqual(Path(first_archive).read_text(), 'SDK one')
        self.assertEqual(Path(second_archive).read_text(), 'SDK two')
        self.assertEqual(self.bootstrap(first), first_archive)
        self.assertEqual(len(self.log.read_text().splitlines()), 2)

    def test_header_contents_invalidate_a_same_path_sdk(self):
        sdk = self.make_sdk('cef', 'initial')
        first_archive = self.bootstrap(sdk)
        header = sdk / 'include/cef_app.h'
        times = header.stat()
        header.write_text('changed')
        os.utime(header, ns=(times.st_atime_ns, times.st_mtime_ns))
        second_archive = self.bootstrap(sdk)
        self.assertEqual(len(self.log.read_text().splitlines()), 2)
        self.assertNotEqual(first_archive, second_archive)
        self.assertEqual(Path(second_archive).read_text(), 'changed')

    def test_preexisting_unkeyed_archive_is_not_reused(self):
        sdk = self.make_sdk('cef', 'exact wrapper')
        unkeyed = self.work / 'cef-build/libcef_dll_wrapper/libcef_dll_wrapper.a'
        unkeyed.parent.mkdir(parents=True)
        unkeyed.write_text('unidentified wrapper')
        path = self.bootstrap(sdk)
        self.assertTrue(self.log.exists())
        self.assertEqual(Path(path).read_text(), 'exact wrapper')
        self.assertEqual(unkeyed.read_text(), 'unidentified wrapper')
