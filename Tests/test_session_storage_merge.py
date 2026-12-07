"""Per-tab Session Storage merges must preserve independent target namespaces."""
import hashlib
import unittest

from merge_session_storage import merge_records, namespace_for_tab

A='11111111_2222_3333_4444_555555555555'
B='aaaaaaaa_bbbb_cccc_dddd_eeeeeeeeeeee'
C='cccccccc_dddd_eeee_ffff_000000000000'
ORIGIN=b'https://owned.invalid/'
PARTITION=b'https://child.invalid/^0https://owned.invalid'


def namespace(space,key=ORIGIN):
    return b'namespace-'+space.encode()+b'-'+key


def data_key(ident,key=b'owned'):
    return b'map-'+str(ident).encode()+b'-'+key


def database(entries,data=None,next_id=0):
    return {b'version':b'1',b'next-map-id':str(next_id).encode(),**entries,**(data or {})}


class SessionMergeTests(unittest.TestCase):
    def test_deterministic_namespace_matches_native_embedder(self):
        digest=hashlib.sha1(b'TAIGA session namespace v1:owned-tab').hexdigest()[:32]
        expected='_'.join((digest[:8],digest[8:12],digest[12:16],digest[16:20],digest[20:]))
        self.assertEqual(namespace_for_tab('owned-tab'),expected)

    def test_two_same_origin_tabs_and_partitioned_frame_stay_distinct(self):
        source=database({namespace(A):b'1',namespace(B):b'2',namespace(A,PARTITION):b'3'},
                        {data_key(1):b'A\0',data_key(2):b'B\0',data_key(3):b'F\0'},4)
        baseline=database({namespace(C):b'1'},{data_key(1):b'T\0'},2)
        prefs={'unrelated':{'theme':'dark'},'taiga':{'unrelated':True,'session_storage_tabs':{'target':C}}}
        rows,merged,proof=merge_records(source,baseline,{'source-a':A,'source-b':B},prefs)
        self.assertEqual(merged['unrelated'],prefs['unrelated'])
        self.assertTrue(merged['taiga']['unrelated'])
        bindings=merged['taiga']['session_storage_tabs']
        self.assertEqual(bindings['target'],C)
        self.assertEqual(rows[namespace(C)],b'1')
        self.assertEqual(rows[data_key(1)],b'T\0')
        maps=[rows[namespace(bindings['source-a'])],rows[namespace(bindings['source-b'])],rows[namespace(bindings['source-a'],PARTITION)]]
        self.assertEqual(len(set(maps)),3)
        for ident,value in zip(maps,[b'A\0',b'B\0',b'F\0']):self.assertEqual(rows[data_key(int(ident))],value)
        self.assertEqual(proof['importedTabs'],2)
        self.assertEqual(proof['importedMaps'],3)
        self.assertEqual(source[data_key(1)],b'A\0')
        self.assertEqual(set(prefs['taiga']['session_storage_tabs']),{'target'})

    def test_source_shallow_clone_shares_one_remapped_map(self):
        source=database({namespace(A):b'8',namespace(B):b'8'},{data_key(8):b'v\0'},9)
        rows,prefs,_=merge_records(source,{}, {'first':A,'clone':B},{})
        bindings=prefs['taiga']['session_storage_tabs']
        self.assertEqual(rows[namespace(bindings['first'])],rows[namespace(bindings['clone'])])
        self.assertEqual(sum(k.startswith(b'map-') for k in rows),1)

    def test_current_native_schema_can_omit_counter_and_keeps_opaque_bytes(self):
        source={b'version':b'1',namespace(A):b'0',data_key(0,b''):b'\x00\xd8',data_key(0,b'\xed\xa0\x80'):b'\0\0'}
        rows,_,_=merge_records(source,{}, {'first':A},{})
        self.assertEqual(rows[data_key(0,b'')],b'\x00\xd8')
        self.assertEqual(rows[data_key(0,b'\xed\xa0\x80')],b'\0\0')

    def test_replacement_keeps_an_independent_target_clone(self):
        source=database({namespace(A):b'1'},{data_key(1):b'N\0'},2)
        baseline=database({namespace(B):b'4',namespace(C):b'4'},{data_key(4):b'O\0'},5)
        rows,prefs,_=merge_records(source,baseline,{'imported':A},{'taiga':{'session_storage_tabs':{'imported':B,'independent':C}}})
        self.assertEqual(prefs['taiga']['session_storage_tabs']['imported'],B)
        self.assertEqual(rows[namespace(C)],b'4')
        self.assertEqual(rows[data_key(4)],b'O\0')
        self.assertNotEqual(rows[namespace(B)],b'4')
        self.assertEqual(rows[data_key(int(rows[namespace(B)]))],b'N\0')

    def test_repeated_preparation_keeps_bindings_and_does_not_accumulate_old_maps(self):
        source=database({namespace(A):b'1'},{data_key(1):b'S\0'},2)
        baseline=database({namespace(C):b'1'},{data_key(1):b'T\0'},2)
        prefs={'taiga':{'session_storage_tabs':{'target':C}}}
        first,saved,_=merge_records(source,baseline,{'imported':A},prefs)
        second,repeated,_=merge_records(source,first,{'imported':A},saved)
        self.assertEqual(saved,repeated)
        self.assertEqual(len(first),len(second))
        self.assertEqual(second[data_key(1)],b'T\0')
        space=saved['taiga']['session_storage_tabs']['imported']
        self.assertEqual(second[data_key(int(second[namespace(space)]))],b'S\0')

    def test_empty_source_namespace_clears_matching_target_but_keeps_other_tabs(self):
        baseline=database({namespace(B):b'1',namespace(C):b'2'},{data_key(1):b'old\0',data_key(2):b'kept\0'},3)
        rows,prefs,proof=merge_records({},baseline,{'imported':A},{'taiga':{'session_storage_tabs':{'imported':B,'kept':C}}})
        self.assertNotIn(namespace(B),rows)
        self.assertNotIn(data_key(1),rows)
        self.assertEqual(rows[data_key(2)],b'kept\0')
        self.assertEqual(proof['emptyImportedTabs'],1)

    def test_fresh_maps_avoid_counter_and_orphan_rows(self):
        source=database({namespace(A):b'1'},{data_key(1):b'v\0'},2)
        baseline=database({namespace(C):b'1'},{data_key(1):b'k\0',data_key(50):b'orphan'},100)
        rows,prefs,_=merge_records(source,baseline,{'imported':A},{})
        self.assertEqual(rows[namespace(prefs['taiga']['session_storage_tabs']['imported'])],b'100')
        self.assertEqual(rows[b'next-map-id'],b'101')
        self.assertNotIn(data_key(50),rows)

    def test_aliases_may_not_cross_storage_keys(self):
        source=database({namespace(A):b'1',namespace(B,PARTITION):b'1'},next_id=2)
        with self.assertRaises(RuntimeError):merge_records(source,{}, {'first':A,'second':B},{})

    def test_unknown_or_damaged_schema_fails_before_returning_data(self):
        invalid=[{b'version':b'2'},database({b'unknown-private-key':b'private'}),
                 database({b'namespace-bad-'+ORIGIN:b'1'}),database({namespace(A):b'-1'}),
                 database({namespace(A):b'01'}),database({b'map-x-key':b'v'}),
                 database({namespace(A):b'9223372036854775807'})]
        for source in invalid:
            with self.subTest(schema=list(source)[:1]),self.assertRaises(RuntimeError):merge_records(source,{}, {'first':A},{})

    def test_native_binding_collision_is_refused(self):
        target=namespace_for_tab('imported')
        with self.assertRaises(RuntimeError):
            merge_records({}, {}, {'imported':A}, {'taiga':{'session_storage_tabs':{'independent':target}}})
        with self.assertRaises(RuntimeError):
            merge_records({},database({namespace(target):b'1'}),{'imported':A},{})

    def test_invalid_binding_or_preferences_are_refused(self):
        for bindings,prefs in [({'first':'bad'},{}),({'':'bad'},{}),({'\ud800':A},{}),({'first':A},{'taiga':False}),
                               ({'first':A},{'taiga':{'session_storage_tabs':[]}}),
                               ({'first':A},{'taiga':{'session_storage_tabs':{'other':'bad'}}})]:
            with self.assertRaises(RuntimeError):merge_records({}, {}, bindings,prefs)

