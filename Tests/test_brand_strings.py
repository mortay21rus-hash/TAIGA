import importlib.util,pathlib,struct,unittest
p=pathlib.Path(__file__).resolve().parents[1]/'Scripts/brand_strings.py'
spec=importlib.util.spec_from_file_location('brand_strings',p);module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
def pack():
 values=['История Chromium','Copyright The Chromium Authors','https://chromium.org — Chromium $1']
 payload=[s.encode('utf-16-le') for s in values];offset=12+24+4;entries=[]
 for id,data in zip([1,2,3],payload):entries.append(struct.pack('<HI',id,offset));offset+=len(data)
 return struct.pack('<IBxxxHH',5,2,3,1)+b''.join(entries)+struct.pack('<HI',0,offset)+struct.pack('<HH',4,0)+b''.join(payload)
class BrandingTests(unittest.TestCase):
 def test_aliases_and_utf16_are_retained(self):
  r=module.localized_strings(pack());self.assertEqual(r[1],r[4]);self.assertEqual(r[1],'История Chromium')
 def test_product_names_preserve_urls_placeholders_and_legal_notices(self):
  r=module.branding(pack(),'#define IDS_HISTORY_TITLE 1\n#define IDS_ABOUT_VERSION_COPYRIGHT 2\n#define IDS_LABEL 3\n')
  self.assertEqual(r['1'],'История TAIGA');self.assertNotIn('2',r);self.assertEqual(r['3'],'https://chromium.org — TAIGA $1')
 def test_truncated_index_is_rejected(self):
  with self.assertRaises(ValueError):module.localized_strings(pack()[:25])
 def test_out_of_bounds_resource_is_rejected(self):
  p=bytearray(pack());struct.pack_into('<I',p,14,len(p)+1)
  with self.assertRaises(ValueError):module.localized_strings(p)
 def test_unknown_pack_version_is_rejected(self):
  with self.assertRaises(ValueError):module.localized_strings(struct.pack('<I',99)+bytes(20))
if __name__=='__main__':unittest.main()
