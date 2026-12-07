"""Service Worker identities and opaque user records across native schema 2."""
from pathlib import Path
import os
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import merge_service_workers as storage


def integer(value):
    result = bytearray()
    while value > 127:
        result.append((value & 127) | 128)
        value >>= 7
    result.append(value)
    return bytes(result)


def text(field, value):
    return integer(field * 8 + 2) + integer(len(value)) + value


def worker(origin, reg, ver, resource):
    scope = origin.split(b'^')[0]
    regid, verid, resid = [str(i).encode() for i in (reg, ver, resource)]
    metadata = (b'\x08' + integer(reg) + text(2, scope) + text(3, scope + b'worker.js') +
                b'\x20' + integer(ver) + b'\x28\x01\x30\x01\x38\x00')
    return {b'INITDATA_DB_VERSION':b'2', b'INITDATA_NEXT_REGISTRATION_ID':str(reg+1).encode(),
            b'INITDATA_NEXT_VERSION_ID':str(ver+1).encode(), b'INITDATA_NEXT_RESOURCE_ID':str(resource+1).encode(),
            b'INITDATA_UNIQUE_ORIGIN:' + origin:b'', b'REG:' + origin + b'\0' + regid:metadata,
            b'REGID_TO_ORIGIN:' + regid:origin,
            b'RES:' + verid + b'\0' + resid:b'\x08' + integer(resource) + text(2, scope + b'worker.js'),
            b'REG_USER_DATA:' + regid + b'\0opaque':b'private fixture\0\xff',
            b'REG_HAS_USER_DATA:opaque\0' + regid:b''}


def combined(*groups):
    result = {}
    counters = (b'INITDATA_NEXT_REGISTRATION_ID', b'INITDATA_NEXT_VERSION_ID', b'INITDATA_NEXT_RESOURCE_ID')
    for group in groups:
        for key, value in group.items():
            if key in counters and key in result:
                result[key] = str(max(int(value), int(result[key]))).encode()
            else:
                result[key] = value
    return result


