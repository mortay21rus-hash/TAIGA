"""Native maintenance must use the configured output, never a different build."""
from contextlib import ExitStack
import ast
import json
import os
from pathlib import Path
import subprocess
from types import SimpleNamespace
import sys
import tempfile
import unittest
from unittest.mock import patch

import build_codec_engine as engine


PGO = 'Release_PGO_GN_arm64'
NORMAL = 'Release_GN_arm64'


def configured(root, name=PGO):
    output = root / 'out' / name
    output.mkdir(parents=True)
    (output / 'build.ninja').write_text('# owned fixture\n')
    (output / 'args.gn').write_text('proprietary_codecs=true\nffmpeg_branding="Chrome"\n')
    return output


class NativeOutputTests(unittest.TestCase):
    def test_existing_pgo_is_selected_without_creating_normal_or_debug(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pgo = configured(root)
            self.assertEqual(engine.native_output(root), pgo)
            self.assertEqual([p.name for p in (root / 'out').iterdir()], [PGO])

    def test_explicit_normal_output_and_fresh_default_remain_supported(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.assertEqual(engine.native_output(root, require_configured=False), root / 'out' / NORMAL)
            normal = configured(root, NORMAL)
            self.assertEqual(engine.native_output(root, NORMAL), normal)

    def test_two_existing_outputs_require_an_explicit_selection(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pgo = configured(root)
            configured(root, NORMAL)
            with self.assertRaisesRegex(ValueError, 'Ambiguous'):
                engine.native_output(root)
            self.assertEqual(engine.native_output(root, PGO), pgo)

    def test_unknown_debug_absolute_and_parent_paths_are_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for name in ['Debug_GN_arm64', '../Release_PGO_GN_arm64', '/tmp/out', '', 'Release_GN_x64']:
                with self.subTest(name=name), self.assertRaises(ValueError):
                    engine.native_output(root, name, require_configured=False)
            self.assertFalse((root / 'out').exists())

    def test_symlinked_output_or_output_parent_is_rejected(self):
        for parent_link in [False, True]:
            with self.subTest(parent_link=parent_link), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                outside = root / 'outside'
                outside.mkdir()
                chromium = root / 'chromium'
                chromium.mkdir()
                if parent_link:
                    (chromium / 'out').symlink_to(outside, target_is_directory=True)
                else:
                    (chromium / 'out').mkdir()
                    (chromium / 'out' / PGO).symlink_to(outside, target_is_directory=True)
                with self.assertRaisesRegex(ValueError, 'symlink'):
                    engine.native_output(chromium, PGO, require_configured=False)

    def test_partial_or_missing_configuration_is_rejected_before_build(self):
        for missing in ['build.ninja', 'args.gn']:
            with self.subTest(missing=missing), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                pgo = configured(root)
                (pgo / missing).unlink()
                with self.assertRaisesRegex(ValueError, 'configured'):
                    engine.native_output(root)

    def test_configuration_symlinks_do_not_authorize_a_native_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pgo = configured(root)
            external = root / 'other.gn'
            (pgo / 'args.gn').rename(external)
            (pgo / 'args.gn').symlink_to(external)
            with self.assertRaisesRegex(ValueError, 'symlink'):
                engine.native_output(root, require_configured=False)


class NativeCommandOutputTests(unittest.TestCase):
    def test_sync_refuses_to_change_an_existing_pgo_tree_implicitly(self):
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary).resolve()
            configured(work / 'chromium/src')
            (work / 'depot_tools/.git').mkdir(parents=True)
            with ExitStack() as stack:
                run = stack.enter_context(patch.object(engine, 'run'))
                stack.enter_context(patch.object(engine, 'output', lambda _, cwd=None: engine.DEFAULT_PIN.depot_commit
                                                  if cwd == work / 'depot_tools' else engine.DEFAULT_PIN.cef_commit))
                stack.enter_context(patch.object(engine, 'check_chromium_checkout'))
                stack.enter_context(patch.object(engine, 'patch_series'))
                stack.enter_context(patch.object(engine, 'upstream_chromium_patches', return_value=[]))
                stack.enter_context(patch.object(engine.platform, 'system', return_value='Darwin'))
                stack.enter_context(patch.object(engine.platform, 'machine', return_value='arm64'))
                stack.enter_context(patch.object(sys, 'argv', ['engine', '--work-dir', str(work), '--mode', 'sync']))
                with self.assertRaisesRegex(SystemExit, 'preflighted'):
                    engine.main()
                run.assert_not_called()

    def test_build_preflight_and_native_test_modes_use_the_same_pgo_output(self):
        for mode in ['build', 'preflight', 'history-tests', 'package-tests']:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as temporary:
                work = Path(temporary).resolve()
                chromium = work / 'chromium/src'
                (chromium / '.git').mkdir(parents=True)
                (work / 'depot_tools/.git').mkdir(parents=True)
                (chromium / 'cef').mkdir()
                pgo = configured(chromium)
                calls = []
                with ExitStack() as stack:
                    stack.enter_context(patch.object(engine, 'run', lambda args, **_: calls.append([str(x) for x in args])))
                    stack.enter_context(patch.object(engine, 'output', lambda _, cwd=None: engine.DEFAULT_PIN.depot_commit
                                                      if cwd == work / 'depot_tools' else engine.DEFAULT_PIN.cef_commit))
                    stack.enter_context(patch.object(engine, 'check_chromium_checkout'))
                    stack.enter_context(patch.object(engine, 'patch_series'))
                    stack.enter_context(patch.object(engine, 'upstream_chromium_patches', return_value=[]))
                    v8_profiles = stack.enter_context(patch.object(
                        engine, 'ensure_v8_profiles', return_value={'version': 'fixture', 'revision': 'fixture'}))
                    stack.enter_context(patch.object(engine.platform, 'system', return_value='Darwin'))
                    stack.enter_context(patch.object(engine.platform, 'machine', return_value='arm64'))
                    stack.enter_context(patch.object(sys, 'argv', ['engine', '--work-dir', str(work), '--mode', mode]))
                    engine.main()
                if mode == 'build':
                    v8_profiles.assert_called_once_with(chromium)
                else:
                    v8_profiles.assert_not_called()
                ninjas = [c for c in calls if str(chromium / 'third_party/ninja/ninja') in c]
                self.assertTrue(ninjas)
                self.assertTrue(all(c[c.index('-C') + 1] == str(pgo) for c in ninjas))
                self.assertFalse(any('--force-build' in c for c in calls))
                self.assertEqual([p.name for p in (chromium / 'out').iterdir()], [PGO])
                if mode == 'history-tests':
                    self.assertTrue(any(c[0] == str(pgo / 'taiga_history_import_tests') for c in calls))
                if mode == 'package-tests':
                    self.assertTrue(any(c[0] == str(pgo / 'taiga_crx_file_tests') for c in calls))

    def test_ambiguous_output_stops_before_patching_and_releases_the_engine_lock(self):
        import fcntl
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary).resolve()
            configured(work / 'chromium/src')
            configured(work / 'chromium/src', NORMAL)
            with patch.object(engine.platform, 'system', return_value='Darwin'), \
                 patch.object(engine.platform, 'machine', return_value='arm64'), \
                 patch.object(sys, 'argv', ['engine', '--work-dir', str(work), '--mode', 'package']), \
                 patch.object(engine, 'run') as run, patch.object(engine, 'patch_series') as apply:
                with self.assertRaisesRegex(SystemExit, 'Ambiguous'):
                    engine.main()
                run.assert_not_called()
                apply.assert_not_called()
            with (work / 'taiga-engine.lock').open('a+') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_package_uses_pgo_for_link_gn_framework_and_distribution(self):
        self.check_packaging_mode('package')

    def test_all_reuses_verified_pgo_without_implicit_source_synchronization(self):
        self.check_packaging_mode('all')

    def test_incompatible_download_checkpoint_schema_stops_before_distribution(self):
        self.check_packaging_mode('package', reject_schema=True)

    def check_packaging_mode(self, mode, *, reject_schema=False):
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary).resolve()
            chromium = work / 'chromium/src'
            chromium.mkdir(parents=True)
            (chromium / '.git').mkdir()
            (work / 'depot_tools/.git').mkdir(parents=True)
            cef = chromium / 'cef'
            cef.mkdir()
            pgo = configured(chromium)
            framework = pgo / 'cefclient.app/Contents/Frameworks' / engine.FRAMEWORK
            framework.parent.mkdir(parents=True)
            framework.write_bytes(b'owned selected framework')
            sdk = cef / 'binary_distrib/owned_minimal'
            binary = sdk / 'Release' / engine.FRAMEWORK
            binary.parent.mkdir(parents=True)
            binary.write_bytes(framework.read_bytes())
            calls = []

            def run(arguments, **kwargs):
                command = [str(x) for x in arguments]
                calls.append(command)
                if reject_schema and str(engine.SOURCE / 'Tests/check_download_checkpoint_schema.py') in command:
                    raise subprocess.CalledProcessError(7, command)

            def output(arguments, cwd=None):
                return engine.DEFAULT_PIN.depot_commit if cwd == work / 'depot_tools' else engine.DEFAULT_PIN.cef_commit

            def manifest(pin, gn, built):
                self.assertEqual(gn, pgo / 'args.gn')
                self.assertEqual(built, framework)
                return {'verified': False, 'frameworkSHA256': engine.sha(framework)}

            with ExitStack() as stack:
                for name, replacement in [('run', run), ('output', output), ('check_chromium_checkout', lambda *_: None),
                                          ('patch_series', lambda *_: None), ('upstream_chromium_patches', lambda *_: []),
                                          ('ready_sdks', lambda *_: [sdk]), ('manifest_for_build', manifest),
                                          ('ensure_v8_profiles', lambda *_: {'version': 'fixture', 'revision': 'fixture'})]:
                    stack.enter_context(patch.object(engine, name, replacement))
                stack.enter_context(patch.object(engine.platform, 'system', return_value='Darwin'))
                stack.enter_context(patch.object(engine.platform, 'machine', return_value='arm64'))
                stack.enter_context(patch.object(sys, 'argv', ['build_codec_engine.py', '--work-dir', str(work), '--mode', mode]))
                if reject_schema:
                    with self.assertRaises(subprocess.CalledProcessError):
                        engine.main()
                else:
                    engine.main()
            ninjas = [c for c in calls if str(chromium / 'third_party/ninja/ninja') in c]
            self.assertTrue(ninjas)
            self.assertTrue(all(c[c.index('-C') + 1] == str(pgo) for c in ninjas))
            distribution = [c for c in calls if str(cef / 'tools/make_distrib.py') in c]
            schema = [c for c in calls if str(engine.SOURCE / 'Tests/check_download_checkpoint_schema.py') in c]
            self.assertEqual(len(schema), 1)
            self.assertEqual(schema[0][schema[0].index('--protoc') + 1], str(pgo / 'protoc'))
            self.assertEqual(schema[0][schema[0].index('--proto-root') + 1], str(chromium))
            if reject_schema:
                self.assertFalse(distribution, 'A broken checkpoint schema reached SDK distribution')
                self.assertFalse((sdk / 'taiga-engine.json').exists())
                return
            self.assertEqual(len(distribution), 1)
            self.assertLess(calls.index(schema[0]), calls.index(distribution[0]))
            self.assertIn('--release-build-dir=' + PGO, distribution[0])
            self.assertFalse(any('--force-distrib' in c for c in calls), 'Legacy distribution selects the wrong output')
            self.assertFalse(any(str(engine.SOURCE / 'Vendor/cef-automate-git.py') in c for c in calls),
                             'A configured PGO tree must not enter implicit source/configuration updates')
            self.assertFalse(list(cef.glob('binary_distrib/*.tar.bz2')), 'Default maintenance must not duplicate the SDK archive')
            self.assertFalse((chromium / 'out' / NORMAL).exists())
            self.assertFalse(json.loads((sdk / 'taiga-engine.json').read_bytes())['verified'])


