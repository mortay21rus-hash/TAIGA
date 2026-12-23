#!/usr/bin/env python3
"""Build/package TAIGA's pinned arm64 CEF fork. Uses only Python and Xcode tools."""
import argparse,ast,fcntl,hashlib,json,os,pathlib,platform,re,shlex,subprocess,sys,tarfile,tempfile,shutil
from dataclasses import dataclass
from engine_manifest import FRAMEWORK, engine_patch, framework_runtime_assets_sha256, read_sdk_identity
from v8_profiles import ensure_v8_profiles

SOURCE=pathlib.Path(__file__).resolve().parents[1]


@dataclass(frozen=True)
class EnginePin:
    cef_branch: str
    cef_commit: str
    chromium_version: str
    chromium_commit: str
    depot_commit: str

    def __post_init__(self):
        version = self.chromium_version
        if (not isinstance(version, str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){3}', version)
                or self.cef_branch != version.split('.')[2]):
            raise ValueError('CEF branch and Chromium release must match')
        for commit in (self.cef_commit, self.chromium_commit, self.depot_commit):
            if not isinstance(commit, str) or not re.fullmatch(r'[0-9a-f]{40}', commit):
                raise ValueError('Engine pins must contain full Git revisions')

DEFAULT_PIN = EnginePin(**json.loads((SOURCE/'Vendor/engine-8078-114.json').read_text()))

GN='is_official_build=true symbol_level=0 blink_symbol_level=0 v8_symbol_level=0 use_thin_lto=false chrome_pgo_phase=0 use_siso=false use_remoteexec=false proprietary_codecs=true ffmpeg_branding=Chrome mac_allow_system_xcode_for_official_builds_for_testing=true'
def run(arguments,cwd=None,env=None):subprocess.run(list(map(str,arguments)),cwd=cwd,env=env,check=True)
def output(arguments,cwd=None):return subprocess.check_output(list(map(str,arguments)),cwd=cwd,text=True).strip()
def sha(path):
    digest=hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda:stream.read(1024*1024),b''):digest.update(block)
    return digest.hexdigest()
