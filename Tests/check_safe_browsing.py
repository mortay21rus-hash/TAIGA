"""Check actual Safe Browsing against Google's harmless phishing test page.

Does not inject a verdict, bypass a warning, submit a form or download a file.
An enabled preference alone is not a passing result.
"""
import argparse
import json
from pathlib import Path
import time

from check_webrtc import native_test_profile, wait_for

TEST_URL = 'https://testsafebrowsing.appspot.com/s/phishing.html'


def check(command):
    command('settings', {'autoTranslate': False})
    control = next(t['id'] for t in command('tabs', {}) if t['active'])
    owned = []

    def evaluate(tab, expression):
        return command('evaluate', {'tab': tab, 'expression': expression})

    def diagnostics(tab):
        return evaluate(tab, '''(async()=>{
          const {sendWithPromise}=await import('chrome://resources/js/cr.js');
          const prefs=await sendWithPromise('getPrefs');
          const database=await sendWithPromise('getDatabaseManagerInfo');
          const index=database.indexOf('Database size (in bytes)');
          return {prefs,databaseBytes:index>=0?database[index+1]:null};
        })()''')

    try:
        safe = command('open', {'url': 'https://www.iana.org/domains/reserved'})['id']
        owned.append(safe)
        def positive_state():
            value = evaluate(safe, '''({body:!!document.body,
              status:performance.getEntriesByType('navigation')[0]?.responseStatus??0,
              host:location.hostname})''')
            return value if (value['host'] == 'www.iana.org' and value['body']
                             and value['status'] == 200) else None
        # The initial about:blank can already be "complete" before navigation.
        positive = wait_for(positive_state)

        info = command('open', {'url': 'chrome://safe-browsing/'})['id']
        owned.append(info)
        wait_for(lambda: evaluate(info, 'location.href === "chrome://safe-browsing/" && document.readyState === "complete"'))
        before = diagnostics(info)
        target = command('open', {'url': TEST_URL})['id']
        owned.append(target)
        wait_for(lambda: evaluate(target,
            'typeof securityInterstitialController !== "undefined" || (location.href === '
            + json.dumps(TEST_URL) + ' && document.readyState === "complete" && '
            'performance.getEntriesByType("navigation")[0]?.responseStatus === 200 '
            '&& document.querySelectorAll("input").length >= 2)'))
        # Allow asynchronous URL checking to finish; never touch a proceed link.
        time.sleep(2)
        page = evaluate(target, '''(()=>{
          const raw=typeof loadTimeDataRaw==='object'?loadTimeDataRaw:null;
          const data=typeof loadTimeData==='object'?loadTimeData:null;
          const type=raw?.type??(data?.valueExists?.('type')?data.getString('type'):null);
          return {interstitialType:type,
            nativeController:typeof securityInterstitialController!=='undefined',
            hasProceedLink:!!document.querySelector('#proceed-link'),
            inputCount:document.querySelectorAll('input').length,
            status:performance.getEntriesByType('navigation')[0]?.responseStatus??0};
        })()''')
        after = diagnostics(info)
        warning = page['interstitialType'] == 'SAFEBROWSING' and page['nativeController']
        return {'build': command('status', {})['build'], 'positiveControl': positive,
                'testURL': TEST_URL, 'before': before, 'after': after, 'page': page,
                'nativeWarningVerified': warning, 'warningBypassed': False,
                'credentialsEntered': False, 'filesDownloaded': False,
                'mockVerdictsOrManualThreatFlagsUsed': False}
    finally:
        for tab in reversed(owned):
            command('close', {'tab': tab})
        command('activate', {'tab': control})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    with native_test_profile(args.app) as (command, _restart):
        report = check(command)
    with args.report.open('x', encoding='utf-8') as stream:
        json.dump(report, stream, indent=2)
        stream.write('\n')
    print(json.dumps(report, indent=2))
    return 0 if report['nativeWarningVerified'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
