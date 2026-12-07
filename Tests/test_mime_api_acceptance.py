"""The SDK gate must reject an exposed private API or a stale native receipt."""
import copy
import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import accept_engine


class MimeAPIAcceptanceTests(unittest.TestCase):
    def setUp(self):
        self.check = getattr(accept_engine, 'validate_mime_api_isolation', None)
        self.assertTrue(callable(self.check), 'SDK acceptance has no native MIME API isolation gate')
        self.report = {
            'complete': True, 'build': 370, 'frameworkSHA256': 'a' * 64,
            'chromiumVersion': '156.0.8078.100', 'personalProfileTouched': False,
            'privateAPIInvoked': False, 'ownedExtensionsOnly': True,
            'cleanNativeExit': True, 'disposableProfileRemoved': True,
            'cases': [
                {'case': 'ordinary-extension', 'extensionID': 'a' * 32,
                 'publicAPI': False, 'privateAPI': False},
                {'case': 'public-handler', 'extensionID': 'b' * 32,
                 'publicAPI': True, 'privateAPI': False,
                 'options': {'before': True, 'disabled': False, 'enabled': True}}]}

    def validate(self, report):
        return self.check(report, 370, 'a' * 64, '156.0.8078.100')

    def test_accepts_owned_public_api_round_trip_with_private_api_denied(self):
        self.validate(self.report)

    def test_rejects_private_api_exposure_in_either_extension(self):
        for index in (0, 1):
            with self.subTest(extension=index):
                report = copy.deepcopy(self.report)
                report['cases'][index]['privateAPI'] = True
                with self.assertRaises(RuntimeError):
                    self.validate(report)

    def test_rejects_public_api_permission_regression(self):
        for index in (0, 1):
            with self.subTest(extension=index):
                report = copy.deepcopy(self.report)
                report['cases'][index]['publicAPI'] = index == 0
                with self.assertRaises(RuntimeError):
                    self.validate(report)

    def test_rejects_missing_duplicate_and_unknown_native_cases(self):
        for cases in [[], self.report['cases'][:1],
                      [self.report['cases'][1], self.report['cases'][1]],
                      [self.report['cases'][0], {'case': 'unknown'}]]:
            with self.subTest(cases=cases):
                with self.assertRaises(RuntimeError):
                    self.validate({**self.report, 'cases': cases})

    def test_rejects_stale_build_framework_or_engine_receipts(self):
        for key, value in [('build', 369), ('build', '370'), ('build', True),
                           ('frameworkSHA256', 'b' * 64), ('chromiumVersion', '156.0.8078.88')]:
            with self.subTest(field=key, value=value):
                with self.assertRaises(RuntimeError):
                    self.validate({**self.report, key: value})

    def test_rejects_incomplete_shutdown_cleanup_and_scope(self):
        for key, value in [('complete', False), ('cleanNativeExit', False),
                           ('disposableProfileRemoved', False), ('ownedExtensionsOnly', False),
                           ('personalProfileTouched', True), ('privateAPIInvoked', True)]:
            with self.subTest(field=key):
                with self.assertRaises(RuntimeError):
                    self.validate({**self.report, key: value})

    def test_rejects_nonboolean_proof_values(self):
        for key in ['complete', 'cleanNativeExit', 'ownedExtensionsOnly',
                    'personalProfileTouched', 'privateAPIInvoked']:
            with self.subTest(field=key):
                report = {**self.report, key: int(self.report[key])}
                with self.assertRaises(RuntimeError):
                    self.validate(report)

    def test_rejects_unproven_public_options_or_boolean_substitutes(self):
        for options in [None, {}, {'before': True, 'disabled': True, 'enabled': True},
                        {'before': True, 'disabled': False, 'enabled': False},
                        {'before': 1, 'disabled': 0, 'enabled': 1}]:
            with self.subTest(options=options):
                report = copy.deepcopy(self.report)
                report['cases'][1]['options'] = options
                with self.assertRaises(RuntimeError):
                    self.validate(report)

    def test_rejects_same_extension_in_both_native_cases(self):
        report = copy.deepcopy(self.report)
        report['cases'][1]['extensionID'] = report['cases'][0]['extensionID']
        with self.assertRaises(RuntimeError):
            self.validate(report)

    def test_rejects_malformed_or_missing_receipts(self):
        for report in [None, [], {}, {**self.report, 'cases': None},
                       {**self.report, 'cases': [None, None]}]:
            with self.subTest(report=report):
                with self.assertRaises(RuntimeError):
                    self.validate(report)


if __name__ == '__main__':
    unittest.main()
