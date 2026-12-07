"""Real native partition decisions for a subsequent website-data transfer."""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from merge_service_workers import database_rows, write_database
from merge_local_storage import merge_recent_missing

TOOL = os.environ.get('TAIGA_LOCAL_STORAGE_MERGE_TOOL')
SNAPSHOT = os.environ.get('TAIGA_LEVELDB_SNAPSHOT_TOOL')


def area(origin, values, generation=b'1'):
    result = {b'META:' + origin: generation, b'METAACCESS:' + origin: generation}
    result.update({b'_' + origin + b'\0' + name: value for name, value in values.items()})
    return result


def rows(*areas):
    result = {b'VERSION': b'1'}
    for group in areas:
        assert not (result.keys() & group.keys())
        result.update(group)
    return result


@unittest.skipUnless(TOOL and SNAPSHOT, 'Requires pinned native LocalStorageMerge and LevelDBSnapshot')
class NativeLocalStorageDeltaTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()

    def exercise(self, previous, source, baseline, *, audit=False, succeeds=True, legacy=False):
        folders = [self.root / name for name in ('previous', 'source', 'baseline')]
        for folder, data in zip(folders, (previous, source, baseline)):
            write_database(Path(SNAPSHOT), folder, data)
        destination = self.root / 'merged'
        if not audit:
            shutil.copytree(folders[2], destination)
        arguments = ([TOOL, *map(str, folders[1:])] if legacy else
                     [TOOL, '--audit-three-way' if audit else '--three-way', *map(str, folders)])
        if not audit:
            arguments.append(str(destination))
        completed = subprocess.run(arguments, capture_output=True, timeout=30)
        if not succeeds:
            self.assertNotEqual(completed.returncode, 0)
            self.assertEqual(database_rows(Path(SNAPSHOT), destination), baseline)
            return None, None
        self.assertEqual(completed.returncode, 0, completed.stderr.decode())
        proof = json.loads(completed.stdout)
        self.assertTrue(proof['verified'])
        for folder, data in zip(folders, (previous, source, baseline)):
            self.assertEqual(database_rows(Path(SNAPSHOT), folder), data)
        return None if audit else database_rows(Path(SNAPSHOT), destination), proof

    def test_source_only_change_replaces_its_complete_partition_and_metadata(self):
        origin = b'https://shared.invalid/'
        old = area(origin, {b'key': b'old', b'obsolete': b'remove'})
        new = area(origin, {b'key': b'new'}, b'2')
        independent = area(b'https://target.invalid/', {b'own': b'keep'})
        result, proof = self.exercise(rows(old), rows(new), rows(old, independent))
        self.assertEqual(result, rows(new, independent))
        self.assertEqual(proof['appliedPartitions'], 1)

    def test_existing_full_import_mode_stays_compatible(self):
        origin = b'https://shared.invalid/'
        source = area(origin, {b'key': b'source'})
        current = area(origin, {b'key': b'target', b'obsolete': b'remove'})
        independent = area(b'https://target.invalid/', {b'key': b'keep'})
        result, proof = self.exercise(rows(), rows(source), rows(current, independent), legacy=True)
        self.assertEqual(result, rows(source, independent))
        self.assertEqual(proof['sourcePartitions'], 1)

    def test_conflicting_destination_partition_is_retained_in_its_entirety(self):
        origin = b'https://shared.invalid/'
        old = area(origin, {b'key': b'old'})
        new = area(origin, {b'key': b'source'}, b'2')
        current = area(origin, {b'key': b'own', b'local': b'preserve'}, b'3')
        result, proof = self.exercise(rows(old), rows(new), rows(current))
        self.assertEqual(result, rows(current))
        self.assertEqual(proof['conflictingPartitionsRetained'], 1)
        self.assertEqual(proof['appliedPartitions'], 0)

    def test_new_source_partition_is_added_without_replacing_independent_data(self):
        new = area(b'https://new.invalid/', {b'key': b'new'})
        current = area(b'https://target.invalid/', {b'key': b'own'})
        result, proof = self.exercise(rows(), rows(new), rows(current))
        self.assertEqual(result, rows(new, current))
        self.assertEqual(proof['newPartitionsApplied'], 1)

    def test_destination_deletion_is_not_recreated_from_a_new_source_change(self):
        origin = b'https://removed.invalid/'
        result, proof = self.exercise(rows(area(origin, {b'key': b'old'})),
            rows(area(origin, {b'key': b'new'})), rows())
        self.assertEqual(result, rows())
        self.assertEqual(proof['conflictingPartitionsRetained'], 1)

    def test_source_deletion_does_not_delete_current_destination_data(self):
        old = area(b'https://old.invalid/', {b'key': b'old'})
        result, proof = self.exercise(rows(old), rows(), rows(old))
        self.assertEqual(result, rows(old))
        self.assertEqual(proof['removedSourcePartitionsRetained'], 1)

    def test_access_metadata_changes_do_not_roll_back_destination_values(self):
        origin = b'https://shared.invalid/'
        old = area(origin, {b'key': b'old'})
        source = area(origin, {b'key': b'old'}, b'2')
        current = area(origin, {b'key': b'own'}, b'3')
        result, proof = self.exercise(rows(old), rows(source), rows(current))
        self.assertEqual(result, rows(current))
        self.assertEqual(proof['appliedPartitions'], 0)

    def test_already_matching_source_keeps_destination_access_metadata(self):
        origin = b'https://shared.invalid/'
        source = area(origin, {b'key': b'new'}, b'2')
        current = area(origin, {b'key': b'new'}, b'3')
        result, proof = self.exercise(rows(area(origin, {b'key': b'old'})), rows(source), rows(current))
        self.assertEqual(result, rows(current))
        self.assertEqual(proof['alreadyMatchingPartitions'], 1)

    def test_exact_third_party_partition_stays_separate_and_browser_data_is_retained(self):
        first = area(b'https://shared.invalid/', {b'key': b'first'})
        third = area(b'https://shared.invalid/^0https://top.invalid', {b'key': b'third'})
        extension = b'chrome-extension://abcdefghijklmnopabcdefghijklmnop/'
        old = area(extension, {b'key': b'old'})
        source = area(extension, {b'key': b'new'})
        result, proof = self.exercise(rows(old), rows(source, third), rows(old, first))
        self.assertEqual(result, rows(old, first, third))
        self.assertEqual(proof['appliedPartitions'], 1)

    def test_dry_audit_writes_no_destination_and_no_values_in_report(self):
        secret = b'private-value-must-not-appear'
        result, proof = self.exercise(rows(), rows(area(b'https://source.invalid/', {b'key': secret})), rows(), audit=True)
        self.assertIsNone(result)
        self.assertFalse((self.root / 'merged').exists())
        self.assertNotIn(secret.decode(), json.dumps(proof))
        self.assertEqual(proof['selectedPartitions'], 1)
        self.assertEqual(proof['appliedPartitions'], 0)
        self.assertTrue(proof['auditOnly'])

    def test_recent_audit_compares_exact_partitions_without_emitting_site_data(self):
        recent = b'\x10\x01\x08\xe9\x07'  # Both write metadata fields, time 1001.
        old = b'\x08\xe8\x07\x10\x01'  # Exactly at the cutoff.
        shared = b'https://shared.invalid/'
        changed = b'https://changed.invalid/'
        partition = shared + b'^0https://top.invalid'
        source = rows(area(shared, {b'key': b'private-owned'}, recent),
                      area(changed, {b'key': b'from-source'}, recent),
                      area(partition, {b'key': b'partition-only'}, recent),
                      area(b'https://old.invalid/', {b'key': b'older'}, old),
                      area(b'https://invalid-metadata.invalid/', {b'key': b'owned'}, b'\x08\x80'))
        target = rows(area(shared, {b'key': b'private-owned'}, recent),
                      area(changed, {b'key': b'from-target'}, recent))
        folders = [self.root / name for name in ('source', 'target')]
        for folder, data in zip(folders, (source, target)):
            write_database(Path(SNAPSHOT), folder, data)
        completed = subprocess.run([TOOL, '--audit-recent', *map(str, folders), '1000'], capture_output=True, timeout=30)
        self.assertEqual(completed.returncode, 0, completed.stderr.decode())
        proof = json.loads(completed.stdout)
        self.assertEqual(proof['matchingPartitions'], 1)
        self.assertEqual(proof['missingTargetPartitions'], 1)
        self.assertEqual(proof['differentTargetPartitions'], 1)
        self.assertEqual(proof['differentWithRecentTargetWrites'], 1)
        self.assertEqual(proof['invalidWriteMetadata'], 1)
        self.assertNotIn(b'private-owned', completed.stdout)
        self.assertNotIn(shared, completed.stdout)
        for folder, data in zip(folders, (source, target)):
            self.assertEqual(database_rows(Path(SNAPSHOT), folder), data)

    def test_recent_merge_adds_only_an_absent_partition(self):
        recent = b'\x08\xe9\x07\x10\x01'
        old = b'\x08\xe8\x07\x10\x01'
        present = b'https://present.invalid/'
        empty = b'https://empty-target.invalid/'
        addition = area(b'https://new.invalid/', {b'local': b'owned'}, recent)
        source = rows(area(present, {b'value': b'new-source'}, recent),
                      area(empty, {b'value': b'was-removed'}, recent),
                      area(b'https://old.invalid/', {b'value': b'older'}, old), addition)
        target = rows(area(present, {b'value': b'keep-target'}, recent), area(empty, {}, recent))
        folders = [self.root / name for name in ('source', 'target')]
        for folder, data in zip(folders, (source, target)):
            write_database(Path(SNAPSHOT), folder, data)
        output = self.root / 'merged'
        cutoff = datetime(1601, 1, 1, tzinfo=timezone.utc) + timedelta(microseconds=1000)
        proof = merge_recent_missing(TOOL, *folders, cutoff, output)
        self.assertEqual(proof['appliedPartitions'], 1)
        self.assertEqual(proof['missingWithTargetMetadata'], 1)
        self.assertEqual(database_rows(Path(SNAPSHOT), output), target | addition)
        for folder, data in zip(folders, (source, target)):
            self.assertEqual(database_rows(Path(SNAPSHOT), folder), data)

    def test_invalid_source_schema_is_rejected_before_any_destination_write(self):
        current = rows(area(b'https://target.invalid/', {b'key': b'own'}))
        source = rows(area(b'https://source.invalid/', {b'key': b'new'}))
        source[b'VERSION'] = b'2'
        self.exercise(rows(), source, current, succeeds=False)


if __name__ == '__main__':
    unittest.main()
