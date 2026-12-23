#!/usr/bin/env python3
"""Run native playback and extension checks before accepting a staged TAIGA SDK."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

from engine_manifest import (
    FRAMEWORK, NATIVE_CODEC_CASES, framework_payload_sha256, framework_resource_packs_sha256,
    framework_runtime_assets_sha256, read_sdk_identity, validate_engine_manifest,
)
from taiga_update import exclusive, write_json
from update_platform import executable_owners, inspect_app


SOURCE = Path(__file__).resolve().parents[1]

BACKGROUND_DOCUMENT_CASES = {
    'none': 'discarded', 'pagehide': 'frozen', 'unload': 'frozen',
    'beforeunload': 'protected', 'dirty-unload': 'protected',
    'dynamic-same/plain': 'frozen', 'dynamic-cross/plain': 'frozen',
    'dynamic-closed-cross/plain': 'frozen', 'dynamic-cross/controlled': 'protected',
    'dynamic-cross/rtc': 'protected', 'dynamic-closed-cross/shadow-scripted': 'protected',
    'dynamic-cross/unload': 'protected', 'oversize/plain': 'protected',
}


def validate_mime_api_isolation(report, build, framework, version):
    valid = (isinstance(report, dict) and type(report.get('build')) is int
             and report['build'] == build and report.get('frameworkSHA256') == framework
             and report.get('chromiumVersion') == version
             and all(report.get(key) is True for key in (
                 'complete', 'cleanNativeExit', 'disposableProfileRemoved', 'ownedExtensionsOnly'))
             and report.get('personalProfileTouched') is False
             and report.get('privateAPIInvoked') is False)
    cases = report.get('cases') if isinstance(report, dict) else None
    if (not valid or not isinstance(cases, list) or len(cases) != 2
            or any(not isinstance(row, dict) or row.get('case') not in
                   ('ordinary-extension', 'public-handler') for row in cases)
            or {row['case'] for row in cases} != {'ordinary-extension', 'public-handler'}):
        raise RuntimeError('Incomplete native MIME API isolation acceptance')
    identifiers = set()
    for row in cases:
        identifier = row.get('extensionID')
        public = row['case'] == 'public-handler'
        if (not isinstance(identifier, str) or not re.fullmatch('[a-p]{32}', identifier)
                or identifier in identifiers or row.get('privateAPI') is not False
                or row.get('publicAPI') is not public):
            raise RuntimeError('Incomplete native MIME API isolation acceptance')
        identifiers.add(identifier)
        if public:
            options = row.get('options')
            if (not isinstance(options, dict) or options.get('before') is not True
                    or options.get('disabled') is not False or options.get('enabled') is not True):
                raise RuntimeError('Incomplete native MIME API isolation acceptance')


def validate_background_document_freeze(report, build):
    valid = (isinstance(report, dict) and type(report.get('build')) is int
             and report['build'] == build and all(report.get(key) is True for key in
                 ('complete', 'cleanNativeExit', 'originalSessionExact', 'keychainUIBlocked',
                  'modalFree', 'onlyOwnedSyntheticPages', 'fullSuite', 'frameAddedDuringInspectionProtected',
                  'backgroundFrozenClosePassed', 'normalRestartWithFrozenDocumentPassed'))
             and report.get('personalProfileTouched') is False
             and report.get('devicePermissionsUsed') is False)
    rows = report.get('cases') if isinstance(report, dict) else None
    if not valid or not isinstance(rows, list) or len(rows) != len(BACKGROUND_DOCUMENT_CASES):
        raise RuntimeError('Incomplete native background document freeze acceptance')
    if (any(not isinstance(row, dict) or not isinstance(row.get('case'), str)
            or row['case'] not in BACKGROUND_DOCUMENT_CASES for row in rows)
            or {row['case'] for row in rows} != set(BACKGROUND_DOCUMENT_CASES)):
        raise RuntimeError('Incomplete native background document freeze acceptance')
    for row in rows:
        action = BACKGROUND_DOCUMENT_CASES[row['case']]
        ticks = row.get('timerRequestsWhileSleeping')
        sides = {'root', 'child'} if '/' in row['case'] else {'root'}
        if (row.get('action') != action or row.get('expected') != action
                or row.get('wasFrozen') is not (action == 'frozen')
                or row.get('wasDiscarded') is not (action == 'discarded')
                or row.get('sameLiveDocuments') is not (action != 'discarded')
                or not all(row.get(key) is True for key in ('passed', 'statePreserved', 'timersResumed'))
                or type(row.get('unloadEventsDispatched')) is not int or row['unloadEventsDispatched'] != 0
                or not isinstance(ticks, dict) or set(ticks) != sides
                or any(type(n) is not int or n < 0 for n in ticks.values())
                or (action != 'protected' and (row.get('timersStopped') is not True or any(ticks.values())))):
            raise RuntimeError('Incomplete native background document freeze acceptance')


def validate_freeze_lifecycle(report, build):
    expected = {'none': 'frozen', 'pageshow': 'frozen', 'pagehide': 'frozen', 'unload': 'frozen',
                'beforeunload': 'protected', 'dirty': 'protected', 'active-audio': 'protected'}
    valid = (isinstance(report, dict) and type(report.get('build')) is int
             and report['build'] == build and all(report.get(key) is True for key in
                 ('complete', 'cleanNativeExit', 'exactInitialSession', 'keychainUIBlocked', 'modalFree')))
    rows = report.get('cases') if isinstance(report, dict) else None
    if not valid or not isinstance(rows, list) or len(rows) != len(expected):
        raise RuntimeError('Incomplete native freeze lifecycle acceptance')
    if (any(not isinstance(row, dict) or not isinstance(row.get('case'), str)
            or row['case'] not in expected for row in rows)
            or {row['case'] for row in rows} != set(expected)):
        raise RuntimeError('Incomplete native freeze lifecycle acceptance')
    for row in rows:
        action = expected[row['case']]
        if (row.get('action') != action or row.get('expected') != action
                or row.get('wasFrozen') is not (action == 'frozen')
                or not all(row.get(key) is True for key in ('passed', 'sameDocument', 'historyPreserved',
                    'scrollPreserved', 'draftPreserved', 'mediaUntouched', 'timerResumed'))
                or any(type(row.get(key)) is not int or row[key] != 0
                       for key in ('pagehideEvents', 'unloadEvents'))
                or type(row.get('timerRequestsWhileFrozen')) is not int
                or row['timerRequestsWhileFrozen'] < 0
                or (action == 'frozen' and row['timerRequestsWhileFrozen'] != 0)):
            raise RuntimeError('Incomplete native freeze lifecycle acceptance')


def check_pair(sdk, manifest, app):
    framework = sdk / 'Release' / FRAMEWORK
    validate_engine_manifest(manifest, framework, SOURCE)
    if (manifest.get('cefCommit'), manifest.get('chromiumVersion')) != read_sdk_identity(sdk / 'include/cef_version.h'):
        raise ValueError('The SDK header and manifest disagree')
    if manifest != app.engine or app.bundle != 'app.taiga.browser.dev' or executable_owners(app):
        raise ValueError('Use a stopped signed Development bundle built from this exact SDK manifest')
    app_framework = app.path / 'Contents/Frameworks' / FRAMEWORK
    payload = framework_payload_sha256(framework)
    resources = framework_resource_packs_sha256(framework)
    if payload != framework_payload_sha256(app_framework) or resources != framework_resource_packs_sha256(app_framework):
        raise ValueError('The signed Development framework does not match this SDK')
    assets = framework_runtime_assets_sha256(framework)
    if assets != framework_runtime_assets_sha256(app_framework):
        raise ValueError('The signed Development framework runtime assets do not match this SDK')
    if manifest.get('proprietaryCodecs') is not True or not all(
            manifest['features'].get(name) for name in ('browserProtocolControl', 'persistentExtensions')):
        raise ValueError('SDK lacks the playback or extension features required for acceptance')
    return payload, resources, assets


def acceptance(sdk, app_path):
    manifest_path = sdk / 'taiga-engine.json'
    with exclusive(sdk.with_name(f'.{sdk.name}.acceptance.lock'), create=True):
        if manifest_path.is_symlink():
            raise ValueError('Use an ordinary SDK manifest')
        previous = manifest_path.read_bytes()
        manifest = json.loads(previous)
        app = inspect_app(app_path)
        payload, resources, assets = check_pair(sdk, manifest, app)

        def run_test(name, *arguments, output=False, app_option=()):
            return subprocess.run([sys.executable, str(SOURCE / 'Tests' / name),
                                   *app_option, str(app.path), *arguments],
                                  check=True, text=True, stdout=subprocess.PIPE if output else sys.stderr)

        site_privacy = None
        if manifest['features'].get('sitePrivacy'):
            site_privacy = json.loads(run_test('check_site_privacy.py', output=True).stdout)
            if (site_privacy.get('build') != app.build
                    or site_privacy.get('frameworkSHA256') != manifest['frameworkSHA256']
                    or site_privacy.get('passed') is not True):
                raise RuntimeError('Incomplete native site privacy acceptance')

        google_privacy = None
        if manifest['features'].get('googleServicePrivacy'):
            settings = json.loads(run_test('check_google_service_privacy.py', output=True).stdout)
            startup = json.loads(run_test('check_startup_network.py', '--google-search', output=True).stdout)
            if (settings.get('build') != app.build or startup.get('build') != app.build
                    or settings.get('frameworkSHA256') != manifest['frameworkSHA256']
                    or startup.get('frameworkSHA256') != manifest['frameworkSHA256']
                    or settings.get('passed') is not True
                    or startup.get('loopbackControlInNetLog') is not True
                    or startup.get('savedSearchEngine') != 'google'
                    or startup.get('cleanNativeShutdownChecked') is not True
                    or startup.get('externalBrowserRequestsBeforeControl') != {}):
                raise RuntimeError('Incomplete native Google service privacy acceptance')
            google_privacy = dict(settings=settings, startup=startup)

        with TemporaryDirectory(prefix='taiga-mime-api-acceptance-') as temporary:
            report = Path(temporary) / 'mime-api.json'
            run_test('check_mime_api_isolation.py', '--report', str(report))
            mime_api = json.loads(report.read_bytes())
        validate_mime_api_isolation(mime_api, app.build, manifest['frameworkSHA256'],
                                    manifest['chromiumVersion'])

        hidden_surfaces = None
        if manifest['features'].get('hiddenWindowSurfaceEviction'):
            with TemporaryDirectory(prefix='taiga-hidden-surfaces-acceptance-') as temporary:
                report = Path(temporary) / 'surfaces.json'
                run_test('check_native_eviction.py', '--report', str(report), app_option=('--app',))
                hidden_surfaces = json.loads(report.read_bytes())
            cache = hidden_surfaces['fifteenVisitedWindows']['savedFrames']
            if (hidden_surfaces.get('build') != app.build
                    or hidden_surfaces.get('cleanNativeExit') is not True
                    or hidden_surfaces.get('launchArguments') != []
                    or cache['locked_frames'] != 1 or not 0 <= cache['unlocked_frames'] <= 4):
                raise RuntimeError('Incomplete native hidden window surface acceptance')

        with TemporaryDirectory(prefix='taiga-engine-acceptance-') as temporary:
            report = Path(temporary) / 'playback.json'
            run_test('check_media_playback.py', '--report', str(report))
            playback = json.loads(report.read_bytes())
        extension = json.loads(run_test('check_extension_profile.py', '--restart', output=True).stdout)
        manager = json.loads(run_test('check_extension_manager.py', output=True).stdout)
        primary_extensions = json.loads(run_test('check_primary_extension_preferences.py', output=True).stdout)
        if (primary_extensions.get('build') != app.build
                or not all(primary_extensions.get(key) is True for key in (
                    'primaryPreferenceResetRecovered', 'enabledExtensionAndStoredValueRetained',
                    'userDisabledExtensionRetained', 'laterUserDeveloperModeChoiceRespected',
                    'secondColdRestartPassed', 'keychainUIBlocked', 'cleanNativeShutdownChecked'))
                or primary_extensions.get('personalProfileTouched') is not False):
            raise RuntimeError('Incomplete native primary profile extension preference acceptance')
        retained = single_entry = all_frames = background_mcp = session_storage = primary_storage = session_cookies = primary_cookies = freeze_lifecycle = background_documents = None
        if manifest['features'].get('sessionCookieRestore'):
            session_cookies = json.loads(run_test('check_session_cookies.py', output=True).stdout)
            if (str(session_cookies.get('build')) != str(app.build)
                    or not all(session_cookies.get(key) is True for key in (
                        'startupPreferenceResetSessionCookieRetained', 'secondNormalRestartSessionCookieRetained',
                        'persistentCookieRetained', 'nativeTabsNotDuplicated', 'keychainUIBlocked'))
                    or session_cookies.get('personalProfileTouched') is not False
                    or session_cookies.get('explicitTestRestoreSwitch') is not False):
                raise RuntimeError('Incomplete native session cookie acceptance')
            primary_cookies = json.loads(run_test('check_primary_session_cookies.py', output=True).stdout)
            if (primary_cookies.get('build') != app.build
                    or not all(primary_cookies.get(key) is True for key in (
                        'primaryProfileCookieRestored', 'primaryProfileSecondRestartRetained',
                        'nativeTabsNotDuplicated', 'keychainUIBlocked', 'cleanNativeShutdownChecked'))
                    or primary_cookies.get('personalProfileTouched') is not False):
                raise RuntimeError('Incomplete native primary profile cookie acceptance')
        if manifest['features'].get('sessionStorageRestore'):
            session_storage = json.loads(run_test('check_session_storage.py', output=True).stdout)
            if (str(session_storage.get('build')) != str(app.build)
                    or not all(session_storage.get(key) is True for key in
                               ('sameTabIDs', 'twoIndependentValuesRestored', 'availableBeforeFirstPageScript',
                                'lazyTabsAndProfileIsolation',
                                'singleAndMultiEntryTabDataRetained' if manifest['features'].get('allFrameMemoryInspection') else 'releasedAndDiscardedTabDataRetained',
                                'popupCloneAndColdRestore', 'partitionedFrameIsolation',
                                'miniAppCloseAndColdRestore', 'closedTabBindingRemoved',
                                'privateProtocolDenied', 'settledCrashRestart',
                                'disposableAppKitStateIsolated', 'cleanShutdownChecked', 'keychainUIBlocked'))
                    or session_storage.get('personalProfileTouched') is not False):
                raise RuntimeError('Incomplete native session storage acceptance')
            primary_storage = json.loads(run_test('check_primary_session_storage.py', output=True).stdout)
            if (primary_storage.get('build') != app.build
                    or not all(primary_storage.get(key) is True for key in (
                        'primaryFirstScriptStorageRestored', 'primarySecondColdStorageRetained',
                        'nativeTabsNotDuplicated', 'keychainUIBlocked', 'cleanNativeShutdownChecked'))
                    or primary_storage.get('explicitStartupOverride') is not False
                    or primary_storage.get('personalProfileTouched') is not False):
                raise RuntimeError('Incomplete native primary profile session storage acceptance')
        if manifest['features'].get('retainedTabDiscard'):
            retained = json.loads(run_test('check_retained_memory.py', output=True).stdout)
            if (str(retained.get('build')) != str(app.build)
                    or retained.get('rapidScrollAfterWake') != [1500, 2640]
                    or retained.get('coldRestartScroll') != 3440
                    or not all(retained.get(key) is True for key in (
                        'sameTabAndHistory', 'coldRestartHistory', 'draftProtected',
                        'publicCDPDenied', 'originalSessionExact'))):
                raise RuntimeError('Incomplete retained tab memory acceptance')
            background_mcp = json.loads(run_test('check_background_mcp_wake.py', output=True).stdout)
            if (str(background_mcp.get('build')) != str(app.build)
                    or not all(background_mcp.get(key) is True for key in (
                        'mcpStdio',
                        'retainedAndPlainTabsWokeInBackground' if manifest['features'].get('allFrameMemoryInspection') else 'retainedAndReleasedTabsWokeInBackground',
                        'frozenTabResumedWithoutReload', 'readOnlyAndAccessibilitySharedOneLoad',
                        'backgroundScreenshot', 'pendingReadRejectedOnNavigation',
                        'coldSessionTabWokeWithHistory', 'originalSessionExact'))):
                raise RuntimeError('Incomplete background MCP wake acceptance')
            if (manifest['features'].get('singleEntryRetainedDiscard')
                    and background_mcp.get('singleEntryWokeInBackground') is not True):
                raise RuntimeError('Incomplete single-entry background MCP wake acceptance')
        if manifest['features'].get('singleEntryRetainedDiscard'):
            single_entry = json.loads(run_test('check_retained_memory.py', '--single-entry', output=True).stdout)
            if (str(single_entry.get('build')) != str(app.build)
                    or single_entry.get('singleEntryScrollAfterWake') != [1870, 2750]
                    or not all(single_entry.get(key) is True for key in (
                        'singleEntryStateAndControllerRetained', 'documentHeapReleased',
                        'singleEntrySessionStorageRetained', 'selectedPinnedAndDraftProtected',
                        'singleEntryColdURLAndScrollRetained', 'originalSessionExact'))
                    or single_entry.get('personalProfileTouched') is not False
                    or single_entry.get('coldHistoryStateClaimed') is not False):
                raise RuntimeError('Incomplete single-entry retained tab memory acceptance')

        if manifest['features'].get('allFrameMemoryInspection'):
            all_frames = json.loads(run_test('check_frame_memory.py', output=True).stdout)
            expected = {('dynamic-same','plain'),('dynamic-cross','plain'),('dynamic-closed-cross','plain'),
                        ('same','plain'),('cross','plain'),('closed-same','plain'),('closed-cross','plain'),
                        ('same','nested'),('cross','nested'),('same','rtc-closed'),('cross','rtc-closed'),
                        ('same','shadow-scripted'),('cross','shadow-scripted'),
                        ('same','shadow-pristine'),('cross','shadow-pristine'),
                        ('same','data'),('cross','data'),('root-draft','plain'),('same','controlled'),
                        ('cross','controlled'),('closed-cross','controlled'),('same','media'),('cross','media'),
                        ('cross','audio'),('same','rtc'),('cross','rtc'),('cross','unload'),('cross','editable'),('oversize','plain')}
            cases = all_frames.get('cases', [])
            if (str(all_frames.get('build')) != str(app.build) or len(cases) != len(expected)
                    or {(row.get('kind'),row.get('mode')) for row in cases} != expected
                    or not all(row.get('passed') is True for row in cases)
                    or not all(all_frames.get(key) is True for key in
                               ('complete','originalSessionExact','inflightChildNavigationProtected',
                                'existingMCPAttachmentPreserved','keychainUIBlocked','cleanNativeShutdownChecked'))
                    or all_frames.get('personalProfileTouched') is not False):
                raise RuntimeError('Incomplete native all-frame memory acceptance')

        if manifest['features'].get('lifecycleHandlerFreeze'):
            with TemporaryDirectory(prefix='taiga-freeze-acceptance-') as temporary:
                report = Path(temporary) / 'freeze.json'
                subprocess.run([sys.executable, str(SOURCE / 'Tests/check_freeze_lifecycle.py'),
                                '--app', str(app.path), '--report', str(report)], check=True, stdout=sys.stderr)
                freeze_lifecycle = json.loads(report.read_bytes())
            validate_freeze_lifecycle(freeze_lifecycle, app.build)

        if manifest['features'].get('dynamicFrameFreeze'):
            with TemporaryDirectory(prefix='taiga-background-freeze-') as temporary:
                report = Path(temporary) / 'background-documents.json'
                subprocess.run([sys.executable, str(SOURCE / 'Tests/check_background_document_freeze.py'),
                                '--app', str(app.path), '--report', str(report)], check=True, stdout=sys.stderr)
                background_documents = json.loads(report.read_bytes())
            validate_background_document_freeze(background_documents, app.build)

        if (playback['build'] != app.build or playback['framework'] != manifest['frameworkSHA256']
                or tuple(playback['cases']) != NATIVE_CODEC_CASES
                or not all(case.get('passed') is True for case in playback['cases'].values())
                or extension.get('build') != app.build or extension.get('profile') != 'agent'
                or extension.get('contentScriptRan') is not True or extension.get('persistedAfterRestart') is not True
                or manager.get('build') != app.build
                or not all(manager.get(key) is True for key in (
                    'isolatedAgentProfile', 'branding', 'catalog', 'disabledAndEnabled',
                    'detailsAndOptions', 'sitePermissions', 'shortcutView', 'developerControls'))):
            raise RuntimeError('Incomplete native engine acceptance')
        if (manifest_path.read_bytes() != previous or inspect_app(app.path) != app
                or check_pair(sdk, manifest, app) != (payload, resources, assets)):
            raise RuntimeError('The SDK or candidate changed during acceptance')
        evidence = dict(applicationBuild=app.build, applicationCDHash=app.digest, payloadSHA256=payload,
                        resourcePacksSHA256=resources, runtimeAssetsSHA256=assets, codecCases=list(NATIVE_CODEC_CASES),
                        extensionAfterRestart=True, extensionManager=True, primaryExtensionPreferences=True,
                        mimeAPIIsolation=True)
        if retained is not None:
            evidence['retainedMemory'] = True
            evidence['backgroundMCPWake'] = True
        if single_entry is not None:
            evidence['singleEntryRetainedMemory'] = True
        if all_frames is not None:
            evidence['allFrameMemory'] = True
        if freeze_lifecycle is not None:
            evidence['freezeLifecycle'] = True
        if background_documents is not None:
            evidence['dynamicFrameFreeze'] = True
        if hidden_surfaces is not None:
            evidence['hiddenWindowSurfaces'] = True
        if session_storage is not None:
            evidence['sessionStorage'] = True
            evidence['primarySessionStorage'] = True
        if session_cookies is not None:
            evidence['sessionCookies'] = True
            evidence['primarySessionCookies'] = True
        if site_privacy is not None:
            evidence['sitePrivacy'] = True
        if google_privacy is not None:
            evidence['googleServicePrivacy'] = True
        accepted = dict(manifest, verified=True, nativePlaybackVerified=True, nativeAcceptance=evidence)
        validate_engine_manifest(accepted, sdk / 'Release' / FRAMEWORK, SOURCE)
        write_json(manifest_path, accepted)
        return dict(verified=True, frameworkSHA256=manifest['frameworkSHA256'],
                    playback=playback, extension=extension, extensionManager=manager, mimeAPIIsolation=mime_api,
                    primaryExtensionPreferences=primary_extensions,
                    retainedMemory=retained, singleEntryRetainedMemory=single_entry, allFrameMemory=all_frames, backgroundMCPWake=background_mcp,
                    sessionStorage=session_storage, primarySessionStorage=primary_storage, sessionCookies=session_cookies,
                    primarySessionCookies=primary_cookies, freezeLifecycle=freeze_lifecycle,
                    backgroundDocuments=background_documents, googleServicePrivacy=google_privacy, sitePrivacy=site_privacy,
                    evidence=evidence)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sdk', type=Path, required=True)
    parser.add_argument('--app', type=Path, required=True)
    args = parser.parse_args()
    try:
        print(json.dumps(acceptance(args.sdk.resolve(strict=True), args.app), ensure_ascii=False))
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