# Native file preparation is also exercised when the pinned local tools exist.
import json
import os
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from merge_service_workers import database_rows, write_database
from test_session_storage_bindings import fixture, favicon_cache
import taiga_update as update


@unittest.skipUnless(os.environ.get('TAIGA_LEVELDB_SNAPSHOT_TOOL') and os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),
                     'Build the native snapshot and binding tools')
class NativeSessionMergeTests(unittest.TestCase):
    def setUp(self):
        self.temporary=TemporaryDirectory(prefix='taiga-session-merge-')
        self.root=Path(self.temporary.name).resolve()
        self.tool=Path(os.environ['TAIGA_LEVELDB_SNAPSHOT_TOOL']).resolve(strict=True)
        self.exporter=Path(os.environ['TAIGA_SESSION_BINDINGS_TOOL']).resolve(strict=True)
        self.source=self.root/'source';self.baseline=self.root/'baseline'
        self.source.mkdir();self.baseline.mkdir()
        write_database(self.tool,self.source/'Session Storage',database({namespace(A):b'1'},{data_key(1):b'S\0'},2))
        write_database(self.tool,self.baseline/'Session Storage',database({namespace(C):b'1'},{data_key(1):b'T\0'},50))
        self.session=self.source/'Session_1234';self.session.write_bytes(fixture(A))
        self.preferences=self.baseline/'Preferences'
        self.preferences.write_text(json.dumps({'custom':'keep','taiga':{'session_storage_tabs':{'independent':C}}}))
        self.output=self.root/'prepared'

    def tearDown(self):
        self.temporary.cleanup()

    def prepare(self,source=None):
        from merge_session_storage import merge
        return merge(self.tool,source or self.source/'Session Storage',self.baseline/'Session Storage',
                     self.session,'/owned/source/Sessions/Session_1234',self.exporter,self.preferences,self.output)

    def test_native_database_and_preferences_prepare_without_mutating_inputs(self):
        before={p:update.profile_hash(p) for p in (self.source,self.baseline)}
        proof=self.prepare()
        self.assertTrue(proof['verified'])
        self.assertEqual(proof['importedTabs'],2)
        self.assertEqual(proof['importedMaps'],1)
        self.assertEqual({p:update.profile_hash(p) for p in before},before)
        rows=database_rows(self.tool,self.output/'Session Storage')
        prefs=json.loads((self.output/'Preferences').read_text())
        self.assertEqual(prefs['custom'],'keep')
        bindings=prefs['taiga']['session_storage_tabs'];imported={k:v for k,v in bindings.items() if k!='independent'}
        self.assertEqual(len(imported),2)
        self.assertEqual({rows[namespace(v)] for v in imported.values()},{b'50'})
        self.assertEqual(rows[data_key(50)],b'S\0')
        self.assertEqual(rows[data_key(1)],b'T\0')
        plan=(self.output/'Imported Session.json').read_bytes()
        self.assertEqual(hashlib.sha256(plan).hexdigest(),proof['importedSessionHash'])
        self.assertEqual({row['id'] for row in json.loads(plan)['tabs']},set(imported))
        self.assertEqual((self.output/'Imported Session.json').stat().st_mode&0o777,0o600)
        self.assertEqual((self.output/'Preferences').stat().st_mode&0o777,0o600)
        self.assertEqual(self.output.stat().st_mode&0o777,0o700)

    def test_unsupported_schema_does_not_publish_partial_preparation(self):
        source=self.root/'bad-source';source.mkdir()
        write_database(self.tool,source/'Session Storage',database({b'unsupported':b'private'}))
        with self.assertRaises(RuntimeError):self.prepare(source/'Session Storage')
        self.assertFalse(self.output.exists())

    def test_cli_prepares_cached_favicons_in_the_bound_native_session_document(self):
        cache=self.source/'Favicons';favicon_cache(cache);before=cache.read_bytes()
        command=[sys.executable,str(Path(__file__).resolve().parents[1]/'Scripts/merge_session_storage.py')]
        for name,path in {'tool':self.tool,'source':self.source/'Session Storage','baseline':self.baseline/'Session Storage',
                          'source-session':self.session,'source-identity':'/owned/source/Sessions/Session_1234',
                          'bindings-tool':self.exporter,'preferences':self.preferences,'destination':self.output,'favicon-cache':cache}.items():
            command.extend(['--'+name,str(path)])
        result=subprocess.run(command,capture_output=True,timeout=30)
        self.assertEqual(result.returncode,0,result.stderr)
        proof=json.loads(result.stdout);plan=(self.output/'Imported Session.json').read_bytes()
        self.assertEqual(proof['importedSessionHash'],hashlib.sha256(plan).hexdigest())
        self.assertEqual(proof['importedFaviconTabs'],2)
        self.assertTrue(all(row.get('favicon') for row in json.loads(plan)['tabs']))
        self.assertEqual(cache.read_bytes(),before)

    def test_duplicate_target_preferences_do_not_publish_partial_preparation(self):
        self.preferences.write_text('{"custom":"keep","custom":"ambiguous"}')
        with self.assertRaises(RuntimeError):self.prepare()
        self.assertFalse(self.output.exists())

    def test_missing_source_associations_refuse_partial_transfer(self):
        original=fixture(A);clean=original[:8];offset=8
        while offset<len(original):
            size=int.from_bytes(original[offset:offset+2],'little')
            record=original[offset:offset+size+2]
            if record[2]!=19:clean+=record
            offset+=size+2
        self.session.write_bytes(clean)
        with self.assertRaises(RuntimeError):self.prepare()
        self.assertFalse(self.output.exists())

    def test_output_inside_an_input_profile_is_refused(self):
        self.output=self.source/'unsafe-output'
        with self.assertRaises(RuntimeError):self.prepare()
        self.assertFalse(self.output.exists())


if __name__=='__main__':unittest.main()
