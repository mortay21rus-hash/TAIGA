"""A staged framework and its signed copy must use matching native runtime data."""
import hashlib
import pathlib
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'Scripts'))
import accept_engine
import build_codec_engine
import engine_manifest
from test_engine_payload import signed_framework


class EngineRuntimeAssetsTests(unittest.TestCase):
 def setUp(self):
  self.root=pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
  self.sdk=self.root/'sdk';self.framework=self.sdk/'Release'/engine_manifest.FRAMEWORK
  self.framework.parent.mkdir(parents=True)
  self.framework.write_bytes(signed_framework(b'engine',b'SDK signature'))
  resources=self.framework.parent/'Resources';resources.mkdir()
  (resources/'resources.pak').write_bytes(b'page resources')
  (resources/'v8_context_snapshot.arm64.bin').write_bytes(b'new optimized snapshot')
  (resources/'icudtl.dat').write_bytes(b'ICU data')
  libraries=self.framework.parent/'Libraries';libraries.mkdir()
  (libraries/'native.dylib').write_bytes(signed_framework(b'native library',b'SDK signature'))
  header=self.sdk/'include/cef_version.h';header.parent.mkdir()
  header.write_text('#define CEF_COMMIT_HASH "'+'c'*40+'"\n'+''.join(
   f'#define CHROME_VERSION_{part} {value}\n' for part,value in zip(('MAJOR','MINOR','BUILD','PATCH'),(156,0,8078,88))))
  self.manifest={'cefCommit':'c'*40,'chromiumVersion':'156.0.8078.88','frameworkSHA256':hashlib.sha256(self.framework.read_bytes()).hexdigest(),
   'features':{'browserProtocolControl':True,'persistentExtensions':True},'proprietaryCodecs':True,'verified':False}
  self.app=SimpleNamespace(path=self.root/'Development.app',bundle='app.taiga.browser.dev',engine=self.manifest)
  self.app_framework=self.app.path/'Contents/Frameworks'/engine_manifest.FRAMEWORK
  shutil.copytree(self.framework.parent,self.app_framework.parent)
  self.app_framework.write_bytes(signed_framework(b'engine',b'Different app signature'))
  (self.app_framework.parent/'Libraries/native.dylib').write_bytes(signed_framework(b'native library',b'App signature'))
  self.enterContext(patch.object(accept_engine,'executable_owners',return_value=[]))

 def test_resigning_matching_engine_and_libraries_is_accepted(self):
  accept_engine.check_pair(self.sdk,self.manifest,self.app)

 def test_a_stale_v8_snapshot_is_refused_before_native_acceptance(self):
  (self.app_framework.parent/'Resources/v8_context_snapshot.arm64.bin').write_bytes(b'old snapshot')
  with self.assertRaisesRegex(ValueError,'runtime'):
   accept_engine.check_pair(self.sdk,self.manifest,self.app)

 def test_a_different_signed_library_is_refused_before_native_acceptance(self):
  (self.app_framework.parent/'Libraries/native.dylib').write_bytes(signed_framework(b'old library',b'App signature'))
  with self.assertRaisesRegex(ValueError,'runtime'):
   accept_engine.check_pair(self.sdk,self.manifest,self.app)

 def test_runtime_manifest_must_describe_the_actual_sdk_files(self):
  self.manifest['runtimeAssetsSHA256']='0'*64
  with self.assertRaisesRegex(ValueError,'runtime'):
   engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)

 def test_versioned_build_output_matches_a_flat_signed_distribution(self):
  base=self.framework.parent;version=base/'Versions/A';version.mkdir(parents=True)
  for entry in list(base.iterdir()):
   if entry.name!='Versions':entry.rename(version/entry.name)
  for name in (self.framework.name,'Libraries','Resources'):
   (base/name).symlink_to(pathlib.Path('Versions/A')/name)
  self.manifest['runtimeAssetsSHA256']=engine_manifest.framework_runtime_assets_sha256(self.framework)
  accept_engine.check_pair(self.sdk,self.manifest,self.app)

 def test_repacked_snapshot_cannot_reuse_an_older_native_acceptance_record(self):
  assets=engine_manifest.framework_runtime_assets_sha256(self.framework)
  self.manifest.update(verified=True,nativePlaybackVerified=True,runtimeAssetsSHA256=assets,nativeAcceptance={
   'applicationBuild':258,'applicationCDHash':'a'*40,
   'payloadSHA256':engine_manifest.framework_payload_sha256(self.framework),
   'resourcePacksSHA256':engine_manifest.framework_resource_packs_sha256(self.framework),
   'runtimeAssetsSHA256':assets,'codecCases':list(engine_manifest.NATIVE_CODEC_CASES),
   'extensionAfterRestart':True,'extensionManager':True})
  engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)
  (self.framework.parent/'Resources/v8_context_snapshot.arm64.bin').write_bytes(b'newer repacked snapshot')
  self.manifest['runtimeAssetsSHA256']=engine_manifest.framework_runtime_assets_sha256(self.framework)
  with self.assertRaisesRegex(ValueError,'acceptance evidence'):
   engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)

 def test_runtime_file_links_are_refused(self):
  (self.app_framework.parent/'Resources/aliased-snapshot.bin').symlink_to(self.framework.parent/'Resources/v8_context_snapshot.arm64.bin')
  with self.assertRaisesRegex(ValueError,'runtime'):
   accept_engine.check_pair(self.sdk,self.manifest,self.app)

 def test_completed_build_manifest_binds_assets_without_inheriting_acceptance(self):
  factory=getattr(build_codec_engine,'manifest_for_build',None)
  self.assertTrue(callable(factory),'Use one manifest producer for normal and isolated build outputs')
  gn=self.root/'args.gn';gn.write_text('proprietary_codecs=true\nffmpeg_branding="Chrome"\nchrome_pgo_phase=2\n')
  record=factory(build_codec_engine.DEFAULT_PIN,gn,self.framework)
  self.assertIs(record['verified'],False)
  self.assertNotIn('nativeAcceptance',record)
  self.assertNotIn('nativePlaybackVerified',record)
  self.assertEqual(record['gnArgsSHA256'],hashlib.sha256(gn.read_bytes()).hexdigest())
  self.assertEqual(record['runtimeAssetsSHA256'],engine_manifest.framework_runtime_assets_sha256(self.framework))
  engine_manifest.validate_engine_manifest(record,self.framework,build_codec_engine.SOURCE)

 def test_secondary_cookie_readback_does_not_accept_an_unchecked_primary_profile(self):
  vendor=self.root/'Vendor';vendor.mkdir()
  patch=vendor/'cef-taiga-session-cookies.patch';patch.write_bytes(b'early cookie restoration')
  self.manifest['features']['sessionCookieRestore']=True
  self.manifest['sessionCookiePatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
  self.manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
   'applicationBuild':259,'applicationCDHash':'a'*40,
   'payloadSHA256':engine_manifest.framework_payload_sha256(self.framework),
   'resourcePacksSHA256':engine_manifest.framework_resource_packs_sha256(self.framework),
   'codecCases':list(engine_manifest.NATIVE_CODEC_CASES),'extensionAfterRestart':True,
   'extensionManager':True,'sessionCookies':True})
  with self.assertRaisesRegex(ValueError,'requires primary profile cookie acceptance'):
   engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)
  self.manifest['nativeAcceptance']['primarySessionCookies']=True
  engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)


 def test_secondary_storage_readback_does_not_accept_an_unchecked_primary_profile(self):
  vendor=self.root/'Vendor';vendor.mkdir()
  for name,key in (('cef-taiga-session-storage.patch','cefSessionStoragePatchSHA256'),
                   ('chromium-taiga-session-storage.patch','chromiumSessionStoragePatchSHA256')):
   path=vendor/name;path.write_bytes(b'owned session storage correction')
   self.manifest[key]=hashlib.sha256(path.read_bytes()).hexdigest()
  self.manifest['features']['sessionStorageRestore']=True
  self.manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
   'applicationBuild':275,'applicationCDHash':'a'*40,
   'payloadSHA256':engine_manifest.framework_payload_sha256(self.framework),
   'resourcePacksSHA256':engine_manifest.framework_resource_packs_sha256(self.framework),
   'codecCases':list(engine_manifest.NATIVE_CODEC_CASES),'extensionAfterRestart':True,
   'extensionManager':True,'sessionStorage':True,'primaryExtensionPreferences':True})
  with self.assertRaisesRegex(ValueError,'requires primary profile session storage acceptance'):
   engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)
  self.manifest['nativeAcceptance']['primarySessionStorage']=True
  engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)

 def test_secondary_extension_checks_do_not_accept_unchecked_primary_preferences(self):
  vendor=self.root/'Vendor';vendor.mkdir()
  for name,key in (('cef-taiga-session-storage.patch','cefSessionStoragePatchSHA256'),
                   ('chromium-taiga-session-storage.patch','chromiumSessionStoragePatchSHA256')):
   path=vendor/name;path.write_bytes(b'owned session storage correction')
   self.manifest[key]=hashlib.sha256(path.read_bytes()).hexdigest()
  self.manifest['features']['sessionStorageRestore']=True
  self.manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
   'applicationBuild':278,'applicationCDHash':'a'*40,
   'payloadSHA256':engine_manifest.framework_payload_sha256(self.framework),
   'resourcePacksSHA256':engine_manifest.framework_resource_packs_sha256(self.framework),
   'codecCases':list(engine_manifest.NATIVE_CODEC_CASES),'extensionAfterRestart':True,
   'extensionManager':True,'sessionStorage':True,'primarySessionStorage':True})
  with self.assertRaisesRegex(ValueError,'requires primary profile extension preference acceptance'):
   engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)
  self.manifest['nativeAcceptance']['primaryExtensionPreferences']=True
  engine_manifest.validate_engine_manifest(self.manifest,self.framework,self.root)


if __name__=='__main__':unittest.main()
