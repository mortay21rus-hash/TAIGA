"""Read cookies through a same-owner clone while the actual destination stays cold."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import time

from check_webrtc import native_test_profile
import prepare_cookie_profile as cookie_profile
from prepare_site_storage import cookie_files
from cookie_transfer import verify_records
import taiga_update as update


def exercise(app):
    profiles = []
    with TemporaryDirectory(prefix='taiga-cookie-profile-check-') as temporary:
        work = Path(temporary).resolve()
        source = work/'source'
        result = work/'result'
        with native_test_profile(app, prepare_profile=profiles.append) as (command, restart):
            data, = profiles
            build=command('status',{})['build']
            tab = command('open', {'url':'about:blank#owned-cookie-profile'})['id']
            def cdp(method, params=None):
                return command('cdp', {'tab':tab,'method':method,'params':params or {}})
            cdp('Storage.setCookies', {'cookies':[
                {'name':'replace','value':'incoming','domain':'owned-cookie.invalid','path':'/',
                 'httpOnly':True,'secure':True,'expires':time.time()+86400},
                {'name':'session','value':'incoming-session','domain':'owned-cookie.invalid','path':'/',
                 'httpOnly':True,'secure':True},
                {'name':'partitioned','value':'incoming-partition','domain':'owned-cookie.invalid','path':'/',
                 'httpOnly':True,'secure':True,'expires':time.time()+86400,
                 'partitionKey':{'topLevelSite':'https://owned-top.invalid','hasCrossSiteAncestor':True}}]})
            incoming = cdp('Storage.getCookies')['cookies'];assert len(incoming)==3
            restart(before_launch=lambda:update.copy_profile(data, source))
            cdp('Storage.clearCookies')
            cdp('Storage.setCookies', {'cookies':[
                {'name':'replace','value':'previous','domain':'owned-cookie.invalid','path':'/',
                 'httpOnly':True,'secure':True,'expires':time.time()+86400},
                {'name':'retain','value':'independent','domain':'owned-independent.invalid','path':'/',
                 'httpOnly':True,'secure':True,'expires':time.time()+86400}]})
            previous = cdp('Storage.getCookies')['cookies'];assert len(previous)==2
            proof = None
            def prepare():
                nonlocal proof
                before = update.profile_hash(data, update.VOLATILE)
                assert hasattr(cookie_profile,'prepare'), 'Bind native cookie preparation to a cold destination'
                try:
                    cookie_profile.prepare(app,source/'Chromium/agent',data,'agent',incoming,work/'stale',
                                           expected_source_files={'Cookies':'changed-source'})
                except RuntimeError as error:
                    assert str(error)=='The native source export no longer matches its original files'
                else:
                    raise AssertionError('A stale native source export must not launch or publish a clone')
                assert not (work/'stale').exists()
                proof = cookie_profile.prepare(app, source/'Chromium/agent', data, 'agent', incoming, result,
                                               expected_source_files=cookie_files(source/'Chromium/agent'))
                assert update.profile_hash(data, update.VOLATILE)==before
                receipt = json.loads((result/'receipt.json').read_text())
                assert receipt['nativeReadback']['cookies']==4
                assert receipt['nativeReadback']['retainedDestinationOnly']==1
                saved=json.loads((result/'data/session-agent.json').read_text())
                assert all(row['url'].startswith('about:blank') for row in saved['tabs']), \
                    'Native maintenance arguments must not create an unexpected saved tab'
                with closing(sqlite3.connect(result/'data/Chromium/agent/Cookies')) as db:
                    assert db.execute('SELECT count(*) FROM cookies').fetchone()[0]==4
                    assert db.execute('SELECT count(*) FROM cookies WHERE length(value)>0 OR length(encrypted_value)=0').fetchone()[0]==0
            restart(before_launch=prepare)
            verify_records(previous, cdp('Storage.getCookies')['cookies'], time.time())
            assert command('geometry', {})['keychainUIBlocked']
            return {'build':build,'actualBaselineUnchanged':True,'nativeCloneColdReadback':True,
                    'encryptedPreparedCookies':4,'sessionAndPartitionPreserved':True,
                    'destinationOnlyCookieRetained':True,'staleSourceRefused':True,'keychainUIBlocked':True,
                    'personalProfilesTouched':False,'preparation':proof}


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app',type=Path)
    parser.add_argument('--report',type=Path)
    args=parser.parse_args()
    result=exercise(args.app)
    if args.report:update.write_json(args.report,result)
    print(json.dumps(result))