class ServiceWorkerMergeTests(unittest.TestCase):
    def test_source_extension_worker_cannot_replace_the_installed_targets_corrected_code(self):
        extension = b'chrome-extension://abcdefghijklmnopabcdefghijklmnop/'
        source_extension = worker(extension, 70, 71, 72)
        installed_extension = worker(extension, 1, 2, 3)
        website = worker(b'https://source.invalid/', 40, 41, 42)
        actual, proof = storage.merge_records(combined(source_extension, website), installed_extension)
        index = storage.analyze(actual)
        self.assertEqual(index.registrations, {1:extension, 40:b'https://source.invalid/'})
        for key, value in installed_extension.items():
            if key not in storage.COUNTERS:
                self.assertEqual(actual[key], value)
        self.assertEqual(proof['sourceResources'], [42])
        self.assertEqual(proof['retainedResources'], [3])
        self.assertEqual(proof['sourceRegistrations'], 1)

    def test_source_extension_worker_is_not_installed_without_a_target_package(self):
        extension = worker(b'chrome-extension://abcdefghijklmnopabcdefghijklmnop/', 40, 41, 42)
        actual, proof = storage.merge_records(extension, {})
        self.assertEqual(storage.analyze(actual).registrations, {})
        self.assertEqual(proof['sourceResources'], [])
        self.assertEqual(proof['sourceRegistrations'], 0)

    def test_ignored_source_browser_worker_cannot_collide_with_an_independent_website(self):
        extension = worker(b'chrome-extension://abcdefghijklmnopabcdefghijklmnop/', 1, 2, 3)
        website = worker(b'https://target.invalid/', 1, 2, 3)
        actual, proof = storage.merge_records(extension, website)
        self.assertEqual(storage.analyze(actual).registrations, {1:b'https://target.invalid/'})
        self.assertEqual(proof['retainedResources'], [3])

    def test_excluded_extension_metadata_is_still_validated_before_any_transfer(self):
        extension = worker(b'chrome-extension://abcdefghijklmnopabcdefghijklmnop/', 1, 2, 3)
        extension[b'REGID_TO_ORIGIN:1'] = b'https://wrong.invalid/'
        with self.assertRaisesRegex(RuntimeError, 'registration index'):
            storage.merge_records(extension, {})

    def test_source_replaces_complete_matching_registration_and_retains_independent_partition(self):
        key = b'https://shared.invalid/'
        source = worker(key, 40, 41, 42)
        previous = worker(key, 1, 2, 3)
        partition = worker(key + b'^0https://other.invalid', 4, 5, 6)
        baseline = combined(previous, partition)
        actual, proof = storage.merge_records(source, baseline)
        for group in (source, partition):
            for key, value in group.items():
                if not key.startswith(b'INITDATA_NEXT_'):
                    self.assertEqual(actual[key], value)
        for key in previous:
            if key.startswith((b'REG:', b'RESID:', b'RES:', b'REG_USER_DATA:', b'REG_HAS_USER_DATA:', b'REGID_TO_ORIGIN:')):
                self.assertNotIn(key, actual)
        self.assertEqual(actual[b'INITDATA_NEXT_RESOURCE_ID'], b'43')
        self.assertEqual(proof['sourceResources'], [42])
        self.assertEqual(proof['retainedResources'], [6])
        self.assertEqual(proof['retainedRegistrations'], 1)

    def test_resource_identifier_collision_refuses_cross_site_script_replacement(self):
        source = worker(b'https://source.invalid/', 40, 41, 9)
        baseline = worker(b'https://target.invalid/', 1, 2, 9)
        with self.assertRaisesRegex(RuntimeError, 'identifier collision'):
            storage.merge_records(source, baseline)

    def test_registration_identifier_collision_refuses_cross_site_user_data_replacement(self):
        with self.assertRaisesRegex(RuntimeError, 'identifier collision'):
            storage.merge_records(worker(b'https://source.invalid/', 1, 40, 41),
                                  worker(b'https://target.invalid/', 1, 2, 3))

    def test_stale_gc_records_cannot_delete_other_browser_active_resources(self):
        source = worker(b'https://source.invalid/', 40, 41, 42)
        source[b'PRES:3'] = b''
        baseline = worker(b'https://target.invalid/', 1, 2, 3)
        baseline[b'URES:42'] = b''
        baseline[b'INITDATA_NEXT_RESOURCE_ID'] = b'43'
        result, proof = storage.merge_records(source, baseline)
        self.assertNotIn(b'PRES:3', result)
        self.assertNotIn(b'URES:42', result)
        self.assertEqual(proof['discardedPendingGC'], 2)

    def test_unknown_schema_row_is_not_silently_skipped(self):
        source = worker(b'https://source.invalid/', 40, 41, 42)
        source[b'FUTURE_METADATA'] = b'unknown'
        with self.assertRaisesRegex(RuntimeError, 'schema'):
            storage.merge_records(source, {})

    def test_registration_reverse_index_must_match_its_origin(self):
        source = worker(b'https://source.invalid/', 40, 41, 42)
        source[b'REGID_TO_ORIGIN:40'] = b'https://other.invalid/'
        with self.assertRaisesRegex(RuntimeError, 'registration index'):
            storage.merge_records(source, {})

    def test_counter_cannot_reuse_existing_resource_id(self):
        source = worker(b'https://source.invalid/', 40, 41, 42)
        source[b'INITDATA_NEXT_RESOURCE_ID'] = b'42'
        with self.assertRaisesRegex(RuntimeError, 'counter'):
            storage.merge_records(source, {})

    def test_empty_source_retains_destination_and_opaque_records_exactly(self):
        baseline = worker(b'https://target.invalid/', 1, 2, 3)
        actual, proof = storage.merge_records({}, baseline)
        self.assertEqual(actual, baseline)
        self.assertEqual(proof['sourceRegistrations'], 0)


@unittest.skipUnless(os.environ.get('TAIGA_LEVELDB_SNAPSHOT_TOOL'), 'Build the pinned native snapshot tool')
class NativeSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.tool = Path(os.environ['TAIGA_LEVELDB_SNAPSHOT_TOOL'])

    def test_binary_registration_metadata_and_user_values_roundtrip(self):
        rows = worker(b'https://fixture.invalid/', 1, 2, 3)
        storage.write_database(self.tool, self.root / 'db', rows)
        self.assertEqual(storage.database_rows(self.tool, self.root / 'db'), rows)

    def test_existing_database_cannot_be_overwritten(self):
        rows = worker(b'https://fixture.invalid/', 1, 2, 3)
        storage.write_database(self.tool, self.root / 'db', rows)
        with self.assertRaisesRegex(RuntimeError, 'write verification failed'):
            storage.write_database(self.tool, self.root / 'db', {b'bad':b'overwrite'})
        self.assertEqual(storage.database_rows(self.tool, self.root / 'db'), rows)

    def test_truncated_binary_input_never_reports_success(self):
        process = subprocess.run([self.tool, 'write', self.root / 'db'], input=b'\x10\x00\x00\x00short',
                                 capture_output=True)
        self.assertNotEqual(process.returncode, 0)
        self.assertFalse(process.stdout)

    def test_duplicate_keys_are_refused(self):
        field = lambda data: len(data).to_bytes(4, 'little') + data
        payload = (field(b'key') + field(b'first') + field(b'key') + field(b'second'))
        process = subprocess.run([self.tool, 'write', self.root / 'db'], input=payload, capture_output=True)
        self.assertNotEqual(process.returncode, 0)
        self.assertFalse(process.stdout)


if __name__ == '__main__':
    unittest.main()
