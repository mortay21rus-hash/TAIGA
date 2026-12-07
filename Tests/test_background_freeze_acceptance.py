"""A successful label cannot hide an unsafe or partial document-freeze report."""
from copy import deepcopy
import unittest

import accept_engine


class BackgroundFreezeAcceptanceTests(unittest.TestCase):
    def fixture(self):
        rows = []
        for name, action in accept_engine.BACKGROUND_DOCUMENT_CASES.items():
            sides = ['root', 'child'] if '/' in name else ['root']
            rows.append(dict(case=name, action=action, expected=action, passed=True,
                wasFrozen=action == 'frozen', wasDiscarded=action == 'discarded',
                sameLiveDocuments=action != 'discarded', statePreserved=True,
                timersResumed=True, timersStopped=True, unloadEventsDispatched=0,
                timerRequestsWhileSleeping={side: 0 for side in sides}))
        return dict(build=369, complete=True, cleanNativeExit=True, originalSessionExact=True,
                    keychainUIBlocked=True, modalFree=True, onlyOwnedSyntheticPages=True,
                    fullSuite=True, frameAddedDuringInspectionProtected=True,
                    backgroundFrozenClosePassed=True, normalRestartWithFrozenDocumentPassed=True,
                    personalProfileTouched=False, devicePermissionsUsed=False, cases=rows)

    def test_complete_native_report_is_accepted(self):
        accept_engine.validate_background_document_freeze(self.fixture(), 369)

    def test_partial_or_wrong_owner_scope_is_rejected(self):
        for key, value in [('build', '369'), ('build', 368), ('fullSuite', False),
                           ('cleanNativeExit', False), ('frameAddedDuringInspectionProtected', False),
                           ('backgroundFrozenClosePassed', False), ('normalRestartWithFrozenDocumentPassed', False),
                           ('personalProfileTouched', True), ('devicePermissionsUsed', True)]:
            with self.subTest(key=key):
                report = self.fixture()
                report[key] = value
                with self.assertRaises(RuntimeError):
                    accept_engine.validate_background_document_freeze(report, 369)

    def test_missing_duplicate_and_malformed_case_ids_are_rejected(self):
        base = self.fixture()['cases']
        for rows in [base[:-1], base + [base[0]], [{**base[0], 'case': []}] + base[1:]]:
            report = self.fixture()
            report['cases'] = deepcopy(rows)
            with self.assertRaises(RuntimeError):
                accept_engine.validate_background_document_freeze(report, 369)

    def test_freeze_only_page_cannot_be_reported_as_discarded(self):
        report = self.fixture()
        row = next(r for r in report['cases'] if r['case'] == 'dynamic-cross/plain')
        row.update(action='discarded', expected='discarded', wasFrozen=False,
                   wasDiscarded=True, sameLiveDocuments=False)
        with self.assertRaises(RuntimeError):
            accept_engine.validate_background_document_freeze(report, 369)

    def test_state_loss_events_or_running_child_timer_invalidate_passed_flag(self):
        for key, value in [('statePreserved', False), ('sameLiveDocuments', False),
                           ('unloadEventsDispatched', 1), ('unloadEventsDispatched', False),
                           ('timersResumed', False), ('timersStopped', False),
                           ('timerRequestsWhileSleeping', {'root': 0}),
                           ('timerRequestsWhileSleeping', {'root': 0, 'child': 1}),
                           ('timerRequestsWhileSleeping', {'root': 0, 'child': False})]:
            with self.subTest(key=key, value=value):
                report = self.fixture()
                row = next(r for r in report['cases'] if r['case'] == 'dynamic-cross/plain')
                row[key] = value
                with self.assertRaises(RuntimeError):
                    accept_engine.validate_background_document_freeze(report, 369)

    def test_protected_connection_cannot_be_frozen(self):
        report = self.fixture()
        row = next(r for r in report['cases'] if r['case'] == 'dynamic-cross/rtc')
        row.update(action='frozen', expected='frozen', wasFrozen=True)
        with self.assertRaises(RuntimeError):
            accept_engine.validate_background_document_freeze(report, 369)


if __name__ == '__main__':
    unittest.main()
