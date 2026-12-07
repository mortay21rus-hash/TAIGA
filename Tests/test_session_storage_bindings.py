"""Exercise the native SNSS metadata exporter through its actual private pipe."""
import hashlib
import base64
import json
import os
from pathlib import Path
import struct
import subprocess
import sqlite3
from tempfile import TemporaryDirectory
import unittest
import zlib


def integer(value):
    return struct.pack('<i',value)


def string(value, utf16=False):
    raw=value.encode('utf-16le' if utf16 else 'utf-8')
    return integer(len(raw)//(2 if utf16 else 1))+raw+b'\0'*((-len(raw))%4)


def command(kind, body):
    return struct.pack('<HB',len(body)+1,kind)+body


def favicon_cache(path,addresses=('https://owned.invalid/private-url',)):
    def chunk(kind,data):
        return struct.pack('>I',len(data))+kind+data+struct.pack('>I',zlib.crc32(kind+data))
    png=(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',1,1,8,6,0,0,0))
         +chunk(b'IDAT',zlib.compress(b'\x00\x10\x80\x20\xff'))+chunk(b'IEND',b''))
    with sqlite3.connect(path) as db:
        db.executescript('CREATE TABLE icon_mapping(page_url TEXT,icon_id INTEGER);'
                         'CREATE TABLE favicon_bitmaps(id INTEGER,icon_id INTEGER,width INTEGER,height INTEGER,last_updated INTEGER,image_data BLOB);')
        db.executemany('INSERT INTO icon_mapping VALUES(?,1)',[(address,) for address in addresses])
        # A corrupt preferred bitmap must not hide the later valid image.
        db.execute('INSERT INTO favicon_bitmaps VALUES(1,1,32,32,2,?)',(b'broken image',))
        db.execute('INSERT INTO favicon_bitmaps VALUES(2,1,1,1,1,?)',(png,))
    return png


def fixture(namespace='11111111_2222_3333_4444_555555555555'):
    data=b'SNSS'+integer(102)+command(9,integer(10)+integer(0))
    for index,tab in enumerate((11,12)):
        body=(integer(tab)+integer(0)+string('https://owned.invalid/private-url')
              +string('owned-private-title',True)+string('owned-opaque-page-state')+integer(0)+integer(0))
        association=integer(tab)+string(namespace)
        data+=(command(0,integer(10)+integer(tab))+command(2,integer(tab)+integer(index))
               +command(6,integer(len(body))+body)+command(7,integer(tab)+integer(0))
               +command(19,integer(len(association))+association))
    return data+command(255,b'')


@unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session metadata exporter')
class NativeBindingsTests(unittest.TestCase):
    def setUp(self):
        self.tool=Path(os.environ['TAIGA_SESSION_BINDINGS_TOOL']).resolve(strict=True)
        self.identity='/owned/profile/Sessions/Session_12345'

    def run_tool(self,data,*arguments):
        return subprocess.run([str(self.tool),self.identity,*arguments],input=data,capture_output=True,timeout=30)

    def test_snapshot_and_identity_bound_without_website_contents(self):
        data=fixture();result=self.run_tool(data)
        self.assertEqual(result.returncode,0,result.stderr)
        parsed=json.loads(result.stdout)
        digest=hashlib.sha256(self.identity.encode()).hexdigest()
        self.assertEqual(parsed,{
            'version':1,'sessionSHA256':hashlib.sha256(data).hexdigest(),'sourceIdentitySHA256':digest,
            'importedTabs':2,'bindings':{f'session-import-{digest}-{tab}':'11111111_2222_3333_4444_555555555555' for tab in (11,12)},
            'unboundTabIDs':[],
        })
        for private in (b'owned.invalid',b'owned-private-title',b'owned-opaque-page-state',self.identity.encode()):
            self.assertNotIn(private,result.stdout+result.stderr)

    def test_invalid_namespace_has_no_partial_output(self):
        result=self.run_tool(fixture('private-invalid-namespace'))
        self.assertNotEqual(result.returncode,0)
        self.assertEqual(result.stdout,b'')
        self.assertEqual(result.stderr,b'Cannot export consistent native session bindings\n')

    def test_explicit_private_session_plan_matches_exact_binding_identities(self):
        result=self.run_tool(fixture(),'--include-session-plan')
        self.assertEqual(result.returncode,0,result.stderr)
        exported=json.loads(result.stdout)
        encoded=exported['savedSessionJSON'].encode()
        self.assertEqual(exported['savedSessionSHA256'],hashlib.sha256(encoded).hexdigest())
        session=json.loads(encoded)
        self.assertEqual({row['id'] for row in session['tabs']},set(exported['bindings']))
        self.assertIn(session['selected'],exported['bindings'])
        self.assertTrue(all(row['url']=='https://owned.invalid/private-url' for row in session['tabs']))
        self.assertNotIn(b'owned-opaque-page-state',result.stdout+result.stderr)

    def test_pipe_limit_is_enforced(self):
        result=self.run_tool(b'\0'*(64*1024*1024+1))
        self.assertNotEqual(result.returncode,0)
        self.assertEqual(result.stdout,b'')
        self.assertEqual(result.stderr,b'Cannot export consistent native session bindings\n')

    def test_explicit_plan_carries_decoded_cached_icons_without_changing_the_cache(self):
        with TemporaryDirectory() as temporary:
            cache=Path(temporary)/'Favicons';favicon_cache(cache);before=cache.read_bytes()
            result=self.run_tool(fixture(),'--include-session-plan','--favicon-cache',str(cache))
            self.assertEqual(result.returncode,0,result.stderr)
            exported=json.loads(result.stdout);plan=json.loads(exported['savedSessionJSON'])
            self.assertEqual(exported['savedSessionSHA256'],hashlib.sha256(exported['savedSessionJSON'].encode()).hexdigest())
            self.assertEqual(len(plan['tabs']),2)
            for tab in plan['tabs']:
                image=base64.b64decode(tab['favicon'],validate=True)
                self.assertTrue(image.startswith(b'\x89PNG\r\n\x1a\n'))
                self.assertLessEqual(len(image),65536)
            self.assertEqual(cache.read_bytes(),before)

    def test_missing_optional_icon_cache_does_not_prevent_session_transfer(self):
        result=self.run_tool(fixture(),'--include-session-plan','--favicon-cache','/owned/missing/Favicons')
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertTrue(all('favicon' not in row for row in json.loads(json.loads(result.stdout)['savedSessionJSON'])['tabs']))

    def test_saved_session_validator_uses_the_native_document_types(self):
        data=json.dumps({'tabs':[{'id':'target','url':'https://owned.invalid/private-url','title':'Owned','pinned':False}],
                         'selected':'target'}).encode()
        result=subprocess.run([str(self.tool),'--validate-saved-session'],input=data,capture_output=True,timeout=30)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertEqual(json.loads(result.stdout),{'version':1,'savedSessionSHA256':hashlib.sha256(data).hexdigest(),
                                                  'tabIDs':['target'],'selected':'target'})
        self.assertNotIn(b'owned.invalid',result.stdout+result.stderr)

    def test_saved_session_validator_rejects_duplicate_ids_and_bad_native_fields(self):
        row={'id':'target','url':'https://owned.invalid/','title':'Owned','pinned':False}
        for data in ({'tabs':[row,row]}, {'tabs':[{**row,'pinned':'false'}]},
                     {'tabs':[{**row,'favicon':'not-base64!'}]}, {'tabs':[{**row,'scroll':{'x':'bad','y':0}}]}):
            result=subprocess.run([str(self.tool),'--validate-saved-session'],input=json.dumps(data).encode(),
                                  capture_output=True,timeout=30)
            self.assertNotEqual(result.returncode,0)
            self.assertEqual(result.stdout,b'')


if __name__=='__main__':
    unittest.main()
