import difflib,json,pathlib,subprocess,sys,tempfile,unittest
from dataclasses import replace

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'Scripts'))
import build_codec_engine as engine
class EnginePackagingTests(unittest.TestCase):
 def test_base_toolbar_delta_applies_after_upstream_cef_browser_include(self):
  # CEF's chrome_runtime_views.patch already supplies browser.h. This is its
  # independent preimage, not text manufactured from TAIGA's patch.
  before='''#include "chrome/browser/themes/theme_properties.h"
#include "chrome/browser/ui/actions/chrome_action_id.h"
#include "chrome/browser/ui/ai_overlay_dialog/ai_overlay_dialog_controller.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_actions.h"
#include "chrome/browser/ui/browser_command_controller.h"
#include "chrome/browser/ui/browser_commands.h"
#include "ui/aura/window_occlusion_tracker.h"
#endif

#if BUILDFLAG(ENABLE_CEF)
#include "cef/libcef/browser/chrome/browser_util.h"
#endif

using base::UserMetricsAction;
using content::WebContents;

namespace {

// Gets the display mode for a given browser.
ToolbarView::DisplayMode GetDisplayMode(BrowserWindowInterface* browser) {
  // Checked in this order because even tabbed PWAs use the CUSTOM_TAB
  // display mode.
  if (web_app::AppBrowserController::IsWebApp(browser)) {
    return ToolbarView::DisplayMode::kCustomTab;
  }
}
'''
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);name='chrome/browser/ui/views/toolbar/toolbar_view.cc'
   file=root/name;file.parent.mkdir(parents=True);file.write_text(before)
   patch=pathlib.Path(__file__).resolve().parents[1]/'Vendor/chromium-taiga.patch'
   result=subprocess.run(['git','apply','--include='+name,str(patch)],cwd=root,capture_output=True)
   self.assertEqual(result.returncode,0,result.stderr.decode())
   self.assertEqual(file.read_text().count('#include "chrome/browser/ui/browser.h"'),1)
   self.assertEqual(file.read_text().count('#include "cef/libcef/browser/chrome/browser_util.h"'),1)
   self.assertIn('return ToolbarView::DisplayMode::kNormal;',file.read_text())
 def sdk_header(self, commit, version):
  defines = [f'#define CEF_COMMIT_HASH "{commit}"']
  defines += [f"#define CHROME_VERSION_{part} {number}" for part, number in
              zip(("MAJOR", "MINOR", "BUILD", "PATCH"), version.split("."), strict=True)]
  return "\n".join(defines) + "\n"
 def test_embedded_activation_delta_applies_after_upstream_modal_resize_fix(self):
  header=''' private:
  friend class views::test::BridgedNativeWidgetTestApi;

  // Restore child-modal activation after AppKit finishes resizing the parent,
  // provided focus still belongs to this window and application.
  void RestoreChildModalFocusAfterResize();

  // Attach child windows, if the window is visible (see comment inline).
  void OrderChildren();

'''
  implementation='''    // reversed while the app is inactive, AppKit will not send
    // NSWindowDidBecomeKeyNotification, causing Widget::IsActive() to
    // incorrectly return false.
    if (![window_ activationIndependence]) {
      [NSApp activateIgnoringOtherApps:YES];
    }
    [window_ makeKeyAndOrderFront:nil];
}

void NativeWidgetNSWindowBridge::OnWindowDidEndLiveResize() {
  auto weak_this = factory_.GetWeakPtr();
  host_->OnWindowDidEndLiveResize();
  // Existing upstream modal-focus restoration follows this notification.
}

void NativeWidgetNSWindowBridge::OnVisibilityChanged() {
}
'''
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);base=root/'components/remote_cocoa/app_shim';base.mkdir(parents=True)
   h=base/'native_widget_ns_window_bridge.h';mm=base/'native_widget_ns_window_bridge.mm'
   h.write_text(header);mm.write_text(implementation)
   patch=pathlib.Path(__file__).resolve().parents[1]/'Vendor/chromium-taiga-embedded-focus.patch'
   result=subprocess.run(['git','apply',str(patch)],cwd=root,capture_output=True)
   self.assertEqual(result.returncode,0,result.stderr.decode())
   self.assertEqual(h.read_text(),header)
   self.assertIn('!taiga_embedded_window',mm.read_text())
   self.assertIn('auto weak_this = factory_.GetWeakPtr();',mm.read_text())
 def patch_fixture(self, root):
  original='header\nalpha\nbeta\ntrailer\n';first=original.replace('alpha','alpha one');last=first.replace('beta','beta two')
  a=root/'first.patch';b=root/'second.patch'
  a.write_text(''.join(difflib.unified_diff(original.splitlines(True),first.splitlines(True),fromfile='a/input.txt',tofile='b/input.txt')))
  b.write_text(''.join(difflib.unified_diff(first.splitlines(True),last.splitlines(True),fromfile='a/input.txt',tofile='b/input.txt')))
  tree=root/'checkout';tree.mkdir();(tree/'input.txt').write_text(original)
  return tree,a,b,first,last
 def mixed_patch_fixture(self,root):
  tree=root/'mixed';tree.mkdir();original='header\nalpha\nbeta\ntrailer\n'
  base=original.replace('alpha','alpha upstream');first=base.replace('beta','beta taiga');last=first.replace('beta taiga','beta final')
  (tree/'input.txt').write_text(original);files=[]
  for index,before,after,prefix in [(0,original,base,False),(1,base,first,True),(2,first,last,True)]:
   file=root/(str(index)+'.patch')
   file.write_text(''.join(difflib.unified_diff(before.splitlines(True),after.splitlines(True),
    fromfile='a/input.txt' if prefix else 'input.txt',tofile='b/input.txt' if prefix else 'input.txt')))
   files.append(file)
  return tree,files,last
 def test_upstream_legacy_and_taiga_layers_apply_and_repeat_as_one_stack(self):
  with tempfile.TemporaryDirectory() as d:
   tree,files,last=self.mixed_patch_fixture(pathlib.Path(d))
   try:engine.patch_series(tree,files);engine.patch_series(tree,files)
   except RuntimeError as error:self.fail(str(error))
   self.assertEqual((tree/'input.txt').read_text(),last)
 def test_existing_upstream_and_taiga_prefix_can_upgrade_together(self):
  with tempfile.TemporaryDirectory() as d:
   tree,files,last=self.mixed_patch_fixture(pathlib.Path(d))
   try:engine.patch_series(tree,files[:2]);engine.patch_series(tree,files)
   except RuntimeError as error:self.fail(str(error))
   self.assertEqual((tree/'input.txt').read_text(),last)
 def test_mixed_patch_stack_refuses_foreign_edits_without_partial_application(self):
  with tempfile.TemporaryDirectory() as d:
   tree,files,_=self.mixed_patch_fixture(pathlib.Path(d));file=tree/'input.txt'
   file.write_text('header\nalpha\nbeta\nUSER DATA\n');before=file.read_bytes()
   with self.assertRaises(RuntimeError):engine.patch_series(tree,files)
   self.assertEqual(file.read_bytes(),before)
 def test_overlapping_patch_series_is_repeatable(self):
  with tempfile.TemporaryDirectory() as d:
   tree,a,b,_,last=self.patch_fixture(pathlib.Path(d))
   engine.patch_series(tree,[a,b]);engine.patch_series(tree,[a,b])
   self.assertEqual((tree/'input.txt').read_text(),last)
 def test_existing_prefix_can_upgrade_to_complete_patch_series(self):
  with tempfile.TemporaryDirectory() as d:
   tree,a,b,first,last=self.patch_fixture(pathlib.Path(d));engine.patch(tree,a)
   self.assertEqual((tree/'input.txt').read_text(),first)
   engine.patch_series(tree,[a,b]);self.assertEqual((tree/'input.txt').read_text(),last)
 def test_three_layer_series_upgrades_an_existing_prefix_and_repeats(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);tree,a,b,_,last=self.patch_fixture(root)
   final=last.replace('trailer','trailer three');c=root/'third.patch'
   c.write_text(''.join(difflib.unified_diff(last.splitlines(True),final.splitlines(True),fromfile='a/input.txt',tofile='b/input.txt')))
   engine.patch_series(tree,[a,b]);engine.patch_series(tree,[a,b,c]);engine.patch_series(tree,[a,b,c])
   self.assertEqual((tree/'input.txt').read_text(),final)
 def test_conflicting_worktree_is_not_partially_patched(self):
  with tempfile.TemporaryDirectory() as d:
   tree,a,b,_,_=self.patch_fixture(pathlib.Path(d));target=tree/'input.txt';target.write_text('User changes\n')
   with self.assertRaises(RuntimeError):engine.patch_series(tree,[a,b])
   self.assertEqual(target.read_text(),'User changes\n')
 def test_four_layers_upgrade_the_existing_three_and_repeat(self):
  with tempfile.TemporaryDirectory() as d:
   root=pathlib.Path(d);tree,a,b,_,last=self.patch_fixture(root)
   third=last.replace('trailer','trailer three');fourth=third.replace('header','header four')
   c=root/'third.patch';e=root/'fourth.patch'
   for path,before,after in [(c,last,third),(e,third,fourth)]:
    path.write_text(''.join(difflib.unified_diff(before.splitlines(True),after.splitlines(True),fromfile='a/input.txt',tofile='b/input.txt')))
   engine.patch_series(tree,[a,b,c]);engine.patch_series(tree,[a,b,c,e]);engine.patch_series(tree,[a,b,c,e])
   self.assertEqual((tree/'input.txt').read_text(),fourth)
 def test_header_only_distribution_is_rejected(self):
  with tempfile.TemporaryDirectory() as d:
   cef=pathlib.Path(d);sdk=cef/'binary_distrib/cef_binary_test_macosarm64_minimal'
   (sdk/'include').mkdir(parents=True)
   (sdk/'include/cef_version.h').write_text(self.sdk_header(engine.DEFAULT_PIN.cef_commit, engine.DEFAULT_PIN.chromium_version))
   with self.assertRaises(RuntimeError):engine.ready_sdks(cef)
 def test_framework_revision_is_required(self):
  with tempfile.TemporaryDirectory() as d:
   cef=pathlib.Path(d);sdk=cef/'binary_distrib/cef_binary_test_macosarm64_minimal'
   (sdk/'include').mkdir(parents=True);version=sdk/'include/cef_version.h';version.write_text('wrong commit')
   binary=sdk/'Release/Chromium Embedded Framework.framework/Chromium Embedded Framework';binary.parent.mkdir(parents=True);binary.write_bytes(b'synthetic binary')
   with self.assertRaises(RuntimeError):engine.ready_sdks(cef)
   version.write_text(self.sdk_header(engine.DEFAULT_PIN.cef_commit, engine.DEFAULT_PIN.chromium_version))
   self.assertEqual(engine.ready_sdks(cef),[sdk])
 def test_same_cef_revision_from_an_older_chromium_release_is_rejected(self):
  with tempfile.TemporaryDirectory() as d:
   cef = pathlib.Path(d)
   sdk = cef/'binary_distrib/cef_binary_test_macosarm64_minimal'
   header = sdk/'include/cef_version.h'
   header.parent.mkdir(parents=True)
   binary = sdk/'Release/Chromium Embedded Framework.framework/Chromium Embedded Framework'
   binary.parent.mkdir(parents=True)
   binary.write_bytes(b'old synthetic framework')
   header.write_text(self.sdk_header(engine.DEFAULT_PIN.cef_commit, '156.0.8078.80'))
   with self.assertRaises(RuntimeError):
    engine.ready_sdks(cef)
 def test_candidate_pin_accepts_only_its_own_distribution(self):
  candidate = replace(engine.DEFAULT_PIN, chromium_version='156.0.8078.90', chromium_commit='1'*40)
  with tempfile.TemporaryDirectory() as d:
   cef = pathlib.Path(d)
   stable = cef/'binary_distrib/cef_binary_stable_macosarm64_minimal'
   newer = cef/'binary_distrib/cef_binary_candidate_macosarm64_minimal'
   for sdk, version in ((stable, engine.DEFAULT_PIN.chromium_version), (newer, candidate.chromium_version)):
    header = sdk/'include/cef_version.h'
    header.parent.mkdir(parents=True)
    header.write_text(self.sdk_header(candidate.cef_commit, version))
    binary = sdk/'Release'/engine.FRAMEWORK
    binary.parent.mkdir(parents=True)
    binary.write_bytes(b'synthetic framework')
   self.assertEqual(engine.ready_sdks(cef), [stable])
   self.assertEqual(engine.ready_sdks(cef, candidate), [newer])
 def test_default_is_the_engine_accepted_for_release(self):
  pin_path = pathlib.Path(__file__).resolve().parents[1]/'Vendor/engine-8078-114.json'
  self.assertEqual(engine.DEFAULT_PIN, engine.EnginePin(**json.loads(pin_path.read_text())))
if __name__=='__main__':unittest.main()
