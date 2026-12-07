"""Merge native cookie records in memory for a separate prepared browser profile.

No default personal target, file export, encryption-key access or secret logging.
The caller supplies an already authenticated, profile-scoped native command.
Install only the resulting encrypted database through the storage transaction.
"""
import copy
import json
import math
import re
import time

FIELDS = ('name','value','domain','path','secure','httpOnly','sameSite','priority',
          'sameParty','sourceScheme','sourcePort','partitionKey')


def parameters(cookie):
    if not isinstance(cookie, dict):
        raise RuntimeError('Invalid native cookie record')
    if cookie.get('partitionKeyOpaque'):
        raise RuntimeError('Cannot transfer an opaque native cookie partition')
    if (any(not isinstance(cookie.get(key), str) for key in ('name','value','domain','path'))
            or not cookie['domain'] or not cookie['path'].startswith('/')
            or any(type(cookie.get(key)) is not bool for key in ('secure','httpOnly','session'))):
        raise RuntimeError('Invalid native cookie attributes')
    partition = cookie.get('partitionKey')
    if partition is not None:
        if (not isinstance(partition, dict) or set(partition) != {'topLevelSite','hasCrossSiteAncestor'}
                or not isinstance(partition['topLevelSite'], str)
                # Native SchemefulSite also supports registered browser sites.
                # Keep the source serialization; Chromium remains authoritative
                # for nonopaque site validity when creating the actual cookie.
                or not re.fullmatch(r'[A-Za-z][A-Za-z0-9+.-]*://[^\x00-\x20]*', partition['topLevelSite'])
                or type(partition['hasCrossSiteAncestor']) is not bool):
            raise RuntimeError('Unsupported native cookie partition')
    for field, allowed in (('sameSite', ('Strict','Lax','None')), ('priority', ('Low','Medium','High')),
                           ('sourceScheme', ('Unset','NonSecure','Secure'))):
        if field in cookie and cookie[field] not in allowed:
            raise RuntimeError('Invalid native cookie attributes')
    if 'sourcePort' in cookie and (type(cookie['sourcePort']) is not int or not -1 <= cookie['sourcePort'] <= 65535):
        raise RuntimeError('Invalid native cookie source port')
    result = {field:copy.deepcopy(cookie[field]) for field in FIELDS if field in cookie}
    if not cookie['session']:
        expires = cookie.get('expires')
        if type(expires) not in (int, float) or not math.isfinite(expires):
            raise RuntimeError('Invalid native cookie expiry')
        result['expires'] = expires
    return result


def identity(cookie):
    return (cookie['name'], cookie['domain'], cookie['path'],
            json.dumps(cookie.get('partitionKey'), sort_keys=True, separators=(',', ':')))


def records(rows, now):
    if not isinstance(rows, list) or len(rows) > 50000:
        raise RuntimeError('Native cookie snapshot exceeds its size limit')
    try:
        if len(json.dumps(rows, ensure_ascii=False, allow_nan=False).encode()) > 16 * 1024 * 1024:
            raise ValueError('size limit')
    except (TypeError, ValueError, RecursionError):
        raise RuntimeError('Invalid or excessive native cookie snapshot') from None
    result, seen = {}, set()
    for cookie in rows:
        parameters(cookie)
        key = identity(cookie)
        if key in seen:
            raise RuntimeError('Native cookie snapshot contains a duplicate identity')
        seen.add(key)
        if cookie['session'] or cookie['expires'] > now:
            result[key] = copy.deepcopy(cookie)
    return result


def merge_records(source, baseline, now):
    incoming, previous = records(source, now), records(baseline, now)
    expected = {**previous, **incoming}
    return [parameters(cookie) for cookie in incoming.values()], list(expected.values())


def verify_records(expected, actual, now):
    wanted, found = records(expected, now), records(actual, now)
    if (wanted.keys() != found.keys()
            or any(parameters(cookie) != parameters(found[key]) for key, cookie in wanted.items())):
        raise RuntimeError('Native cookie readback differs from the prepared generation')
    return {'verified':True,'cookies':len(found),
            'sessionCookies':sum(cookie['session'] for cookie in found.values()),
            'httpOnlyCookies':sum(cookie['httpOnly'] for cookie in found.values()),
            'partitionedCookies':sum('partitionKey' in cookie for cookie in found.values())}


def prepare(command, tab, source):
    # Validate every incoming record before the first native write.
    started = time.time()
    incoming = records(source, started)
    def cdp(method, params=None):
        return command('cdp', {'tab':tab,'method':method,'params':params or {}})
    baseline = cdp('Storage.getCookies')['cookies']
    additions, expected = merge_records(list(incoming.values()), baseline, started)
    for offset in range(0, len(additions), 100):
        cdp('Storage.setCookies', {'cookies':additions[offset:offset+100]})
    proof = verify_records(expected, cdp('Storage.getCookies')['cookies'], time.time())
    proof.update(sourceCookies=len(incoming), baselineCookies=len(records(baseline, started)),
                 retainedDestinationOnly=len(records(baseline, started).keys() - incoming.keys()), snapshotTimeUnix=started)
    return proof
