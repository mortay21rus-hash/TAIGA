"""Read-only proof for a restored tab that has since navigated."""
import sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Scripts'))
import taiga_update as update

class NativeHistory:
    def __init__(self,entries,index):self.entries=entries;self.index=index;self.calls=[]
    def command(self,action,args):
        self.calls.append((action,args))
        return {'entries':[{'url':url} for url in self.entries],'currentIndex':self.index}

class NavigationProofTests(unittest.TestCase):
    def setUp(self):
        self.old=[{'id':'owned','url':'https://example.test/first','pinned':False}]
        self.new=[{'id':'owned','url':'https://example.test/next','pinned':False}]
    def test_current_navigation_keeps_original_native_entry(self):
        c=NativeHistory([self.old[0]['url'],self.new[0]['url']],1)
        self.assertEqual(update.navigated_tabs_proof(self.old,self.new,c),['owned'])
        self.assertEqual(c.calls,[('cdp',{'tab':'owned','method':'Page.getNavigationHistory'})])
    def test_original_url_missing_rejects_proof(self):
        self.assertIsNone(update.navigated_tabs_proof(self.old,self.new,NativeHistory([self.new[0]['url']],0)))
    def test_wrong_current_native_entry_rejects_proof(self):
        self.assertIsNone(update.navigated_tabs_proof(self.old,self.new,NativeHistory([self.old[0]['url'],self.new[0]['url']],0)))
    def test_tab_identity_pin_and_order_stay_exact(self):
        c=NativeHistory([self.old[0]['url'],self.new[0]['url']],1)
        for changes in [{'id':'other'},{'pinned':True}]:
            with self.subTest(changes=changes):self.assertIsNone(update.navigated_tabs_proof(self.old,[dict(self.new[0],**changes)],c))
        self.assertIsNone(update.navigated_tabs_proof(self.old,self.new+self.new,c))
        self.assertEqual(c.calls,[])
