"""A native cookie merge must retain independent target sign-ins and exact scopes."""
import importlib.util
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
if importlib.util.find_spec('cookie_transfer'):
    import cookie_transfer as transfer
else:
    transfer = None


def cookie(name='shared', value='source', **extra):
    return {'name':name,'value':value,'domain':'.owned.test','path':'/',
            'secure':True,'httpOnly':True,'sameSite':'None','priority':'High',
            'sourceScheme':'Secure','sourcePort':443,'session':False,'expires':200.0,**extra}


class CookieTransferTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(transfer, 'Implement a source-preferred merge for a nonempty native cookie store')

    def test_source_replaces_matching_cookie_and_retains_target_only_signin(self):
        incoming, expected = transfer.merge_records([cookie()], [cookie(value='old'), cookie('target','retained')], 100)
        self.assertEqual(len(incoming), 1)
        self.assertEqual({row['name']:row['value'] for row in expected}, {'shared':'source','target':'retained'})

    def test_partition_attributes_are_part_of_identity_regardless_of_json_field_order(self):
        a = {'topLevelSite':'https://first.test','hasCrossSiteAncestor':True}
        same = {'hasCrossSiteAncestor':True,'topLevelSite':'https://first.test'}
        b = {'topLevelSite':'https://first.test','hasCrossSiteAncestor':False}
        _, expected = transfer.merge_records([cookie(partitionKey=a)],
                                              [cookie(value='old',partitionKey=same),cookie(value='other',partitionKey=b)], 100)
        self.assertEqual(sorted(row['value'] for row in expected), ['other','source'])

    def test_expired_records_are_omitted_and_session_cookie_has_no_persistent_expiry(self):
        incoming, expected = transfer.merge_records([cookie('expired',expires=99),cookie('session',session=True,expires=-1)],
                                                    [cookie('old-expired',expires=99),cookie('keep')], 100)
        self.assertEqual({row['name'] for row in expected}, {'session','keep'})
        self.assertEqual(len(incoming), 1)
        self.assertNotIn('expires', incoming[0])

    def test_duplicate_source_identity_is_refused(self):
        with self.assertRaisesRegex(RuntimeError, 'duplicate'):
            transfer.merge_records([cookie(), cookie(value='second')], [], 100)

    def test_opaque_partition_is_refused(self):
        with self.assertRaisesRegex(RuntimeError, 'opaque'):
            transfer.merge_records([cookie(partitionKeyOpaque=True)], [], 100)

    def test_nonopaque_native_browser_site_partition_is_preserved(self):
        partition = {'topLevelSite':'chrome-search://local-ntp','hasCrossSiteAncestor':True}
        incoming, expected = transfer.merge_records([cookie(partitionKey=partition)], [], 100)
        self.assertEqual(incoming[0]['partitionKey'], partition)
        self.assertEqual(expected[0]['partitionKey'], partition)

    def test_nonfinite_expiry_is_refused(self):
        with self.assertRaises(RuntimeError):
            transfer.merge_records([cookie(expires=float('nan'))], [], 100)

    def test_native_readback_must_keep_values_and_httponly_attributes(self):
        for actual in ([], [cookie(value='changed')], [cookie(httpOnly=False)]):
            with self.subTest(actual=actual), self.assertRaises(RuntimeError):
                transfer.verify_records([cookie()], actual, 100)

    def test_successful_readback_exposes_counts_without_cookie_values_or_names(self):
        proof = transfer.verify_records([cookie('secret-name','secret-value')], [cookie('secret-name','secret-value')], 100)
        self.assertEqual(proof['cookies'], 1)
        self.assertTrue(proof['verified'])
        self.assertNotIn('secret', repr(proof))


if __name__ == '__main__':
    unittest.main()
