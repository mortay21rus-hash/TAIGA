"""Verify FDM's saved automatic mode after a real background-worker restart."""
import argparse
import json
from pathlib import Path
import shutil

from check_webrtc import native_test_profile, wait_for
import taiga_update as update

FDM = 'jlodlegnpjplclncjkgolcmdhjmlokna'


def cdp(c, tab, method, params=None, session=None):
    arguments = {'tab': tab, 'method': method, 'params': params or {}}
    if session:
        arguments['sessionId'] = session
    return c('cdp', arguments)


def exercise(app, package, report):
    package = package.resolve(strict=True)
    manifest = json.loads((package / 'manifest.json').read_text())
    assert manifest['manifest_version'] == 3 and manifest['version'] == '0.3.5'

    def prepare(profile):
        target = profile / 'Extensions' / FDM
        shutil.copytree(package, target, ignore=shutil.ignore_patterns('_metadata'))
        update.write_json(profile / 'extensions.json', [str(target)])

    proof = {'personalProfileTouched': False, 'externalDownloadsRequested': False}
    with native_test_profile(app, prepare_profile=prepare) as (c, restart):
        wait_for(lambda: any(e['id'] == FDM and e['enabled']
                             for e in c('extensions', {})['extensions']))
        tab = c('open', {'url': 'about:blank'})['id']
        context = cdp(c, tab, 'Target.getTargetInfo')['targetInfo']['browserContextId']

        def workers():
            return [t for t in cdp(c, tab, 'Target.getTargets', {'filter': [{}]})['targetInfos']
                    if t['type'] == 'service_worker' and t.get('browserContextId') == context
                    and t['url'].startswith('chrome-extension://' + FDM + '/')]

        def evaluate(expression):
            if not workers():
                cdp(c, tab, 'ServiceWorker.enable')
                cdp(c, tab, 'ServiceWorker.startWorker', {'scopeURL': 'chrome-extension://' + FDM + '/'})
            matches = wait_for(workers)
            assert len(matches) == 1
            session = cdp(c, tab, 'Target.attachToTarget',
                          {'targetId': matches[0]['targetId'], 'flatten': True})['sessionId']
            try:
                def ready():
                    reply = cdp(c, tab, 'Runtime.evaluate', {'expression':
                        "typeof chrome!=='undefined' && chrome.runtime?.id", 'returnByValue': True}, session)
                    return reply.get('result', {}).get('value') == FDM
                wait_for(ready)
                result = cdp(c, tab, 'Runtime.evaluate', {'expression': expression,
                    'awaitPromise': True, 'returnByValue': True}, session)
                assert 'exceptionDetails' not in result, 'Owned FDM expression failed'
                return result.get('result', {}).get('value')
            finally:
                cdp(c, tab, 'Target.detachFromTarget', {'sessionId': session})

        assert evaluate('onCommand(false).then(()=>chrome.storage.local.get("enabled")).then(v=>v.enabled)') is False
        assert evaluate('onCommand(true).then(()=>chrome.storage.local.get("enabled")).then(v=>v.enabled)') is True
        assert evaluate('chrome.downloads.onCreated.hasListener(observe)') is True
        old_worker = workers()[0]['targetId']
        # Both profiles belong to this disposable QA data, never the personal app.
        # Do not call onCommand or reload/install: those conceal the wake defect.
        cdp(c, tab, 'ServiceWorker.enable')
        cdp(c, tab, 'ServiceWorker.stopAllWorkers')
        wait_for(lambda: not workers())
        assert evaluate('chrome.storage.local.get("enabled").then(v=>v.enabled)') is True
        assert workers()[0]['targetId'] != old_worker
        assert evaluate('chrome.downloads.onCreated.hasListener(observe)') is True, \
            'FDM lost automatic interception when its worker restarted'
        proof.update({'workerActuallyReplaced': True, 'savedAutomaticModeRetained': True,
                      'downloadListenerReboundWithoutStartupOrInstallation': True,
                      'build': c('status', {})['build']})
        restart()
        context = cdp(c, tab, 'Target.getTargetInfo')['targetInfo']['browserContextId']
        assert evaluate('chrome.storage.local.get("enabled").then(v=>v.enabled)') is True
        assert evaluate('chrome.downloads.onCreated.hasListener(observe)') is True
        proof['normalColdRestartRetainedListener'] = True
    if report:
        update.write_json(report, proof)
    print(json.dumps(proof))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--package', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    exercise(args.app, args.package, args.report)
