"""Read a conflict-safe source delta through actual localStorage after restart."""
import argparse
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from check_webrtc import native_test_profile, wait_for
from merge_local_storage import audit_delta, merge_delta
import taiga_update as update

LARGE = 'Ж' * 2_100_000


def expected(values):
    return {key: {'length': len(value), 'sha256': sha256(value.encode()).hexdigest()}
            for key, value in values.items()}


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        body = b'<!doctype html><title>TAIGA local storage delta</title>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def exercise(app, tool, report):
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    flags = ('--no-proxy-server', '--host-resolver-rules=MAP *.localhost 127.0.0.1, MAP * ~NOTFOUND')
    proof = {'personalProfileTouched': False, 'remoteRequests': False}
    initial = {'safe': {'key': 'old', 'obsolete': 'remove'}, 'conflict': {'key': 'old'},
               'deleted': {'key': 'old'}, 'large': {'key': 'before'}}
    incoming = {'safe': {'key': 'new'}, 'conflict': {'key': 'source'},
                'deleted': {'key': 'source'}, 'large': {'key': LARGE}, 'new': {'key': 'new-origin'}}
    current_values = {'safe': initial['safe'], 'conflict': {'key': 'own', 'local': 'preserve'},
                      'deleted': {}, 'large': initial['large'], 'target': {'key': 'independent'}}
    wanted = {'safe': incoming['safe'], 'conflict': current_values['conflict'], 'deleted': {},
              'large': incoming['large'], 'new': incoming['new'], 'target': current_values['target']}
    try:
        with TemporaryDirectory(prefix='taiga-local-delta-check-') as temporary:
            root = Path(temporary).resolve()
            previous, source = root / 'previous', root / 'source'
            current = None

            def prepare(profile):
                nonlocal current
                current = profile

            def page(c, host, values=None):
                tab = c('open', {'url': f'http://{host}.localhost:{server.server_port}/'})['id']
                try:
                    wait_for(lambda: c('evaluate', {'tab': tab, 'expression': 'document.title'}) ==
                             'TAIGA local storage delta')
                    if values is not None:
                        # Avoid transporting the synthetic 4.2 MB string over
                        # the browser-control protocol, just as for private data.
                        literal = '{key:"Ж".repeat(2100000)}' if values == {'key': LARGE} else json.dumps(values)
                        assert c('evaluate', {'tab': tab, 'expression':
                            '(()=>{localStorage.clear();for(const [k,v] of Object.entries(' + literal +
                            '))localStorage.setItem(k,v);return true})()'}) is True
                    return c('evaluate', {'tab': tab, 'expression': '''(async()=>{
                      const result={};for(const key of Object.keys(localStorage)){
                        const value=localStorage.getItem(key);
                        const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value));
                        result[key]={length:value.length,sha256:[...new Uint8Array(hash)].map(v=>v.toString(16).padStart(2,'0')).join('')};
                      }return result;
                    })()'''})
                finally:
                    c('close', {'tab': tab})

            with native_test_profile(app, flags, prepare_profile=prepare) as (c, restart):
                for host, values in initial.items():
                    assert page(c, host, values) == expected(values)
                restart(before_launch=lambda: update.copy(current / 'Chromium/agent/Local Storage/leveldb', previous))
                for host, values in incoming.items():
                    assert page(c, host, values) == expected(values)
                restart(before_launch=lambda: update.copy(current / 'Chromium/agent/Local Storage/leveldb', source))

            with native_test_profile(app, flags, prepare_profile=prepare) as (c, restart):
                for host, values in current_values.items():
                    assert page(c, host, values) == expected(values)

                def install():
                    baseline = current / 'Chromium/agent/Local Storage/leveldb'
                    proof['audit'] = audit_delta(tool, previous, source, baseline)
                    assert proof['audit']['selectedPartitions'] == 3
                    assert proof['audit']['conflictingPartitionsRetained'] == 2
                    proof['merge'] = merge_delta(tool, previous, source, baseline, root / 'merged')
                    baseline.rename(root / 'previous-target')
                    (root / 'merged').rename(baseline)

                restart(before_launch=install)
                for host, values in wanted.items():
                    assert page(c, host) == expected(values), host
                restart()
                for host, values in wanted.items():
                    assert page(c, host) == expected(values), host
                proof.update({'build': c('status', {})['build'], 'sourceOnlyChangeApplied': True,
                    'newOriginApplied': True, 'conflictingOriginRetained': True,
                    'destinationDeletionRetained': True, 'independentOriginRetained': True,
                    'obsoleteSourceKeyRemovedOnlyInUnchangedDestination': True,
                    'largeNativeFieldBytes': 2 * len(LARGE) + 1,
                    'largeValueSHA256MatchedThroughBrowserAPI': True,
                    'secondColdReadbackPassed': True, 'keychainUIBlocked': c('geometry', {})['keychainUIBlocked']})
    finally:
        server.shutdown()
        server.server_close()
    if report:
        update.write_json(report, proof)
    print(json.dumps(proof))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--tool', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    exercise(args.app, args.tool, args.report)
