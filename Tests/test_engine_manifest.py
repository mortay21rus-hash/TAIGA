import hashlib,importlib.util,pathlib,tempfile,unittest
from test_engine_payload import signed_framework

spec=importlib.util.spec_from_file_location('engine_manifest',pathlib.Path(__file__).resolve().parents[1]/'Scripts/engine_manifest.py')
manifest_module=importlib.util.module_from_spec(spec);spec.loader.exec_module(manifest_module)

class EngineManifestTests(unittest.TestCase):
 def test_candidate_patch_variant_does_not_replace_accepted_release_binding(self):
  for version in ['156.0.8078.88','156.0.8078.114']:
   with self.subTest(version=version),tempfile.TemporaryDirectory() as d:
    root=pathlib.Path(d);binary,manifest=self.fixture(root)
    base=root/'Vendor/chromium-taiga-fdm-routing.patch';base.write_bytes(b'accepted routing patch')
    variant=root/'Vendor/8078-114/chromium-taiga-fdm-routing.patch';variant.parent.mkdir();variant.write_bytes(b'candidate routing patch')
    selected=variant if version.endswith('.114') else base
    manifest.update(chromiumVersion=version,fdmPublicTransferPatchSHA256=hashlib.sha256(selected.read_bytes()).hexdigest())
    manifest['features']['fdmPublicTransfer']=True
    manifest_module.validate_engine_manifest(manifest,binary,root)
    selected.write_bytes(b'changed selected routing patch')
    with self.assertRaisesRegex(ValueError,'chromium-taiga-fdm-routing.patch'):
     manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_deferred_history_scroll_requires_exact_native_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-history-scroll.patch';patch.write_bytes(b'defer throttled history scroll')
   manifest['features']['deferredHistoryScrollRestore']=True
   with self.assertRaisesRegex(ValueError,'historyScrollPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['historyScrollPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different scroll policy')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-history-scroll.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_verified_deferred_history_scroll_requires_real_frame_acceptance(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   binary.write_bytes(signed_framework(b'engine',b'owned signature'))
   manifest['frameworkSHA256']=hashlib.sha256(binary.read_bytes()).hexdigest()
   resources=binary.parent/'Resources';resources.mkdir();(resources/'resources.pak').write_bytes(b'owned resources')
   patch=root/'Vendor/chromium-taiga-history-scroll.patch';patch.write_bytes(b'defer throttled history scroll')
   manifest['features']['deferredHistoryScrollRestore']=True
   manifest['historyScrollPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
    'applicationBuild':312,'applicationCDHash':'a'*40,'codecCases':list(manifest_module.NATIVE_CODEC_CASES),
    'extensionAfterRestart':True,'extensionManager':True,
    'payloadSHA256':manifest_module.framework_payload_sha256(binary),
    'resourcePacksSHA256':manifest_module.framework_resource_packs_sha256(binary)})
   with self.assertRaisesRegex(ValueError,'native all-frame scroll acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['nativeAcceptance']['allFrameMemory']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_independent_safe_browsing_claim_requires_native_patch_binding(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features']['independentSafeBrowsingUpdates']=True
   with self.assertRaisesRegex(ValueError,'safeBrowsingPolicyPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_independent_safe_browsing_rejects_a_changed_policy_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-safe-browsing.patch';patch.write_bytes(b'native provider policy')
   manifest['features']['independentSafeBrowsingUpdates']=True
   manifest['safeBrowsingPolicyPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different policy')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-safe-browsing.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_legacy_safe_browsing_sdk_needs_no_new_policy_claim(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features']['independentSafeBrowsingUpdates']=False
   manifest_module.validate_engine_manifest(manifest,binary,root)
 def fixture(self,root):
  framework=root/'framework';framework.write_bytes(b'framework fixture')
  vendor=root/'Vendor';vendor.mkdir()
  first=vendor/'cef-taiga-activation.patch';first.write_bytes(b'CEF activation patch')
  second=vendor/'chromium-taiga-activation.patch';second.write_bytes(b'Chromium activation patch')
  manifest={'features':{'nativeTabActivation':True},'frameworkSHA256':hashlib.sha256(framework.read_bytes()).hexdigest(),'cefActivationPatchSHA256':hashlib.sha256(first.read_bytes()).hexdigest(),'activationPatchSHA256':hashlib.sha256(second.read_bytes()).hexdigest()}
  return framework,manifest
 def test_site_privacy_binds_native_policy_and_verification(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   for name,field in [('google','googlePrivacyPatchSHA256'),('site','sitePrivacyPatchSHA256')]:
    patch=root/f'Vendor/chromium-taiga-{name}-privacy.patch'
    patch.write_text(name)
    manifest[field]=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest['features']['sitePrivacy']=True
   with self.assertRaisesRegex(ValueError,'network policy'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['features']['googleServicePrivacy']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)
   binary.write_bytes(signed_framework(b'engine',b'owned signature'))
   manifest['frameworkSHA256']=hashlib.sha256(binary.read_bytes()).hexdigest()
   resources=binary.parent/'Resources';resources.mkdir();(resources/'resources.pak').write_bytes(b'owned resources')
   manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
    'applicationBuild':490,'applicationCDHash':'a'*40,'codecCases':list(manifest_module.NATIVE_CODEC_CASES),
    'extensionAfterRestart':True,'extensionManager':True,'googleServicePrivacy':True,
    'payloadSHA256':manifest_module.framework_payload_sha256(binary),
    'resourcePacksSHA256':manifest_module.framework_resource_packs_sha256(binary)})
   with self.assertRaisesRegex(ValueError,'site privacy requires native acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['nativeAcceptance']['sitePrivacy']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_text('changed')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-site-privacy.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_current_activation_framework_and_patch_binding_are_accepted(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_legacy_manifest_does_not_require_activation_patches(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root);manifest['features']={};manifest.pop('activationPatchSHA256');manifest.pop('cefActivationPatchSHA256')
   manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_activation_claim_requires_both_patch_fingerprints(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root);manifest.pop('cefActivationPatchSHA256')
   with self.assertRaises(ValueError):manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_source_patch_change_rejects_the_stale_sdk(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root);(root/'Vendor/chromium-taiga-activation.patch').write_bytes(b'changed patch')
   with self.assertRaises(ValueError):manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_framework_change_rejects_the_stale_manifest(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root);binary.write_bytes(b'different framework')
   with self.assertRaises(ValueError):manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_non_boolean_feature_is_rejected(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root);manifest['features']['nativeTabActivation']='true'
   with self.assertRaises(ValueError):manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_verified_package_installs_reject_a_stale_installer_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-packages.patch';patch.write_bytes(b'package permission workflow')
   manifest['features']['verifiedPackageInstalls']=True
   manifest['packagePatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'updated package permission workflow')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-packages.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
 def network_fixture(self,root):
  binary,manifest=self.fixture(root)
  patch=root/'Vendor/cef-taiga-network.patch';patch.write_bytes(b'CEF extension network patch')
  manifest['features']['nativeExtensionNetwork']=True
  manifest['cefExtensionNetworkPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
  return binary,manifest,patch
 def test_network_claim_accepts_matching_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest,_=self.network_fixture(root)
   manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_network_claim_requires_patch_fingerprint(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest,_=self.network_fixture(root);manifest.pop('cefExtensionNetworkPatchSHA256')
   with self.assertRaisesRegex(ValueError,'cefExtensionNetworkPatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_network_patch_change_rejects_stale_sdk(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest,patch=self.network_fixture(root);patch.write_bytes(b'different network patch')
   with self.assertRaisesRegex(ValueError,'cef-taiga-network.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_false_network_capability_does_not_require_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest,patch=self.network_fixture(root);manifest['features']['nativeExtensionNetwork']=False;manifest.pop('cefExtensionNetworkPatchSHA256');patch.unlink()
   manifest_module.validate_engine_manifest(manifest,binary,root)
 def test_flat_surface_claim_requires_its_patch_and_rejects_changes(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-surfaces.patch';patch.write_bytes(b'flat embedded surfaces')
   manifest['features']['flatEmbeddedSurfaces']=True
   with self.assertRaisesRegex(ValueError,'surfacePatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['surfacePatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'changed surface behavior')
   with self.assertRaisesRegex(ValueError,'cef-taiga-surfaces.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_native_session_claim_requires_its_patch_and_rejects_changes(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-session.patch';patch.write_bytes(b'native session owner')
   manifest['features']['nativeSessionRestore']=True
   with self.assertRaisesRegex(ValueError,'sessionPatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['sessionPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'changed session owner')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-session.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_portable_navigation_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-navigation.patch';patch.write_bytes(b'initial native navigation restore')
   manifest['features']['portableNavigation']=True
   with self.assertRaisesRegex(ValueError,'navigationPatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['navigationPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different restore')
   with self.assertRaisesRegex(ValueError,'cef-taiga-navigation.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_retained_discard_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-retained-discard.patch';patch.write_bytes(b'retained tab discard')
   manifest['features']['retainedTabDiscard']=True
   with self.assertRaisesRegex(ValueError,'retainedTabDiscardPatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['retainedTabDiscardPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['verified']=True
   with self.assertRaisesRegex(ValueError,'requires native memory acceptance'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['verified']=False
   patch.write_bytes(b'changed discard')
   with self.assertRaisesRegex(ValueError,'cef-taiga-retained-discard.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_single_entry_retained_discard_requires_parent(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features']['singleEntryRetainedDiscard']=True
   with self.assertRaisesRegex(ValueError,'requires retained tab discard'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   patch=root/'Vendor/cef-taiga-retained-discard.patch';patch.write_bytes(b'single entry discard')
   manifest['features']['retainedTabDiscard']=True
   manifest['retainedTabDiscardPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_single_entry_retained_discard_requires_its_own_native_proof(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   binary.write_bytes(signed_framework(b'engine',b'owned signature'))
   resources=binary.parent/'Resources';resources.mkdir()
   (resources/'resources.pak').write_bytes(b'owned resource pack')
   manifest['frameworkSHA256']=hashlib.sha256(binary.read_bytes()).hexdigest()
   patch=root/'Vendor/cef-taiga-retained-discard.patch';patch.write_bytes(b'single entry discard')
   manifest['features'].update(retainedTabDiscard=True,singleEntryRetainedDiscard=True)
   manifest['retainedTabDiscardPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest['verified']=True
   manifest['nativePlaybackVerified']=True
   manifest['nativeAcceptance']={
    'applicationBuild':1,'applicationCDHash':'a'*40,
    'codecCases':list(manifest_module.NATIVE_CODEC_CASES),
    'extensionAfterRestart':True,'extensionManager':True,'retainedMemory':True,
    'payloadSHA256':manifest_module.framework_payload_sha256(binary),
    'resourcePacksSHA256':manifest_module.framework_resource_packs_sha256(binary),
   }
   with self.assertRaisesRegex(ValueError,'requires native single-entry memory acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['nativeAcceptance']['singleEntryRetainedMemory']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_all_frame_memory_requires_its_parent_and_exact_native_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features']['allFrameMemoryInspection']=True
   with self.assertRaisesRegex(ValueError,'requires single-entry retained discard'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   parent=root/'Vendor/cef-taiga-retained-discard.patch';parent.write_bytes(b'retained discard')
   manifest['features'].update(retainedTabDiscard=True,singleEntryRetainedDiscard=True)
   manifest['retainedTabDiscardPatchSHA256']=hashlib.sha256(parent.read_bytes()).hexdigest()
   with self.assertRaisesRegex(ValueError,'memoryFramesPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   patch=root/'Vendor/cef-taiga-memory-frames.patch';patch.write_bytes(b'bounded weak document proof')
   manifest['memoryFramesPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   with self.assertRaisesRegex(ValueError,'memoryStateFlushPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   flush=root/'Vendor/chromium-taiga-memory-state-flush.patch';flush.write_bytes(b'ordered native state flush')
   manifest['memoryStateFlushPatchSHA256']=hashlib.sha256(flush.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different document proof')
   with self.assertRaisesRegex(ValueError,'cef-taiga-memory-frames.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_all_frame_memory_requires_distinct_native_acceptance(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   binary.write_bytes(signed_framework(b'engine',b'owned signature'))
   manifest['frameworkSHA256']=hashlib.sha256(binary.read_bytes()).hexdigest()
   resources=binary.parent/'Resources';resources.mkdir();(resources/'resources.pak').write_bytes(b'owned resources')
   for name,key in [('cef-taiga-retained-discard.patch','retainedTabDiscardPatchSHA256'),('cef-taiga-memory-frames.patch','memoryFramesPatchSHA256'),('chromium-taiga-memory-state-flush.patch','memoryStateFlushPatchSHA256')]:
    p=root/'Vendor'/name;p.write_bytes(b'owned native memory patch');manifest[key]=hashlib.sha256(p.read_bytes()).hexdigest()
   manifest['features'].update(retainedTabDiscard=True,singleEntryRetainedDiscard=True,allFrameMemoryInspection=True)
   manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
    'applicationBuild':294,'applicationCDHash':'a'*40,'codecCases':list(manifest_module.NATIVE_CODEC_CASES),
    'extensionAfterRestart':True,'extensionManager':True,'retainedMemory':True,'singleEntryRetainedMemory':True,
    'payloadSHA256':manifest_module.framework_payload_sha256(binary),
    'resourcePacksSHA256':manifest_module.framework_resource_packs_sha256(binary)})
   with self.assertRaisesRegex(ValueError,'requires native all-frame memory acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['nativeAcceptance']['allFrameMemory']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_session_storage_claim_requires_both_exact_patches_and_native_acceptance(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features']['sessionStorageRestore']=True
   cef=root/'Vendor/cef-taiga-session-storage.patch';cef.write_bytes(b'native namespace registry')
   chromium=root/'Vendor/chromium-taiga-session-storage.patch';chromium.write_bytes(b'attach before document')
   with self.assertRaisesRegex(ValueError,'cefSessionStoragePatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['cefSessionStoragePatchSHA256']=hashlib.sha256(cef.read_bytes()).hexdigest()
   with self.assertRaisesRegex(ValueError,'chromiumSessionStoragePatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['chromiumSessionStoragePatchSHA256']=hashlib.sha256(chromium.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['verified']=True
   with self.assertRaisesRegex(ValueError,'requires native session storage acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['verified']=False
   chromium.write_bytes(b'different storage attachment')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-session-storage.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_site_zoom_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-site-zoom.patch';patch.write_bytes(b'initial native zoom import')
   manifest['features']['siteZoomImport']=True
   with self.assertRaisesRegex(ValueError,'siteZoomPatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['siteZoomPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different zoom import')
   with self.assertRaisesRegex(ValueError,'cef-taiga-site-zoom.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_session_cookie_restore_requires_its_exact_patch_and_native_readback(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-session-cookies.patch';patch.write_bytes(b'apply cookie restore before the network store loads')
   manifest['features']['sessionCookieRestore']=True
   with self.assertRaisesRegex(ValueError,'sessionCookiePatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['sessionCookiePatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['verified']=True
   with self.assertRaisesRegex(ValueError,'requires native session cookie acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['verified']=False
   patch.write_bytes(b'different cookie restore behavior')
   with self.assertRaisesRegex(ValueError,'cef-taiga-session-cookies.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_embedded_fullscreen_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-fullscreen.patch';patch.write_bytes(b'embedded fullscreen')
   manifest['features']['embeddedPageFullscreen']=True
   with self.assertRaisesRegex(ValueError,'fullscreenPatchSHA256'):manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['fullscreenPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different fullscreen patch')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-fullscreen.patch'):manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_hidden_embedded_pages_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-initial-visibility.patch';patch.write_bytes(b'initial embedded visibility')
   manifest['features']['initiallyHiddenEmbeddedPages']=True
   with self.assertRaisesRegex(ValueError,'initialVisibilityPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['initialVisibilityPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different visibility')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-initial-visibility.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_verified_hidden_window_surfaces_require_matching_patch_and_native_acceptance(self):
  with tempfile.TemporaryDirectory() as directory:
   root=pathlib.Path(directory);binary,manifest=self.fixture(root)
   binary.write_bytes(signed_framework(b'engine',b'owned signature'))
   manifest['frameworkSHA256']=hashlib.sha256(binary.read_bytes()).hexdigest()
   resources=binary.parent/'Resources';resources.mkdir();(resources/'resources.pak').write_bytes(b'owned resources')
   patch=root/'Vendor/chromium-taiga-hidden-window-surfaces.patch';patch.write_bytes(b'hidden window surfaces')
   manifest['features']['hiddenWindowSurfaceEviction']=True
   manifest['hiddenWindowSurfacesPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest.update(verified=True,nativePlaybackVerified=True,nativeAcceptance={
    'applicationBuild':436,'applicationCDHash':'a'*40,'codecCases':list(manifest_module.NATIVE_CODEC_CASES),
    'extensionAfterRestart':True,'extensionManager':True,
    'payloadSHA256':manifest_module.framework_payload_sha256(binary),
    'resourcePacksSHA256':manifest_module.framework_resource_packs_sha256(binary)})
   with self.assertRaisesRegex(ValueError,'native surface acceptance'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['nativeAcceptance']['hiddenWindowSurfaces']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'different root surface policy')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-hidden-window-surfaces.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_package_activation_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-package-activation.patch';patch.write_bytes(b'activation receipt')
   manifest['features']['packageActivationReceipt']=True
   with self.assertRaisesRegex(ValueError,'packageActivationPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['packageActivationPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'changed receipt')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-package-activation.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_small_backdrop_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-backdrop.patch';patch.write_bytes(b'bounded compositor copy')
   manifest['features']['smallBackdropCapture']=True
   with self.assertRaisesRegex(ValueError,'backdropPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['backdropPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'changed compositor copy')
   with self.assertRaisesRegex(ValueError,'cef-taiga-backdrop.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_composed_backdrop_claim_binds_its_additional_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   original=root/'Vendor/cef-taiga-backdrop.patch';original.write_bytes(b'bounded capture')
   composed=root/'Vendor/cef-taiga-backdrop-compositor.patch';composed.write_bytes(b'composed capture')
   manifest['features'].update(smallBackdropCapture=True,composedBackdropCapture=True)
   manifest['backdropPatchSHA256']=hashlib.sha256(original.read_bytes()).hexdigest()
   with self.assertRaisesRegex(ValueError,'backdropCompositorPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['backdropCompositorPatchSHA256']=hashlib.sha256(composed.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   composed.write_bytes(b'changed composed capture')
   with self.assertRaisesRegex(ValueError,'cef-taiga-backdrop-compositor.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_profile_scoped_protocol_claim_binds_both_patches(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features'].update(browserProtocolControl=True,profileScopedProtocol=True)
   for key,name in (
       ('cefCDPProfilePatchSHA256','cef-taiga-cdp-profile.patch'),
       ('chromiumCDPProfilePatchSHA256','chromium-taiga-cdp-profile.patch')):
    patch=root/'Vendor'/name
    patch.write_bytes(name.encode())
    with self.assertRaisesRegex(ValueError,key):
     manifest_module.validate_engine_manifest(manifest,binary,root)
    manifest[key]=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   for name in ('cef-taiga-cdp-profile.patch','chromium-taiga-cdp-profile.patch'):
    patch=root/'Vendor'/name
    patch.write_bytes(b'altered scope')
    with self.assertRaisesRegex(ValueError,name):
     manifest_module.validate_engine_manifest(manifest,binary,root)
    patch.write_bytes(name.encode())
   manifest['features']['browserProtocolControl']=False
   with self.assertRaisesRegex(ValueError,'requires browser protocol control'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_profile_scoped_target_creation_requires_matching_engine_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features'].update(browserProtocolControl=True,profileScopedTargetCreation=True)
   for key,name in (
       ('cefCDPProfilePatchSHA256','cef-taiga-cdp-profile.patch'),
       ('chromiumCDPProfilePatchSHA256','chromium-taiga-cdp-profile.patch'),
       ('cdpTargetPatchSHA256','chromium-taiga-cdp-target.patch')):
    patch=root/'Vendor'/name
    patch.write_bytes(name.encode())
    manifest[key]=hashlib.sha256(patch.read_bytes()).hexdigest()
   with self.assertRaisesRegex(ValueError,'requires profile-scoped protocol'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['features']['profileScopedProtocol']=True
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'altered target creation')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-cdp-target.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_native_capture_tracking_requires_matching_engine_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-capture-indicator.patch'
   patch.write_bytes(b'capture tracking')
   manifest['features']['nativeCaptureTracking']=True
   with self.assertRaisesRegex(ValueError,'captureIndicatorPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['captureIndicatorPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'altered capture tracking')
   with self.assertRaisesRegex(ValueError,'cef-taiga-capture-indicator.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_virtual_microphone_claim_requires_matching_engine_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-fake-audio-input.patch'
   patch.write_bytes(b'configured virtual input format')
   manifest['features']['virtualMicrophoneInput']=True
   with self.assertRaisesRegex(ValueError,'fakeAudioInputPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['fakeAudioInputPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'altered virtual input')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-fake-audio-input.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_detached_download_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/cef-taiga-downloads.patch';patch.write_bytes(b'profile-owned download transport')
   manifest['features']['nativeDetachedDownloads']=True
   with self.assertRaisesRegex(ValueError,'downloadsPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['downloadsPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'changed download behavior')
   with self.assertRaisesRegex(ValueError,'cef-taiga-downloads.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_shutdown_resume_requires_both_patch_fingerprints(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   manifest['features']['resumableShutdown']=True
   for name in ('cef','chromium'):
    key=name+'DownloadShutdownPatchSHA256'
    patch=root/'Vendor'/f'{name}-taiga-download-shutdown.patch'
    with self.assertRaisesRegex(ValueError,key):
     manifest_module.validate_engine_manifest(manifest,binary,root)
    patch.write_bytes(name.encode())
    manifest[key]=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)

 def test_startup_privacy_claim_requires_the_exact_patch(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);binary,manifest=self.fixture(root)
   patch=root/'Vendor/chromium-taiga-startup-privacy.patch';patch.write_bytes(b'on-demand update guard')
   manifest['features']['noAutomaticAIManifestFetch']=True
   with self.assertRaisesRegex(ValueError,'startupPrivacyPatchSHA256'):
    manifest_module.validate_engine_manifest(manifest,binary,root)
   manifest['startupPrivacyPatchSHA256']=hashlib.sha256(patch.read_bytes()).hexdigest()
   manifest_module.validate_engine_manifest(manifest,binary,root)
   patch.write_bytes(b'stale update guard')
   with self.assertRaisesRegex(ValueError,'chromium-taiga-startup-privacy.patch'):
    manifest_module.validate_engine_manifest(manifest,binary,root)

if __name__=='__main__':unittest.main()
