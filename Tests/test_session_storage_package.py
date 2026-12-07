"""Session transfer packages must compose coherent root/native metadata."""
from pathlib import Path
from types import SimpleNamespace
from tempfile import TemporaryDirectory
import hashlib,json,os,shutil,unittest
from session_storage_package import compose_session, require_session_engine, validate_namespaces, read_transfer, validate_document


class SessionCompositionTests(unittest.TestCase):
    def test_independent_tabs_order_icons_and_selection_survive(self):
        existing={'tabs':[{'id':'same-url-old','url':'https://owned.test/','title':'Target','pinned':False,'favicon':'aWNvbg=='}],'selected':'same-url-old'}
        imported={'tabs':[{'id':'new-id','url':'https://owned.test/','title':'Source','pinned':True}],'selected':'new-id'}
        merged=compose_session(existing,imported)
        self.assertEqual(merged['tabs'],existing['tabs']+imported['tabs'])
        self.assertEqual(merged['selected'],'same-url-old')
        self.assertEqual(len(existing['tabs']),1)

    def test_same_source_identity_is_replaced_in_place_without_duplicates(self):
        old={'id':'imported','url':'https://old.test/','title':'Old','pinned':False,'favicon':'aWNvbg=='}
        new={'id':'imported','url':'https://new.test/','title':'New','pinned':True}
        merged=compose_session({'tabs':[old],'selected':'imported'},{'tabs':[new],'selected':'imported'})
        self.assertEqual(merged,{'tabs':[new],'selected':'imported'})
        # An old page icon must not be assigned to a different imported address.
        new={**new,'url':old['url']}
        self.assertEqual(compose_session({'tabs':[old]}, {'tabs':[new]})['tabs'][0]['favicon'],old['favicon'])

    def test_empty_or_stale_selection_uses_the_imported_selection(self):
        imported={'tabs':[{'id':'source','url':'https://owned.test/','title':'Source','pinned':False}],'selected':'source'}
        self.assertEqual(compose_session({'tabs':[],'selected':'stale'},imported)['selected'],'source')

    def test_old_or_unverified_personal_engines_are_refused(self):
        for bundle,verified,feature in [('app.taiga.browser',False,True),('app.taiga.browser',True,False),('app.taiga.browser.agent',False,True)]:
            app=SimpleNamespace(bundle=bundle,engine={'verified':verified,'features':{'sessionStorageRestore':feature}})
            with self.assertRaises(RuntimeError):require_session_engine(app)
        require_session_engine(SimpleNamespace(bundle='app.taiga.browser.dev',engine={'verified':False,'features':{'sessionStorageRestore':True}}))
        require_session_engine(SimpleNamespace(bundle='app.taiga.browser',engine={'verified':True,'features':{'sessionStorageRestore':True}}))

    def test_explicit_and_derived_namespace_collisions_are_refused(self):
        from merge_session_storage import namespace_for_tab
        with self.assertRaises(RuntimeError):validate_namespaces({'first':'','second':namespace_for_tab('first')})
        with self.assertRaises(RuntimeError):validate_namespaces({'first':'bad-guid'})


@unittest.skipUnless(os.environ.get('TAIGA_SESSION_BINDINGS_TOOL'),'Build the native session codec')
class NativeSessionDocumentTests(unittest.TestCase):
    def setUp(self):
        self.temp=TemporaryDirectory();self.root=Path(self.temp.name).resolve()
        self.app=SimpleNamespace(path=self.root/'App.app',bundle='app.taiga.browser.dev',engine={'features':{'sessionStorageRestore':True}})
        helper=self.app.path/'Contents/Helpers/TAIGA Session Codec';helper.parent.mkdir(parents=True)
        shutil.copy2(os.environ['TAIGA_SESSION_BINDINGS_TOOL'],helper)

    def tearDown(self):self.temp.cleanup()

    def test_native_decoder_validates_bytes_without_exporting_page_data(self):
        data=json.dumps({'tabs':[{'id':'tab','url':'https://owned.test/private','title':'Owned','pinned':False}],'selected':'tab'}).encode()
        record=validate_document(self.app,data)
        self.assertEqual(record['tabIDs'],['tab'])
        self.assertEqual(record['savedSessionSHA256'],hashlib.sha256(data).hexdigest())
        self.assertNotIn('owned.test',json.dumps(record))

    def test_native_decoder_refuses_malformed_existing_session(self):
        data=b'{"tabs":[{"id":"tab","url":"https://owned.test/","title":"Owned","pinned":"false"}]}'
        with self.assertRaises(RuntimeError):validate_document(self.app,data)


if __name__=='__main__':unittest.main()
