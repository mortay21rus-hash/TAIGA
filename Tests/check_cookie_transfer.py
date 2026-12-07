"""Native nonempty cookie merge and encrypted cold restart in a disposable profile."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Scripts'))
from check_webrtc import native_test_profile
from cookie_transfer import prepare, merge_records, verify_records
import taiga_update as update


def exercise(app):
    profiles = []
    flags = ('--proxy-server=http://127.0.0.1:9', '--proxy-bypass-list=<-loopback>',
             '--host-resolver-rules=MAP * ~NOTFOUND')
    with native_test_profile(app, flags, prepare_profile=profiles.append) as (command, restart):
        profile, = profiles
        tab = command('open', {'url':'about:blank#owned-cookie-merge'})['id']
        def cdp(method, params=None):
            return command('cdp', {'tab':tab, 'method':method, 'params':params or {}})
        expires = time.time() + 86400
        base = {'domain':'.cookie-transfer.invalid','path':'/','secure':True,'httpOnly':True,
                'sameSite':'Lax','priority':'High','sourceScheme':'Secure','sourcePort':443,'expires':expires}
        session = {key:value for key,value in base.items() if key != 'expires'}
        cdp('Storage.setCookies', {'cookies':[
            {**base,'name':'shared','value':'source'},
            {**session,'name':'source-session','value':'session'},
            {**base,'name':'source-partitioned','value':'partitioned','sameSite':'None','httpOnly':False,
             'partitionKey':{'topLevelSite':'https://top.cookie.invalid','hasCrossSiteAncestor':True}},
            {**base,'name':'source-browser-partition','value':'browser-partition','sameSite':'None',
             'partitionKey':{'topLevelSite':'chrome-search://local-ntp','hasCrossSiteAncestor':True}},
        ]})
        source = cdp('Storage.getCookies')['cookies']
        assert len(source) == 4
        cdp('Storage.clearCookies')
        cdp('Storage.setCookies', {'cookies':[
            {**base,'name':'shared','value':'previous','httpOnly':False},
            {**base,'name':'target-only','value':'retained'},
        ]})
        baseline = cdp('Storage.getCookies')['cookies']
        assert len(baseline) == 2
        rejected = [{**source[0], 'name':f'owned-preflight-{index}'} for index in range(100)]
        rejected.append({**source[0], 'name':'owned-opaque', 'partitionKeyOpaque':True})
        try:
            prepare(command, tab, rejected)
        except RuntimeError:
            pass
        else:
            raise AssertionError('An opaque source partition was accepted')
        verify_records(baseline, cdp('Storage.getCookies')['cookies'], time.time())
        _, expected = merge_records(source, baseline, time.time())
        applied = prepare(command, tab, source)

        def readback():
            actual = cdp('Storage.getCookies')['cookies']
            assert {row['name']:row['value'] for row in actual} == {
                'shared':'source','source-session':'session','source-partitioned':'partitioned','target-only':'retained',
                'source-browser-partition':'browser-partition',
            }, 'The owned native cookie union differs'
            return verify_records(expected, actual, time.time())

        first = readback()
        restart()
        cold = readback()
        database = profile / 'Chromium/agent/Cookies'
        with closing(sqlite3.connect(database.as_uri() + '?mode=ro', uri=True)) as db:
            total, encrypted, plain = db.execute('SELECT count(*),sum(length(encrypted_value)>0),sum(length(value)>0) FROM cookies').fetchone()
        assert (total, encrypted, plain) == (5, 5, 0), 'The native destination is not completely encrypted'
        report = {'developmentBuild':int(command('status', {})['build']),
                  'sourcePreferredUnion':True,'destinationOnlySignInRetained':True,
                  'invalidSourceLeftDestinationUnchanged':True,
                  'nativeAttributeReadback':first,'coldNativeReadback':cold,'apply':applied,
                  'encryptedCookies':encrypted,'plaintextCookies':plain,
                  'keychainUIBlocked':command('geometry', {})['keychainUIBlocked'],
                  'personalProfilesTouched':False,'realWebsiteAuthenticationClaimed':False}
    report['cleanNativeShutdownChecked'] = True
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    proof = exercise(args.app)
    if args.report:
        update.write_json(args.report, proof)
    print(json.dumps(proof))


if __name__ == '__main__':
    main()
