"""Reject incomplete or internally contradictory native freeze acceptance reports."""
from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
import accept_engine


class FreezeAcceptanceTests(unittest.TestCase):
    def fixture(self):
        expected = {'none': 'frozen', 'pageshow': 'frozen', 'pagehide': 'frozen', 'unload': 'frozen',
                    'beforeunload': 'protected', 'dirty': 'protected', 'active-audio': 'protected'}
        cases = []
        for name, action in expected.items():
            cases.append(dict(case=name, action=action, expected=action, passed=True,
                wasFrozen=action == 'frozen', sameDocument=True, historyPreserved=True,
                scrollPreserved=True, draftPreserved=True, mediaUntouched=True,
                timerResumed=True, timerRequestsWhileFrozen=0, pagehideEvents=0, unloadEvents=0))
        return dict(build=342, complete=True, cleanNativeExit=True, exactInitialSession=True,
                    keychainUIBlocked=True, modalFree=True, cases=cases)

    def test_complete_native_contract_is_accepted(self):
        accept_engine.validate_freeze_lifecycle(self.fixture(), 342)

    def test_wrong_build_and_missing_clean_exit_are_rejected(self):
        for field, value in [('build', 337), ('build', '342'), ('cleanNativeExit', False),
                             ('exactInitialSession', False), ('modalFree', False)]:
            with self.subTest(field=field, value=value):
                report = self.fixture()
                report[field] = value
                with self.assertRaises(RuntimeError):
                    accept_engine.validate_freeze_lifecycle(report, 342)

    def test_missing_and_duplicate_native_cases_are_rejected(self):
        for cases in [self.fixture()['cases'][:-1], self.fixture()['cases'] + [self.fixture()['cases'][0]]]:
            report = self.fixture()
            report['cases'] = deepcopy(cases)
            with self.assertRaises(RuntimeError):
                accept_engine.validate_freeze_lifecycle(report, 342)

    def test_passed_flag_cannot_hide_state_or_action_failures(self):
        for field, value in [('sameDocument', False), ('draftPreserved', False),
                             ('historyPreserved', False), ('action', 'protected'), ('wasFrozen', False),
                             ('pagehideEvents', 1), ('unloadEvents', 1), ('timerRequestsWhileFrozen', 1)]:
            with self.subTest(field=field):
                report = self.fixture()
                report['cases'][2][field] = value
                with self.assertRaises(RuntimeError):
                    accept_engine.validate_freeze_lifecycle(report, 342)

    def test_protected_beforeunload_or_dirty_page_must_not_freeze(self):
        for name in ['beforeunload', 'dirty', 'active-audio']:
            report = self.fixture()
            case = next(c for c in report['cases'] if c['case'] == name)
            case.update(action='frozen', expected='frozen', wasFrozen=True)
            with self.assertRaises(RuntimeError):
                accept_engine.validate_freeze_lifecycle(report, 342)

    def test_malformed_case_identity_is_rejected_as_incomplete_acceptance(self):
        for value in [[], {}, None, 1]:
            with self.subTest(value=value):
                report = self.fixture()
                report['cases'][0]['case'] = value
                with self.assertRaises(RuntimeError):
                    accept_engine.validate_freeze_lifecycle(report, 342)


if __name__ == '__main__':
    unittest.main()
