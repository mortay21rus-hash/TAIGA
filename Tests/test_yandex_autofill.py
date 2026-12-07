import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from yandex_autofill import project_records


def row(guid, kind, model, parent=''):
    return dict(guid=guid, type_id=kind, model_data=model, parent_guid=parent)


def root(guid, usages=()):
    return row(guid, 'autofill_profile', {'language_code': '', 'usage_info': {
        'https://fixture.invalid/': {'usages': [{'field_list': list(g)} for g in usages]}}})


def fields(entry):
    return {f['type']: f['value'] for f in entry['address']['fields']}


class ProjectionTests(unittest.TestCase):
    def test_unambiguous_root_preserves_name_email_and_empty_country(self):
        data = [root('a'), row('n', 'name_info', {'full': 'Fixture User'}, 'a'),
                row('e', 'email_info', {'email': 'fixture@fixture.invalid'}, 'a')]
        result = project_records(data)
        self.assertEqual(len(result['entries']), 1)
        self.assertEqual(fields(result['entries'][0]), {
            'NAME_FULL': 'Fixture User', 'EMAIL_ADDRESS': 'fixture@fixture.invalid',
            'ADDRESS_HOME_COUNTRY': ''})

    def test_ambiguous_root_does_not_pair_unobserved_people(self):
        data = [root('a'), row('n1', 'name_info', {'full': 'Person A'}, 'a'),
                row('n2', 'name_info', {'full': 'Person B'}, 'a'),
                row('e1', 'email_info', {'email': 'a@fixture.invalid'}, 'a'),
                row('e2', 'email_info', {'email': 'b@fixture.invalid'}, 'a')]
        result = project_records(data)
        self.assertEqual(len(result['entries']), 4)
        self.assertTrue(all(not ('NAME_FULL' in fields(e) and 'EMAIL_ADDRESS' in fields(e))
                            for e in result['entries']))

    def test_only_observed_compatible_pairs_are_compounded(self):
        data = [root('a', [('n1', 'e1'), ('n2', 'e2')]),
                row('n1', 'name_info', {'full': 'Person A'}, 'a'),
                row('n2', 'name_info', {'full': 'Person B'}, 'a'),
                row('e1', 'email_info', {'email': 'a@fixture.invalid'}, 'a'),
                row('e2', 'email_info', {'email': 'b@fixture.invalid'}, 'a')]
        result = project_records(data)
        self.assertEqual({(fields(e)['NAME_FULL'], fields(e)['EMAIL_ADDRESS'])
                          for e in result['entries']}, {
            ('Person A', 'a@fixture.invalid'), ('Person B', 'b@fixture.invalid')})

    def test_stale_and_cross_root_usages_do_not_create_pairs(self):
        data = [root('a', [('n', 'gone'), ('n', 'e')]), root('b'),
                row('n', 'name_info', {'full': 'Person A'}, 'a'),
                row('e', 'email_info', {'email': 'b@fixture.invalid'}, 'b')]
        result = project_records(data)
        self.assertEqual(result['counts']['staleUsageGroups'], 1)
        self.assertEqual(result['counts']['crossRootUsageGroups'], 1)
        self.assertEqual(len(result['entries']), 2)

    def test_multiline_and_country_are_preserved(self):
        data = [root('a'), row('d', 'address', {
            'street_address': ['Street 1', 'Apartment 2', ''], 'country_code': 'RU',
            'city': 'Fixture City', 'zip_code': '123456'}, 'a')]
        actual = fields(project_records(data)['entries'][0])
        self.assertEqual(actual['ADDRESS_HOME_STREET_ADDRESS'], 'Street 1\nApartment 2')
        self.assertEqual(actual['ADDRESS_HOME_COUNTRY'], 'RU')

    def test_unsupported_nonempty_values_are_reported(self):
        data = [root('a'), row('n', 'name_info', {'full': 'Person A', 'gender': 'x'}, 'a'),
                row('u', 'username_info', {'user_name': 'fixture-user'}, 'a')]
        result = project_records(data)
        self.assertEqual(result['counts']['retainedOnlyFields'], {
            'name_info.gender': 1, 'username_info.user_name': 1})
        self.assertFalse(result['counts']['allSourceFieldsNativePortable'])

    def test_duplicate_and_unknown_graph_records_are_rejected_without_values(self):
        cases = [[root('a'), root('a')], [root('a'), row('n', 'name_info', {'full': 'Secret Name'}, 'missing')],
                 [root('a'), row('n', 'unknown-kind', {'value': 'Secret Name'}, 'a')],
                 [root('a'), row('n', 'name_info', {'full': 'x' * 10000}, 'a')]]
        for case in cases:
            with self.subTest(case=len(case)), self.assertRaises(ValueError) as caught:
                project_records(case)
            self.assertNotIn('Secret Name', str(caught.exception))

    def test_projection_is_deterministic_deduplicated_and_does_not_mutate_source(self):
        data = [root('a'), root('b'), row('n1', 'name_info', {'full': 'Fixture'}, 'a'),
                row('n2', 'name_info', {'full': 'Fixture'}, 'b')]
        original = copy.deepcopy(data)
        first = project_records(data)
        self.assertEqual(first, project_records(list(reversed(data))))
        self.assertEqual(len(first['entries']), 1)
        self.assertEqual(first['entries'][0]['sourceRoots'], ['a', 'b'])
        self.assertEqual(data, original)

    def test_country_codes_are_canonical_and_malformed_codes_are_rejected(self):
        result = project_records([root('a'), row('d', 'address', {'country_code': 'ru'}, 'a')])
        self.assertEqual(fields(result['entries'][0])['ADDRESS_HOME_COUNTRY'], 'RU')
        with self.assertRaises(ValueError):
            project_records([root('a'), row('d', 'address', {'country_code': 'not-a-country'}, 'a')])

    def test_unknown_scalar_fields_are_retained_and_malformed_type_is_rejected(self):
        data = [root('a'), row('n', 'name_info', {'full': 'Fixture', 'custom_flag': False}, 'a')]
        self.assertEqual(project_records(data)['counts']['retainedOnlyFields'], {'name_info.custom_flag': 1})
        bad = [root('a'), row('n', [], {}, 'a')]
        with self.assertRaises(ValueError):
            project_records(bad)

    def test_malformed_parent_and_model_keys_are_rejected_at_the_boundary(self):
        for bad in (row('n', 'name_info', {1: 'private'}, 'a'),
                    row('n', 'name_info', {'full': 'private'}, [])):
            with self.subTest(), self.assertRaises(ValueError):
                project_records([root('a'), bad])


if __name__ == '__main__':
    unittest.main()
