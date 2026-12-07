import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from import_app_links import merge_app_links


class AppLinkImportTests(unittest.TestCase):
    def test_unbound_source_choices_and_existing_target_decisions(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source, target = root / 'Preferences', root / 'app-links-personal.json'
            first, second = 'https://open.example.test', 'https://other.example.test:8443'
            source.write_text(json.dumps({'protocol_handler': {'allowed_origin_protocol_pairs': {
                first: {'tg': True, 'mailto': True, 'file': True, 'disabled': False},
                second: {'fixture': True},
                'https://user@example.test': {'fixture': True},
                'https://example.test/path': {'fixture': True},
                'http://insecure.example.test': {'fixture': True},
            }}}))
            target.write_text(json.dumps({first: {'tg': {'state': 'reset'}}}))
            source.chmod(0o600)
            target.chmod(0o600)
            before, origin = target.read_bytes(), source.read_bytes()
            expected = {'add': 2, 'keepSame': 0, 'keepDifferent': 1, 'unsupported': 5}
            self.assertEqual(merge_app_links(source, target), expected)
            self.assertEqual(target.read_bytes(), before)
            self.assertEqual(merge_app_links(source, target, apply=True), expected)
            self.assertEqual(json.loads(target.read_bytes()), {
                first: {'tg': {'state': 'reset'}, 'mailto': {'state': 'imported'}},
                second: {'fixture': {'state': 'imported'}},
            })
            self.assertEqual(source.read_bytes(), origin)
            self.assertEqual(merge_app_links(source, target)['keepSame'], 2)

    def test_first_import_never_writes_native_protocol_approvals(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source, target = root / 'Preferences', root / 'app-links-personal.json'
            source.write_text('{"protocol_handler":{"allowed_origin_protocol_pairs":{"https://fixture.test":{"fixture":true}}}}')
            source.chmod(0o600)
            self.assertEqual(merge_app_links(source, target, apply=True)['add'], 1)
            self.assertEqual(json.loads(target.read_bytes()), {'https://fixture.test': {'fixture': {'state': 'imported'}}})
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)


if __name__ == '__main__':
    unittest.main()