# Independent excerpts from CEF's unmodified make_distrib.py. Unused bodies are
# omitted; the patch must still fit the real option/main control-flow contexts.
DISTRIBUTION_BASE = '''import os
from optparse import OptionParser

def create_option_parser():
  parser = OptionParser()
  parser.add_option(
      '--output-dir',
      dest='outputdir',
      metavar='DIR',
      help='output directory [required]')
  parser.add_option(
      '--distrib-subdir',
      dest='distribsubdir',
      help='name of the subdirectory for the distribution',
      default='')
  return parser

def get_distribution_mode(options):
  return 'standard'


def get_output_name(cef_version, platform, platform_arch, mode, options):
  output_dir_base = 'cef_binary_' + cef_version
  if options.distribsubdir == '':
    return output_dir_base
  return output_dir_base

def main(argv=None):
  archive_dirs = []

  platform_arch, binary_arch, build_dir_suffix = get_architecture(options)
  mode = get_distribution_mode(options)
  output_dir_base, output_dir_name = get_output_name(
      cef_ver, platform, platform_arch, mode, options)

  if not mode.endswith('symbols'):
    output_dir = create_output_dir(output_dir_name, options.outputdir)

  # read the variables list from the manually edited cef_paths2.gypi file
  cef_paths2 = eval_file(os.path.join(cef_dir, 'cef_paths2.gypi'))
  cef_paths2 = cef_paths2['variables']

  # Determine the build directory paths.
  out_dir = os.path.join(src_dir, 'out')
  build_dir_debug = os.path.join(out_dir, 'Debug' + build_dir_suffix)
  build_dir_release = os.path.join(out_dir, 'Release' + build_dir_suffix)

  if not mode.endswith('symbols'):
    # Transfer the about_credits.html file.
    # Debug and Release build should be the same so grab whichever exists.
    rel_path = os.path.join('gen', 'components', 'resources', 'about_credits.html')
'''