def patch(folder,file):
    if subprocess.run(['git','apply','--reverse','--check',str(file)],cwd=folder,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode==0:return
    run(['git','apply','--check',file],cwd=folder);run(['git','apply',file],cwd=folder)
def patch_series(folder, files):
    """Validate layered deltas in a scratch copy before changing the checkout.

    Reverse-checking an earlier patch in-place fails when a later patch changes
    its context. Unwind each candidate prefix in scratch, then validate all
    remaining deltas there. Existing prefixes upgrade without discarding edits.
    """
    files=[pathlib.Path(file).resolve() for file in files]
    paths=set();formats={}
    for file in files:
        names=[]
        for line in file.read_text().splitlines():
            if not line.startswith(('--- ','+++ ')):continue
            name=line[4:].split('\t',1)[0]
            if name=='/dev/null':continue
            names.append((name,name.startswith('a/' if line.startswith('--- ') else 'b/')))
        if not names:
            for line in file.read_text().splitlines():
                if line.startswith('diff --git '):
                    fields=shlex.split(line)
                    if len(fields)!=4:raise RuntimeError('Unsupported patch path')
                    names.extend(((fields[2],fields[2].startswith('a/')),(fields[3],fields[3].startswith('b/'))))
        if not names or (any(prefixed for _,prefixed in names) and not all(prefixed for _,prefixed in names)):
            raise RuntimeError('Unsupported mixed patch paths')
        prefixed=all(value for _,value in names)
        formats[file]=['-p1'] if prefixed else ['-p0','--ignore-whitespace']
        for name,_ in names:
            relative=pathlib.PurePosixPath(name[2:] if prefixed else name)
            if relative.is_absolute() or '..' in relative.parts:raise RuntimeError('Unsafe patch path')
            paths.add(relative)
    for applied in range(len(files),-1,-1):
        with tempfile.TemporaryDirectory(prefix='taiga-engine-patch-') as temporary:
            scratch=pathlib.Path(temporary)
            for relative in paths:
                source=folder/relative;destination=scratch/relative
                if source.is_symlink():raise RuntimeError('Engine patch source is a symlink')
                if source.exists():
                    if not source.is_file():raise RuntimeError('Engine patch source is not a file')
                    destination.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(source,destination)
            valid=True
            operations=[(['--reverse'],file) for file in reversed(files[:applied])]
            operations += [([],file) for file in files]
            for flags,file in operations:
                if subprocess.run(['git','apply',*formats[file],*flags,str(file)],cwd=scratch,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode:
                    valid=False;break
            if not valid:continue
        for file in files[applied:]:run(['git','apply',*formats[file],file],cwd=folder)
        return
    raise RuntimeError('TAIGA engine patches conflict with the checkout; no files were changed.')


def upstream_chromium_patches(cef, chromium, env):
    # CEF's legacy -p0 patches form the first layer of the same stack. Checking
    # them alone after TAIGA overlays can mistake changed context for a missing
    # upstream fix. Other Git checkouts have no TAIGA overlays and stay separate.
    config=ast.parse((cef/'patch/patch.cfg').read_text())
    rows=ast.literal_eval(next(n.value for n in config.body if isinstance(n,ast.Assign)
        and isinstance(n.targets[0],ast.Name) and n.targets[0].id=='patches'))
    root=[]
    for row in rows:
        if 'condition' in row and row['condition'] not in env:continue
        name=row['name'];relative=pathlib.PurePosixPath(row.get('path') or '.')
        if not re.fullmatch(r'[A-Za-z0-9_.-]+',name) or relative.is_absolute() or '..' in relative.parts:
            raise RuntimeError('Unsafe upstream patch configuration')
        if str(relative)=='.':root.append(cef/'patch/patches'/(name+'.patch'))
        else:run([sys.executable,cef/'tools/patcher.py','--patch-file',name,'--patch-dir',chromium/relative],cwd=cef,env=env)
    return root

def codecs_configured(text):
    return bool(re.search(r'(?m)^\s*proprietary_codecs\s*=\s*true\b',text) and re.search(r'(?m)^\s*ffmpeg_branding\s*=\s*"Chrome"',text))

def native_output(chromium, name=None, *, require_configured=True):
    """Select the actual release output without creating or following paths."""
    names = ('Release_PGO_GN_arm64', 'Release_GN_arm64')
    root = chromium / 'out'
    if root.is_symlink() or (root.exists() and not root.is_dir()):
        raise ValueError('Native output parent must be an ordinary directory, not a symlink')
    if name is None:
        existing = [item for item in names if (root / item).exists() or (root / item).is_symlink()]
        if len(existing) > 1:
            raise ValueError('Ambiguous native outputs; select --output-name explicitly')
        name = existing[0] if existing else 'Release_GN_arm64'
    if name not in names:
        raise ValueError('Use a supported macOS arm64 release output name')
    result = root / name
    if result.is_symlink() or (result.exists() and not result.is_dir()):
        raise ValueError('Native output must be an ordinary directory, not a symlink')
    files = [result / item for item in ('build.ninja', 'args.gn')]
    if any(path.is_symlink() for path in files):
        raise ValueError('Native configuration must not be a symlink')
    if require_configured and not all(path.is_file() for path in files):
        raise ValueError('Native output is not configured; generate its args.gn and build.ninja first')
    return result

def ready_sdks(cef, pin=DEFAULT_PIN):
    result=[]
    for sdk in sorted((cef/'binary_distrib').glob('cef_binary_*_macosarm64_minimal')):
        binary=sdk/'Release'/FRAMEWORK
        version=sdk/'include/cef_version.h'
        if not binary.is_file() or binary.stat().st_size == 0:
            continue
        try:
            identity = read_sdk_identity(version)
        except (OSError, ValueError):
            continue
        if identity == (pin.cef_commit, pin.chromium_version):
            result.append(sdk)
    if not result:
        raise RuntimeError(f'CEF produced no complete arm64 SDK for {pin.chromium_version}. Build cefclient before packaging.')
    return result


def check_chromium_checkout(chromium, pin):
    if output(['git', 'rev-parse', 'HEAD'], chromium) != pin.chromium_commit:
        raise SystemExit('Chromium checkout differs from the pin. Preflight the existing overlay stack before rolling its revision.')
    values = dict(line.split('=', 1) for line in (chromium/'chrome/VERSION').read_text().splitlines() if '=' in line)
    version = '.'.join(values.get(part, '') for part in ('MAJOR', 'MINOR', 'BUILD', 'PATCH'))
    if version != pin.chromium_version:
        raise SystemExit('Chromium source version differs from the pin.')


def manifest_for_build(pin, gn, built_framework):
    """Create unaccepted metadata from the complete linked framework."""
    framework_hash = sha(built_framework)
    return {
        'cefBranch': pin.cef_branch, 'cefCommit': pin.cef_commit,
        'chromiumVersion': pin.chromium_version, 'chromiumCommit': pin.chromium_commit,
        'depotToolsCommit': pin.depot_commit, 'proprietaryCodecs': True, 'ffmpegBranding': 'Chrome',
        'features': {
            'nativeExtensionWindows': True, 'browserProtocolControl': True, 'persistentExtensions': True,
            'historyImport': True, 'verifiedPackageInstalls': True, 'nativeTabActivation': True,
            'nativeExtensionNetwork': True, 'flatEmbeddedSurfaces': True, 'nativeSessionRestore': True,
            'packageActivationReceipt': True, 'smallBackdropCapture': True,
            'composedBackdropCapture': True, 'profileScopedProtocol': True,
            'profileScopedTargetCreation': True, 'nativeCaptureTracking': True,
            'virtualMicrophoneInput': True, 'embeddedWindowFocus': True,
            'fdmPublicTransfer': True,
            'independentSafeBrowsingUpdates': True, 'deferredHistoryScrollRestore': True,
            'nativeDetachedDownloads': True,
            'resumableShutdown': True,
            'noAutomaticAIManifestFetch': True, 'portableNavigation': True, 'siteZoomImport': True,
            'embeddedPageFullscreen': True, 'initiallyHiddenEmbeddedPages': True,
            'retainedTabDiscard': True, 'singleEntryRetainedDiscard': True, 'allFrameMemoryInspection': True,
            'sessionStorageRestore': True, 'sessionCookieRestore': True,
            'lifecycleHandlerFreeze': True,
            'dynamicFrameFreeze': True, 'hiddenWindowSurfaceEviction': True,
            'googleServicePrivacy': True, 'hiddenRootOverlayRelease': True, 'sitePrivacy': True,
        },
        'cefPatchSHA256': sha(SOURCE/'Vendor/cef-taiga.patch'),
        'chromiumPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga.patch'),
        'historyPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-history.patch'),
        'packagePatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-packages.patch'),
        'packageActivationPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-package-activation.patch'),
        'cefActivationPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-activation.patch'),
        'activationPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-activation.patch'),
        'cefExtensionNetworkPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-network.patch'),
        'surfacePatchSHA256': sha(SOURCE/'Vendor/cef-taiga-surfaces.patch'),
        'backdropPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-backdrop.patch'),
        'backdropCompositorPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-backdrop-compositor.patch'),
        'cefCDPProfilePatchSHA256': sha(SOURCE/'Vendor/cef-taiga-cdp-profile.patch'),
        'captureIndicatorPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-capture-indicator.patch'),
        'retainedTabDiscardPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-retained-discard.patch'),
        'memoryFramesPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-memory-frames.patch'),
        'freezeLifecyclePatchSHA256': sha(SOURCE/'Vendor/cef-taiga-freeze-lifecycle.patch'),
        'dynamicFrameFreezePatchSHA256': sha(SOURCE/'Vendor/cef-taiga-dynamic-frame-freeze.patch'),
        'memoryStateFlushPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-memory-state-flush.patch'),
        'cefSessionStoragePatchSHA256': sha(SOURCE/'Vendor/cef-taiga-session-storage.patch'),
        'sessionCookiePatchSHA256': sha(SOURCE/'Vendor/cef-taiga-session-cookies.patch'),
        'chromiumSessionStoragePatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-session-storage.patch'),
        'chromiumCDPProfilePatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-cdp-profile.patch'),
        'cdpTargetPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-cdp-target.patch'),
        'fakeAudioInputPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-fake-audio-input.patch'),
        'embeddedFocusPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-embedded-focus.patch'),
        'fdmPublicTransferPatchSHA256': sha(engine_patch(SOURCE, pin.chromium_version, 'chromium-taiga-fdm-routing.patch')),
        'safeBrowsingPolicyPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-safe-browsing.patch'),
        'historyScrollPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-history-scroll.patch'),
        'hiddenWindowSurfacesPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-hidden-window-surfaces.patch'),
        'hiddenRootOverlayPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-hidden-root-overlay.patch'),
        'downloadsPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-downloads.patch'),
        'cefDownloadShutdownPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-download-shutdown.patch'),
        'chromiumDownloadShutdownPatchSHA256': sha(engine_patch(SOURCE, pin.chromium_version, 'chromium-taiga-download-shutdown.patch')),
        'startupPrivacyPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-startup-privacy.patch'),
        'sitePrivacyPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-site-privacy.patch'),
        'googlePrivacyPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-google-privacy.patch'),
        'sessionPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-session.patch'),
        'navigationPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-navigation.patch'),
        'fullscreenPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-fullscreen.patch'),
        'initialVisibilityPatchSHA256': sha(SOURCE/'Vendor/chromium-taiga-initial-visibility.patch'),
        'siteZoomPatchSHA256': sha(SOURCE/'Vendor/cef-taiga-site-zoom.patch'),
        'gnArgsSHA256': sha(gn), 'frameworkSHA256': framework_hash,
        'runtimeAssetsSHA256': framework_runtime_assets_sha256(built_framework), 'verified': False,
    }


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work-dir',type=pathlib.Path,required=True)
    parser.add_argument('--pin', type=pathlib.Path, help='JSON file with exact CEF, Chromium and depot_tools revisions')
    parser.add_argument('--mode',choices=['sync','preflight','history-tests','package-tests','build','package','all'],default='all')
    parser.add_argument('--jobs',type=int,default=3)
    parser.add_argument('--output-name', choices=['Release_PGO_GN_arm64', 'Release_GN_arm64'],
                        help='Use this single native output; otherwise select the sole existing release output')
    parser.add_argument('--archive-sdk', action='store_true', help='Also create a compressed SDK archive')
    parser.add_argument('--crx-package',type=pathlib.Path)
    parser.add_argument('--extension-id')
    args=parser.parse_args()
    try:
        pin = EnginePin(**json.loads(args.pin.read_text())) if args.pin else DEFAULT_PIN
    except (OSError, ValueError, TypeError) as error:
        parser.error(f'invalid engine pin: {error}')
    if bool(args.crx_package)!=bool(args.extension_id):parser.error('--crx-package and --extension-id must be provided together')
    if platform.system()!='Darwin' or platform.machine()!='arm64':raise SystemExit('Use an Apple Silicon Mac with Xcode.')
    if not 1<=args.jobs<=16:raise SystemExit('--jobs must be between 1 and 16')
    work=args.work_dir.resolve();work.mkdir(parents=True,exist_ok=True)
    with (work/'taiga-engine.lock').open('a+') as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:raise SystemExit('Another TAIGA engine script is already using this directory.')
        build_selected(args, pin, work)

