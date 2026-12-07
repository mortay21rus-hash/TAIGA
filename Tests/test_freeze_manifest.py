"""Lifecycle freezing must be bound to its exact native overlay and acceptance."""
import hashlib
from pathlib import Path
import tempfile
import unittest

import test_engine_manifest as prior
from test_engine_payload import signed_framework

m = prior.manifest_module


class FreezeManifestTests(unittest.TestCase):
    def fixture(self, root, verified=False):
        binary, manifest = prior.EngineManifestTests().fixture(root)
        for name, key in [('cef-taiga-retained-discard.patch', 'retainedTabDiscardPatchSHA256'),
                          ('cef-taiga-memory-frames.patch', 'memoryFramesPatchSHA256'),
                          ('chromium-taiga-memory-state-flush.patch', 'memoryStateFlushPatchSHA256'),
                          ('cef-taiga-freeze-lifecycle.patch', 'freezeLifecyclePatchSHA256')]:
            p = root / 'Vendor' / name
            p.write_bytes(name.encode())
            manifest[key] = hashlib.sha256(p.read_bytes()).hexdigest()
        manifest['features'].update(retainedTabDiscard=True, singleEntryRetainedDiscard=True,
                                    allFrameMemoryInspection=True, lifecycleHandlerFreeze=True)
        if verified:
            binary.write_bytes(signed_framework(b'engine', b'owned signature'))
            manifest['frameworkSHA256'] = hashlib.sha256(binary.read_bytes()).hexdigest()
            resources = binary.parent / 'Resources'
            resources.mkdir()
            (resources / 'resources.pak').write_bytes(b'owned resources')
            manifest.update(verified=True, nativePlaybackVerified=True, nativeAcceptance={
                'applicationBuild': 342, 'applicationCDHash': 'a' * 40,
                'codecCases': list(m.NATIVE_CODEC_CASES), 'extensionAfterRestart': True,
                'extensionManager': True, 'retainedMemory': True, 'singleEntryRetainedMemory': True,
                'allFrameMemory': True, 'payloadSHA256': m.framework_payload_sha256(binary),
                'resourcePacksSHA256': m.framework_resource_packs_sha256(binary)})
        return binary, manifest

    def test_lifecycle_freeze_requires_authoritative_frame_inspection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary, manifest = self.fixture(root)
            manifest['features']['allFrameMemoryInspection'] = False
            with self.assertRaisesRegex(ValueError, 'requires all-frame memory inspection'):
                m.validate_engine_manifest(manifest, binary, root)

    def test_lifecycle_freeze_requires_patch_binding(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary, manifest = self.fixture(root)
            manifest.pop('freezeLifecyclePatchSHA256')
            with self.assertRaisesRegex(ValueError, 'freezeLifecyclePatchSHA256'):
                m.validate_engine_manifest(manifest, binary, root)

    def test_changed_freeze_policy_rejects_sdk(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary, manifest = self.fixture(root)
            m.validate_engine_manifest(manifest, binary, root)
            (root / 'Vendor/cef-taiga-freeze-lifecycle.patch').write_bytes(b'changed native policy')
            with self.assertRaisesRegex(ValueError, 'cef-taiga-freeze-lifecycle.patch'):
                m.validate_engine_manifest(manifest, binary, root)

    def test_verified_freeze_requires_specific_real_native_acceptance(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary, manifest = self.fixture(root, verified=True)
            with self.assertRaisesRegex(ValueError, 'requires native freeze lifecycle acceptance'):
                m.validate_engine_manifest(manifest, binary, root)
            manifest['nativeAcceptance']['freezeLifecycle'] = True
            m.validate_engine_manifest(manifest, binary, root)

    def test_older_sdk_without_new_feature_remains_supported(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary, manifest = self.fixture(root)
            manifest['features'].pop('lifecycleHandlerFreeze')
            manifest.pop('freezeLifecyclePatchSHA256')
            (root / 'Vendor/cef-taiga-freeze-lifecycle.patch').unlink()
            m.validate_engine_manifest(manifest, binary, root)


if __name__ == '__main__':
    unittest.main()
