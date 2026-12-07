import hashlib
import pathlib
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'Scripts'))
import engine_manifest


def signed_framework(payload, signature):
    header = struct.pack('<8I', 0xFEEDFACF, 0x0100000C, 0, 6, 2, 88, 0, 0)
    segment = struct.pack('<II16sQQQQIIII', 0x19, 72, b'__LINKEDIT', 0x1000,
                          0x4000 * len(signature), 120, len(payload) + len(signature), 1, 1, 0, 0)
    signing = struct.pack('<4I', 0x1D, 16, 120 + len(payload), len(signature))
    return header + segment + signing + payload + signature


class EnginePayloadTests(unittest.TestCase):
    def setUp(self):
        self.path = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory())) / 'framework'

    def digest(self, content):
        self.path.write_bytes(content)
        return engine_manifest.framework_payload_sha256(self.path)

    def test_codesign_can_resize_only_signature_metadata(self):
        self.assertEqual(self.digest(signed_framework(b'payload', b'one')),
                         self.digest(signed_framework(b'payload', b'new signature')))

    def test_different_payload_is_not_accepted(self):
        self.assertNotEqual(self.digest(signed_framework(b'payload', b'one')),
                            self.digest(signed_framework(b'changed', b'one')))

    def test_signature_cannot_exclude_data_before_the_load_commands(self):
        content = bytearray(signed_framework(b'payload', b'one'))
        struct.pack_into('<II', content, 112, 116, len(content) - 116)
        with self.assertRaises(ValueError):
            self.digest(content)

    def test_acceptance_is_bound_to_resource_packs_and_executable(self):
        binary = signed_framework(b'payload', b'signature')
        payload = self.digest(binary)
        resources = self.path.parent / 'Resources'
        resources.mkdir()
        pack = resources / 'resources.pak'
        pack.write_bytes(b'tested resources')
        manifest = {
            'frameworkSHA256': hashlib.sha256(binary).hexdigest(),
            'verified': True,
            'nativePlaybackVerified': True,
            'nativeAcceptance': {
                'applicationBuild': 229,
                'applicationCDHash': '1' * 40,
                'payloadSHA256': payload,
                'resourcePacksSHA256': engine_manifest.framework_resource_packs_sha256(self.path),
                'codecCases': list(engine_manifest.NATIVE_CODEC_CASES),
                'extensionAfterRestart': True,
                'extensionManager': True,
            },
        }
        engine_manifest.validate_engine_manifest(manifest, self.path, self.path.parent)
        pack.write_bytes(b'different resources')
        with self.assertRaisesRegex(ValueError, 'acceptance evidence'):
            engine_manifest.validate_engine_manifest(manifest, self.path, self.path.parent)