def build_selected(args, pin, work):
    depot=work/'depot_tools';chromium=work/'chromium/src';cef=chromium/'cef'
    try:
        configured = native_output(chromium, args.output_name,
                                   require_configured=args.mode in ('preflight','history-tests','package-tests','package'))
    except ValueError as error:
        raise SystemExit(str(error)) from error
    if configured.name == 'Release_PGO_GN_arm64' and args.mode in ('build','all') and not all(
            (configured / name).is_file() for name in ('build.ninja', 'args.gn')):
        raise SystemExit('Generate the selected PGO configuration before building it')
    reuse_pgo = configured.name == 'Release_PGO_GN_arm64' and configured.exists()
    if reuse_pgo and args.mode == 'sync':
        raise SystemExit('An existing PGO tree requires a preflighted source roll; use build/package after that roll')
    if (chromium/'.git').exists():
        check_chromium_checkout(chromium, pin)
    if args.mode in ['sync','all'] and not reuse_pgo:
        if not (depot/'.git').exists():run(['git','clone','--no-checkout','--filter=blob:none','https://chromium.googlesource.com/chromium/tools/depot_tools.git',depot])
        if output(['git','rev-parse','HEAD'],depot)!=pin.depot_commit:
            run(['git','fetch','origin',pin.depot_commit],depot);run(['git','checkout','--detach',pin.depot_commit],depot)
    elif not (depot/'.git').exists():raise SystemExit('Run --mode sync first.')
    if output(['git','rev-parse','HEAD'],depot)!=pin.depot_commit:raise SystemExit('Unexpected depot_tools revision; run --mode sync.')
    env=os.environ.copy();env.update(GN_DEFINES=GN,GN_OUT_CONFIGS='Release_GN_arm64',DEPOT_TOOLS_UPDATE='0',CEF_ARCHIVE_FORMAT='tar.bz2',NINJA_CORE_ADDITION=str(args.jobs-(os.cpu_count() or 1)))
    env['PATH']=str(depot)+os.pathsep+env.get('PATH','')
    base=[sys.executable,'-u',SOURCE/'Vendor/cef-automate-git.py','--download-dir='+str(work),
          '--branch='+pin.cef_branch,'--checkout='+pin.cef_commit,
          '--chromium-checkout=refs/tags/'+pin.chromium_version,
          '--arm64-build','--no-debug-build','--no-chromium-history','--no-depot-tools-update']
    if args.mode in ['sync','all'] and not reuse_pgo:run(base+['--no-build','--no-distrib'],env=env)
    check_chromium_checkout(chromium, pin)
    if output(['git','rev-parse','HEAD'],cef)!=pin.cef_commit:
        raise SystemExit('CEF checkout differs from the pin.')
    patch_series(cef,[SOURCE/'Vendor/cef-taiga.patch',SOURCE/'Vendor/cef-taiga-activation.patch',SOURCE/'Vendor/cef-taiga-network.patch',SOURCE/'Vendor/cef-taiga-surfaces.patch',SOURCE/'Vendor/cef-taiga-backdrop.patch',SOURCE/'Vendor/cef-taiga-downloads.patch',SOURCE/'Vendor/cef-taiga-download-shutdown.patch',SOURCE/'Vendor/cef-taiga-navigation.patch',SOURCE/'Vendor/cef-taiga-site-zoom.patch',SOURCE/'Vendor/cef-taiga-backdrop-compositor.patch',SOURCE/'Vendor/cef-taiga-cdp-profile.patch',SOURCE/'Vendor/cef-taiga-capture-indicator.patch',SOURCE/'Vendor/cef-taiga-retained-discard.patch',SOURCE/'Vendor/cef-taiga-session-storage.patch',SOURCE/'Vendor/cef-taiga-session-cookies.patch',SOURCE/'Vendor/cef-taiga-memory-frames.patch',SOURCE/'Vendor/cef-taiga-freeze-lifecycle.patch',SOURCE/'Vendor/cef-taiga-dynamic-frame-freeze.patch',SOURCE/'Vendor/cef-taiga-build-output.patch'])
    run([sys.executable,cef/'tools/translator.py','--root-dir',cef,'--classes','CefDownloadHandler'],cwd=cef,env=env)
    # The TAIGA Chromium delta is relative to CEF's upstream integration, which
    # --no-build does not apply on a fresh checkout. Apply that integration first.
    upstream=upstream_chromium_patches(cef,chromium,env)
    patch_series(chromium,upstream+[SOURCE/'Vendor/chromium-taiga.patch',SOURCE/'Vendor/chromium-taiga-history.patch',SOURCE/'Vendor/chromium-taiga-packages.patch',SOURCE/'Vendor/chromium-taiga-activation.patch',SOURCE/'Vendor/chromium-taiga-session.patch',SOURCE/'Vendor/chromium-taiga-package-activation.patch',engine_patch(SOURCE, pin.chromium_version, 'chromium-taiga-download-shutdown.patch'),SOURCE/'Vendor/chromium-taiga-startup-privacy.patch',SOURCE/'Vendor/chromium-taiga-fullscreen.patch',SOURCE/'Vendor/chromium-taiga-initial-visibility.patch',SOURCE/'Vendor/chromium-taiga-cdp-profile.patch',SOURCE/'Vendor/chromium-taiga-cdp-target.patch',SOURCE/'Vendor/chromium-taiga-fake-audio-input.patch',SOURCE/'Vendor/chromium-taiga-embedded-focus.patch',engine_patch(SOURCE, pin.chromium_version, 'chromium-taiga-fdm-routing.patch'),SOURCE/'Vendor/chromium-taiga-session-storage.patch',SOURCE/'Vendor/chromium-taiga-memory-state-flush.patch',SOURCE/'Vendor/chromium-taiga-safe-browsing.patch',SOURCE/'Vendor/chromium-taiga-history-scroll.patch',SOURCE/'Vendor/chromium-taiga-hidden-window-surfaces.patch',
                               SOURCE/'Vendor/chromium-taiga-hidden-root-overlay.patch',
                               SOURCE/'Vendor/chromium-taiga-google-privacy.patch',
                               SOURCE/'Vendor/chromium-taiga-site-privacy.patch'])
    if args.mode=='preflight':
        if not (configured/'build.ninja').exists():raise SystemExit('Generate the build configuration with --mode build before running --mode preflight.')
        targets=['obj/cef/libcef_static/devtools_controller.o','obj/cef/libcef_static/chrome_browser_delegate.o','obj/chrome/browser/devtools/devtools/chrome_devtools_session.o','obj/chrome/browser/devtools/devtools/extensions_handler.o','obj/components/history/core/browser/browser/history_backend.o','obj/components/history/core/browser/browser/history_service.o','obj/chrome/browser/ui/views/toolbar/impl/toolbar_view.o','obj/chrome/browser/ui/views/frame/browser_native_widget_mac_impl/browser_native_widget_mac.o','obj/chrome/browser/ui/views/frame/browser_frame_view_mac/browser_frame_view_mac.o','obj/chrome/browser/ui/views/extensions/extension_popup_impl/extension_popup.o']
        targets += ['obj/cef/libcef_static/ns_window.o','obj/cef/libcef_static/native_widget_mac.o','obj/cef/libcef_static/chrome_content_browser_client_cef.o','obj/chrome/browser/extensions/extensions/tabs_api.o','obj/chrome/browser/ui/browser_web_contents_delegate/browser_web_contents_delegate/browser_web_contents_delegate.o']
        run(['/usr/bin/caffeinate','-i','/usr/bin/nice','-n','10',chromium/'third_party/ninja/ninja','-j',str(args.jobs),'-C',configured]+targets,env=env)
    if args.mode=='history-tests':
        run([chromium/'third_party/ninja/ninja','-j',str(args.jobs),'-C',configured,'taiga_history_import_tests'],env=env)
        run([configured/'taiga_history_import_tests','--test-launcher-jobs=1'],cwd=chromium,env=env)
    if args.mode=='package-tests':
        run([chromium/'third_party/ninja/ninja','-j',str(args.jobs),'-C',configured,'taiga_crx_verify','taiga_crx_file_tests'],env=env)
        run([configured/'taiga_crx_file_tests','--test-launcher-jobs=1'],cwd=chromium,env=env)
        if args.crx_package:run([sys.executable,SOURCE/'Tests/check_crx_verifier.py',configured/'taiga_crx_verify',args.crx_package.resolve(),args.extension_id],env=env)
    if args.mode in ['build','all']:
        run(['xcrun','metal','--version'])
        if configured.name == 'Release_PGO_GN_arm64':
            profiles = ensure_v8_profiles(chromium)
            print('V8 builtins profiles:', profiles['version'], profiles['revision'], flush=True)
            run(['/usr/bin/caffeinate','-i','/usr/bin/nice','-n','10',chromium/'third_party/ninja/ninja','-j',str(args.jobs),'-C',configured,'cefclient'],env=env)
        else:
            run(['/usr/bin/caffeinate','-i','/usr/bin/nice','-n','10']+base+['--no-update','--force-build','--no-distrib','--build-target=cefclient','--build-log-file'],env=env)
    if args.mode in ['package','all']:
        gn=configured/'args.gn';text=gn.read_text()
        if not codecs_configured(text):raise SystemExit('The engine was not configured for H.264/AAC.')
        # A separate invocation deliberately rescans modifications made while a
        # preceding long Ninja run was active. Never run two Ninjas together.
        run(['/usr/bin/caffeinate','-i','/usr/bin/nice','-n','10',chromium/'third_party/ninja/ninja','-j',str(args.jobs),'-C',configured,'cefclient'],env=env)
        run([sys.executable,SOURCE/'Tests/check_download_checkpoint_schema.py',
             '--protoc',configured/'protoc','--proto-root',chromium],env=env)
        run([sys.executable,cef/'tools/make_distrib.py','--output-dir='+str(cef/'binary_distrib'),
             '--minimal','--ninja-build','--arm64-build','--no-symbols','--no-docs','--no-archive',
             '--release-build-dir='+configured.name],cwd=cef,env=env)
        built_framework = gn.parent/'cefclient.app/Contents/Frameworks'/FRAMEWORK
        framework_hash = sha(built_framework)
        for sdk in ready_sdks(cef, pin):
            if sha(sdk/'Release'/FRAMEWORK) != framework_hash:
                raise RuntimeError('SDK framework differs from the linked cefclient framework')
            manifest = manifest_for_build(pin, gn, built_framework)
            (sdk/'taiga-engine.json').write_text(json.dumps(manifest,indent=2)+'\n')
            if args.archive_sdk:
                archive=sdk.with_name(sdk.name+'.tar.bz2');temporary=archive.with_name(archive.name+'.tmp')
                with tarfile.open(temporary,'w:bz2') as bundle:bundle.add(sdk,arcname=sdk.name)
                temporary.replace(archive)
                archive.with_name(archive.name+'.sha256').write_text(sha(archive)+'  '+archive.name+'\n')
            print('Built SDK:',sdk,flush=True)
            print('Native codec/extension acceptance must pass before marking this SDK verified.',flush=True)
if __name__=='__main__':main()
