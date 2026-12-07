"""Dynamic-frame freezing requires its exact overlay, parents and native gate."""
import hashlib
from pathlib import Path
import tempfile
import unittest

import test_freeze_manifest as prior

m = prior.m


class DynamicFrameFreezeManifestTests(unittest.TestCase):
    def fixture(self, root, verified=False):
        binary, manifest = prior.FreezeManifestTests().fixture(root, verified)
        patch = root / 'Vendor/cef-taiga-dynamic-frame-freeze.patch'
        patch.write_bytes(b'owned dynamic-frame policy')
        manifest['dynamicFrameFreezePatchSHA256'] = hashlib.sha256(patch.read_bytes()).hexdigest()
        manifest['features']['dynamicFrameFreeze'] = True
        if verified:
            manifest['nativeAcceptance']['freezeLifecycle'] = True
        return binary, manifest

    def test_dynamic_freeze_requires_lifecycle_guard_support(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary, manifest = self.fixture(root)
            manifest['features']['lifecycleHandlerFreeze'] = False
            with self.assertRaisesRegex(ValueError, 'Dynamic-frame freezing requires lifecycle'):
                m.validate_engine_manifest(manifest, binary, root)

    def test_dynamic_freeze_requires_patch_identity(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary, manifest = self.fixture(root)
            manifest.pop('dynamicFrameFreezePatchSHA256')
            with self.assertRaisesRegex(ValueError, 'dynamicFrameFreezePatchSHA256'):
                m.validate_engine_manifest(manifest, binary, root)

    def test_changed_dynamic_policy_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary, manifest = self.fixture(root)
            m.validate_engine_manifest(manifest, binary, root)
            (root / 'Vendor/cef-taiga-dynamic-frame-freeze.patch').write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'cef-taiga-dynamic-frame-freeze.patch'):
                m.validate_engine_manifest(manifest, binary, root)

    def test_verified_dynamic_freeze_requires_specific_native_acceptance(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary, manifest = self.fixture(root, verified=True)
            with self.assertRaisesRegex(ValueError, 'native dynamic-frame freeze acceptance'):
                m.validate_engine_manifest(manifest, binary, root)
            manifest['nativeAcceptance']['dynamicFrameFreeze'] = True
            m.validate_engine_manifest(manifest, binary, root)

    def test_older_sdk_without_dynamic_freeze_remains_supported(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary, manifest = self.fixture(root)
            manifest['features'].pop('dynamicFrameFreeze')
            manifest.pop('dynamicFrameFreezePatchSHA256')
            (root / 'Vendor/cef-taiga-dynamic-frame-freeze.patch').unlink()
            m.validate_engine_manifest(manifest, binary, root)


if __name__ == '__main__':
    unittest.main()
