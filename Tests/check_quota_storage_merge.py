"""Read merged named buckets, native IDB blobs and OPFS through the actual engine."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

from check_webrtc import native_test_profile, wait_for
from merge_quota_storage import merge, read_quota
from merge_file_system import merge as merge_file_system
import taiga_update as update

SCRIPT = r'''
const result = (() => {
  const query = new URLSearchParams(location.search);
  const mode = query.get('mode'), label = query.get('label');
  const request = r => new Promise((resolve, reject) => {
    r.onsuccess = () => resolve(r.result); r.onerror = () => reject(r.error);
  });
  const callback = action => new Promise((resolve,reject) => action(resolve,reject));
  async function legacyFiles(write) {
    const fs = await callback((ok,fail) => webkitRequestFileSystem(TEMPORARY,1024*1024,ok,fail));
    const dir = await callback((ok,fail) => fs.root.getDirectory('fixture',{create:write},ok,fail));
    async function save(name,text) {
      const entry = await callback((ok,fail) => dir.getFile(name,{create:true},ok,fail));
      const writer = await callback((ok,fail) => entry.createWriter(ok,fail));
      await new Promise((resolve,reject) => {
        writer.onwriteend=resolve; writer.onerror=reject; writer.write(new Blob([text]));
      });
    }
    if (write) {
      await save('record.txt','Legacy file ' + label);
      if (label === 'old') await save('obsolete.txt','obsolete');
    }
    const entry = await callback((ok,fail) => dir.getFile('record.txt',{},ok,fail));
    const file = await callback((ok,fail) => entry.file(ok,fail));
    const reader = dir.createReader(), names=[];
    for (;;) {
      const entries = await callback((ok,fail) => reader.readEntries(ok,fail));
      if (!entries.length) break;
      names.push(...entries.map(e=>e.name));
    }
    return {text:await file.text(), names:names.sort()};
  }
  async function database(factory, name, write) {
    const r = factory.open(name, 1);
    r.onupgradeneeded = () => r.result.createObjectStore('records');
    const db = await request(r);
    try {
      if (write) {
        const tx = db.transaction('records', 'readwrite');
        tx.objectStore('records').put({label, bytes:new Uint8Array([0,255,42]),
          blob:new Blob(['Native blob ' + label])}, 'record');
        await new Promise((resolve,reject) => {
          tx.oncomplete=resolve; tx.onabort=() => reject(tx.error);
        });
      }
      const item = await request(db.transaction('records').objectStore('records').get('record'));
      return item ? {label:item.label, bytes:[...item.bytes], blob:await item.blob.text()} : null;
    } finally { db.close(); }
  }
  async function bucket(name, write) {
    const b = await navigator.storageBuckets.open(name);
    const root = await b.getDirectory();
    if (write) {
      const file = await root.getFileHandle('record.txt', {create:true});
      const writer = await file.createWritable(); await writer.write('OPFS ' + label); await writer.close();
      const cache = await b.caches.open('fixture');
      await cache.put('/cached', new Response('Cached ' + label));
    }
    const idb = await database(b.indexedDB, 'fixture', write);
    const file = await root.getFileHandle('record.txt');
    const response = await (await b.caches.open('fixture')).match('/cached');
    return {idb, file:await (await file.getFile()).text(), cache:await response?.text()};
  }
  return (async () => {
    const write = mode === 'seed';
    const idb = await database(indexedDB, 'fixture', write);
    if (write && label === 'old') await database(indexedDB, 'obsolete', true);
    const notes = await bucket('notes', write);
    let additional;
    if (label === 'source') additional = await bucket('source-only', write);
    const value = {idb, databases:(await indexedDB.databases()).map(d=>d.name).sort(), notes, additional};
    if (query.has('legacy')) value.legacy = await legacyFiles(write);
    if (self === top) {
      value.partitioned = await new Promise((resolve,reject) => {
        const frame = document.createElement('iframe');
        const origin = 'http://partition.localhost:' + location.port;
        const listener = event => {
          if (event.source !== frame.contentWindow || event.origin !== origin) return;
          window.removeEventListener('message',listener); frame.remove();
          event.data.failed ? reject(new Error(event.data.failed)) : resolve(event.data.value);
        };
        window.addEventListener('message',listener);
        frame.src = origin + '/' + location.search; document.body.append(frame);
      });
    }
    return value;
  })();
})();
result.then(value => {
  window.fixtureResult = {value}; if (self !== top) parent.postMessage({value}, '*');
}, error => {
  window.fixtureResult = {failed:error.name}; if (self !== top) parent.postMessage({failed:error.name}, '*');
});
'''


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        body = ('<!doctype html><html lang="ru"><meta charset="utf-8"><title>TAIGA storage fixture</title>'
                '<body><script>' + SCRIPT + '</script>').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def exercise(app, report, file_system_tool=None):
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fixture)
    Thread(target=server.serve_forever, daemon=True).start()
    flags = ('--no-proxy-server', '--host-resolver-rules=MAP *.localhost 127.0.0.1, MAP * ~NOTFOUND')
    proof = {'personalProfileTouched': False, 'remoteRequests': False}
    try:
        with TemporaryDirectory(prefix='taiga-quota-native-') as temporary:
            root = Path(temporary).resolve()
            source = root / 'source'

            def prepare(profile):
                nonlocal current
                current = profile

            def fixture(c, host, mode, label):
                url = f'http://{host}.localhost:{server.server_port}/?mode={mode}&label={label}'
                if file_system_tool:
                    url += '&legacy=1'
                tab = c('open', {'url': url})['id']
                try:
                    value = wait_for(lambda: c('evaluate', {'tab':tab, 'expression':'window.fixtureResult ?? null'}))
                    assert 'failed' not in value, value
                    return value['value']
                finally:
                    c('close', {'tab':tab})

            current = None
            with native_test_profile(app, flags, prepare_profile=prepare) as (c, restart):
                expected = fixture(c, 'shared', 'seed', 'source')
                if file_system_tool:
                    source_only = fixture(c, 'source', 'seed', 'source')

                def snapshot():
                    source.mkdir(mode=0o700)
                    for name in ('WebStorage', 'IndexedDB', *(['File System'] if file_system_tool else [])):
                        update.copy(current / 'Chromium/agent' / name, source / name)
                    rows, _ = read_quota(source / 'WebStorage/QuotaManager')
                    proof['sourcePartitionedBuckets'] = sum('^' in row[1] for row in rows)
                    assert proof['sourcePartitionedBuckets'] > 0
                restart(before_launch=snapshot)

            with native_test_profile(app, flags, prepare_profile=prepare) as (c, restart):
                independent = fixture(c, 'target', 'seed', 'target')
                fixture(c, 'shared', 'seed', 'old')
                def install():
                    destination = root / 'merged'
                    profile = current / 'Chromium/agent'
                    # An unmapped directory must never be reused for a new site.
                    (profile / 'WebStorage/303').mkdir(mode=0o700)
                    proof['merge'] = merge(source, profile, destination)
                    assert max(new for old, new in proof['merge']['idMapping']) > 303
                    if file_system_tool:
                        (profile / 'File System/999').mkdir(mode=0o700)
                        fs_destination = root / 'file-system-merged'
                        proof['fileSystem'] = merge_file_system(file_system_tool, source / 'File System',
                                                               profile / 'File System', fs_destination)
                        assert proof['fileSystem']['newOrigins'] > 0
                        assert max(int(new) for old,new in proof['fileSystem']['moves']) > 999
                        (profile / 'File System').rename(root / 'previous-file-system')
                        fs_destination.rename(profile / 'File System')
                    for name in ('WebStorage', 'IndexedDB'):
                        (profile / name).rename(root / ('previous-' + name))
                        (destination / name).rename(profile / name)
                restart(before_launch=install)
                assert fixture(c, 'shared', 'read', 'source') == expected
                assert fixture(c, 'target', 'read', 'target') == independent
                if file_system_tool:
                    assert fixture(c, 'source', 'read', 'source') == source_only
                restart()
                assert fixture(c, 'shared', 'read', 'source') == expected
                assert fixture(c, 'target', 'read', 'target') == independent
                if file_system_tool:
                    assert fixture(c, 'source', 'read', 'source') == source_only
                proof.update({'build':c('status', {})['build'], 'namedBuckets':2,
                              'defaultAndNamedIDBBlobs':True, 'namedCacheResponses':True, 'OPFS':True,
                              'sourceReplacedMatching':True, 'independentDestinationRetained':True,
                              'coldRestartReadback':True,
                              'partitionedFrameStoresReadback':True, 'multiByteCacheBucketID':True,
                              'keychainUIBlocked':c('geometry', {})['keychainUIBlocked']})
                if file_system_tool:
                    proof['legacyFileSystemColdReadback'] = True
    finally:
        server.shutdown()
        server.server_close()
    if report:
        update.write_json(report, proof)
    print(json.dumps(proof))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--file-system-tool', type=Path)
    args = parser.parse_args()
    exercise(args.app, args.report, args.file_system_tool)