class DistributionOutputDeltaTests(unittest.TestCase):
    def load_helper(self, root):
        native = root / 'tools/make_distrib.py'
        native.parent.mkdir()
        native.write_text(DISTRIBUTION_BASE)
        import subprocess
        result = subprocess.run(['git', 'apply', str(engine.SOURCE / 'Vendor/cef-taiga-build-output.patch')],
                                cwd=root, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        parsed = ast.parse(native.read_text())
        wanted = [n for n in parsed.body if isinstance(n, ast.FunctionDef) and n.name == 'get_build_directories']
        self.assertEqual(len(wanted), 1)
        namespace = {'os': os}
        exec(compile(ast.Module(body=wanted, type_ignores=[]), str(native), 'exec'), namespace)
        # Input validation must happen before the first distribution mutation.
        main = next(n for n in parsed.body if isinstance(n, ast.FunctionDef) and n.name == 'main')
        calls = [n for n in ast.walk(main) if isinstance(n, ast.Call) and isinstance(n.func, ast.Name)]
        self.assertLess(next(n.lineno for n in calls if n.func.id == 'get_build_directories'),
                        next(n.lineno for n in calls if n.func.id == 'create_output_dir'))
        return namespace['get_build_directories']

    def test_explicit_pgo_keeps_all_packaging_inputs_in_the_selected_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            helper = self.load_helper(root)
            pgo = configured(root)
            debug, release = helper(str(root), 'mac', 'arm64', '_GN_arm64',
                                    SimpleNamespace(releasebuilddir=PGO, minimal=True))
            self.assertEqual((Path(debug), Path(release)), (pgo, pgo))

    def test_legacy_default_retains_upstream_directory_behavior(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            helper = self.load_helper(root)
            debug, release = helper(str(root), 'mac', 'arm64', '_GN_arm64',
                                    SimpleNamespace(releasebuilddir=None, minimal=False))
            self.assertEqual((Path(debug), Path(release)), (root / 'out/Debug_GN_arm64', root / 'out' / NORMAL))

    def test_invalid_paths_configuration_architecture_and_mode_fail_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            helper = self.load_helper(root)
            for name, platform, arch, minimal in [('../escape', 'mac', 'arm64', True),
                    (PGO, 'linux', 'arm64', True), (PGO, 'mac', '64', True),
                    (PGO, 'mac', 'arm64', False), (PGO, 'mac', 'arm64', True)]:
                with self.subTest(name=name, platform=platform, arch=arch, minimal=minimal), self.assertRaises(ValueError):
                    helper(str(root), platform, arch, '_GN_arm64', SimpleNamespace(releasebuilddir=name, minimal=minimal))
            self.assertFalse((root / 'out').exists())

    def test_symlinked_configuration_or_release_output_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            helper = self.load_helper(root)
            pgo = configured(root)
            external = root / 'other.gn'
            (pgo / 'args.gn').rename(external)
            (pgo / 'args.gn').symlink_to(external)
            with self.assertRaises(ValueError):
                helper(str(root), 'mac', 'arm64', '_GN_arm64', SimpleNamespace(releasebuilddir=PGO, minimal=True))


if __name__ == '__main__':
    unittest.main()
