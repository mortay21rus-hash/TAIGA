"""Bind engine capabilities to the framework and the source deltas they require."""
import hashlib
import mmap
from pathlib import Path
import re
import struct


FRAMEWORK = Path('Chromium Embedded Framework.framework/Chromium Embedded Framework')
NATIVE_CODEC_CASES = ('h264-click', 'aac-click', 'webm-click', 'h264-graph-first', 'h264-restored')


def engine_patch(source, version, filename):
    """Keep accepted and candidate native deltas bound to their exact release."""
    variants = {'chromium-taiga-download-shutdown.patch', 'chromium-taiga-fdm-routing.patch'}
    folder = 'Vendor/8078-114' if version == '156.0.8078.114' and filename in variants else 'Vendor'
    return source / folder / filename


def read_sdk_identity(header):
    text = header.read_text()

    def define(symbol, pattern):
        values = re.findall(rf'(?m)^#define[ \t]+{symbol}[ \t]+([^\r\n]+)', text)
        if len(values) != 1 or not re.fullmatch(pattern, values[0]):
            raise ValueError(f'Invalid CEF SDK header field {symbol}')
        return values[0]

    commit = define('CEF_COMMIT_HASH', r'"[0-9a-f]{40}"')[1:-1]
    version = '.'.join(define(f'CHROME_VERSION_{part}', r'[0-9]+')
                       for part in ('MAJOR', 'MINOR', 'BUILD', 'PATCH'))
    return commit, version


def _sha(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def framework_resource_packs_sha256(framework):
    resources = framework.parent / 'Resources'
    packs = sorted(path for path in resources.rglob('*.pak') if path.is_file())
    if resources / 'resources.pak' not in packs:
        raise ValueError('Framework has no main resource pack')
    digest = hashlib.sha256()
    for pack in packs:
        digest.update(f'{pack.relative_to(resources).as_posix()}\0{_sha(pack)}\n'.encode())
    return digest.hexdigest()


def framework_payload_sha256(path):
    """Hash a signed arm64 framework without its replaceable signing envelope."""
    with path.open('rb') as stream:
        if stream.seek(0, 2) < 32:
            raise ValueError('Truncated framework executable')
        with mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_COPY) as image:
            magic, cpu = struct.unpack_from('<II', image)
            if (magic, cpu) != (0xFEEDFACF, 0x0100000C):
                raise ValueError('Expected a thin arm64 Mach-O framework')
            count, command_bytes = struct.unpack_from('<II', image, 16)
            end = 32 + command_bytes
            if end > len(image) or count > command_bytes // 8:
                raise ValueError('Invalid Mach-O command table')
            offset = 32
            linkedit = signature = None
            for _ in range(count):
                if offset + 8 > end:
                    raise ValueError('Truncated Mach-O load command')
                command, size = struct.unpack_from('<II', image, offset)
                if size < 8 or size % 8 or offset + size > end:
                    raise ValueError('Invalid Mach-O load command size')
                if command == 0x19 and size >= 72 and image[offset+8:offset+24].rstrip(b'\0') == b'__LINKEDIT':
                    if linkedit is not None:
                        raise ValueError('Multiple Mach-O link-edit segments')
                    linkedit = offset
                if command == 0x1D:
                    if signature is not None or size != 16:
                        raise ValueError('Invalid Mach-O signature command')
                    signature = offset
                offset += size
            if offset != end or linkedit is None or signature is None:
                raise ValueError('Framework is missing its link-edit segment or signature')
            fileoff, filesize = struct.unpack_from('<QQ', image, linkedit + 40)
            dataoff, datasize = struct.unpack_from('<II', image, signature + 8)
            if (not end <= fileoff <= dataoff or not datasize or dataoff + datasize != len(image)
                    or fileoff + filesize != len(image)):
                raise ValueError('Mach-O signature must be at the end of the link-edit segment')
            # codesign changes these three sizes when it replaces a signature.
            # Preserve dataoff and every byte of the executable/linker payload.
            struct.pack_into('<Q', image, linkedit + 32, 0)  # vmsize
            struct.pack_into('<Q', image, linkedit + 48, 0)  # filesize
            struct.pack_into('<I', image, signature + 12, 0)  # datasize
            with memoryview(image) as payload:
                return hashlib.sha256(payload[:dataoff]).hexdigest()


def framework_runtime_assets_sha256(framework):
    """Bind snapshots, locale/data files and signature-neutral native libraries."""
    root = framework.parent.resolve(strict=True)
    binary = framework.resolve(strict=True)
    if not binary.is_relative_to(root):
        raise ValueError('Framework runtime executable escapes its bundle')
    # Native build outputs are versioned frameworks; distributed SDKs are flat.
    base = binary.parent
    if not (base / 'Resources/resources.pak').is_file():
        raise ValueError('Framework runtime has no main resource pack')
    digest = hashlib.sha256()
    for name in ('Libraries', 'Resources'):
        directory = base / name
        if directory.is_symlink():
            raise ValueError('Framework runtime directory is a symbolic link')
        for path in sorted(directory.rglob('*')):
            if '_CodeSignature' in path.relative_to(base).parts:
                continue
            if path.is_symlink() or not (path.is_file() or path.is_dir()):
                raise ValueError('Framework runtime contains a non-ordinary entry')
            if path.is_dir():
                continue
            value = framework_payload_sha256(path) if path.suffix == '.dylib' else _sha(path)
            digest.update(f'{path.relative_to(base).as_posix()}\0{value}\n'.encode())
    return digest.hexdigest()


def _matches(manifest, key, path):
    expected = manifest.get(key)
    if not isinstance(expected, str) or not re.fullmatch(r'[0-9a-f]{64}', expected):
        raise ValueError(f'CEF feature manifest has no valid {key}')
    if not path.is_file() or _sha(path) != expected:
        raise ValueError(f'CEF feature manifest does not match {path.name}')


def validate_engine_manifest(manifest, framework, source):
    if not isinstance(manifest, dict):
        raise ValueError('Invalid CEF feature manifest')
    features = manifest.get('features', {})
    if not isinstance(features, dict) or any(type(v) is not bool for v in features.values()):
        raise ValueError('Invalid CEF feature manifest')
    _matches(manifest, 'frameworkSHA256', framework)
    runtime_assets = None
    if 'runtimeAssetsSHA256' in manifest:
        expected = manifest['runtimeAssetsSHA256']
        if (not isinstance(expected, str) or not re.fullmatch(r'[a-f0-9]{64}', expected)
                or framework_runtime_assets_sha256(framework) != expected):
            raise ValueError('Engine runtime assets do not match the manifest')
        runtime_assets = expected
    if 'nativeAcceptance' in manifest:
        evidence = manifest['nativeAcceptance']
        if (not isinstance(evidence, dict) or manifest.get('verified') is not True
                or manifest.get('nativePlaybackVerified') is not True
                or type(evidence.get('applicationBuild')) is not int or evidence['applicationBuild'] <= 0
                or not re.fullmatch(r'[a-f0-9]{40}|[a-f0-9]{64}', str(evidence.get('applicationCDHash')))
                or evidence.get('codecCases') != list(NATIVE_CODEC_CASES)
                or evidence.get('extensionAfterRestart') is not True
                or evidence.get('extensionManager') is not True
                or evidence.get('payloadSHA256') != framework_payload_sha256(framework)
                or evidence.get('resourcePacksSHA256') != framework_resource_packs_sha256(framework)
                or (runtime_assets is not None and evidence.get('runtimeAssetsSHA256') != runtime_assets)
                or ('runtimeAssetsSHA256' in evidence
                    and evidence['runtimeAssetsSHA256'] != framework_runtime_assets_sha256(framework))):
            raise ValueError('Invalid native engine acceptance evidence')
    if features.get('profileScopedProtocol'):
        if not features.get('browserProtocolControl'):
            raise ValueError('Profile-scoped protocol requires browser protocol control')
        _matches(manifest, 'cefCDPProfilePatchSHA256', source / 'Vendor/cef-taiga-cdp-profile.patch')
        _matches(manifest, 'chromiumCDPProfilePatchSHA256', source / 'Vendor/chromium-taiga-cdp-profile.patch')
    if features.get('profileScopedTargetCreation'):
        if not features.get('profileScopedProtocol'):
            raise ValueError('Profile-scoped target creation requires profile-scoped protocol')
        _matches(manifest, 'cdpTargetPatchSHA256', source / 'Vendor/chromium-taiga-cdp-target.patch')
    if features.get('nativeCaptureTracking'):
        _matches(manifest, 'captureIndicatorPatchSHA256', source / 'Vendor/cef-taiga-capture-indicator.patch')
    if features.get('virtualMicrophoneInput'):
        _matches(manifest, 'fakeAudioInputPatchSHA256', source / 'Vendor/chromium-taiga-fake-audio-input.patch')
    if features.get('embeddedWindowFocus'):
        _matches(manifest, 'embeddedFocusPatchSHA256', source / 'Vendor/chromium-taiga-embedded-focus.patch')
    if features.get('fdmPublicTransfer'):
        _matches(manifest, 'fdmPublicTransferPatchSHA256', engine_patch(source, manifest.get('chromiumVersion'), 'chromium-taiga-fdm-routing.patch'))
    if features.get('independentSafeBrowsingUpdates'):
        _matches(manifest, 'safeBrowsingPolicyPatchSHA256', source / 'Vendor/chromium-taiga-safe-browsing.patch')
    if features.get('deferredHistoryScrollRestore'):
        _matches(manifest, 'historyScrollPatchSHA256', source / 'Vendor/chromium-taiga-history-scroll.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('allFrameMemory') is not True:
            raise ValueError('Verified deferred history restoration requires native all-frame scroll acceptance')
    if features.get('hiddenWindowSurfaceEviction'):
        _matches(manifest, 'hiddenWindowSurfacesPatchSHA256',
                 source / 'Vendor/chromium-taiga-hidden-window-surfaces.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('hiddenWindowSurfaces') is not True:
            raise ValueError('Verified hidden window surface eviction requires native surface acceptance')
    if features.get('nativeTabActivation'):
        _matches(manifest, 'cefActivationPatchSHA256', source / 'Vendor/cef-taiga-activation.patch')
        _matches(manifest, 'activationPatchSHA256', source / 'Vendor/chromium-taiga-activation.patch')
    if features.get('nativeExtensionNetwork'):
        _matches(manifest, 'cefExtensionNetworkPatchSHA256', source / 'Vendor/cef-taiga-network.patch')
    if features.get('flatEmbeddedSurfaces'):
        _matches(manifest, 'surfacePatchSHA256', source / 'Vendor/cef-taiga-surfaces.patch')
    if features.get('smallBackdropCapture'):
        _matches(manifest, 'backdropPatchSHA256', source / 'Vendor/cef-taiga-backdrop.patch')
    if features.get('composedBackdropCapture'):
        if not features.get('smallBackdropCapture'):
            raise ValueError('Composed backdrop capture requires native backdrop capture')
        _matches(manifest, 'backdropCompositorPatchSHA256', source / 'Vendor/cef-taiga-backdrop-compositor.patch')
    if features.get('nativeDetachedDownloads'):
        _matches(manifest, 'downloadsPatchSHA256', source / 'Vendor/cef-taiga-downloads.patch')
    if features.get('resumableShutdown'):
        _matches(manifest, 'cefDownloadShutdownPatchSHA256', source / 'Vendor/cef-taiga-download-shutdown.patch')
        _matches(manifest, 'chromiumDownloadShutdownPatchSHA256', engine_patch(source, manifest.get('chromiumVersion'), 'chromium-taiga-download-shutdown.patch'))
    if features.get('embeddedPageFullscreen'):
        _matches(manifest, 'fullscreenPatchSHA256', source / 'Vendor/chromium-taiga-fullscreen.patch')
    if features.get('initiallyHiddenEmbeddedPages'):
        _matches(manifest, 'initialVisibilityPatchSHA256', source / 'Vendor/chromium-taiga-initial-visibility.patch')
    if features.get('siteZoomImport'):
        _matches(manifest, 'siteZoomPatchSHA256', source / 'Vendor/cef-taiga-site-zoom.patch')
    if features.get('portableNavigation'):
        _matches(manifest, 'navigationPatchSHA256', source / 'Vendor/cef-taiga-navigation.patch')
    if features.get('retainedTabDiscard'):
        _matches(manifest, 'retainedTabDiscardPatchSHA256', source / 'Vendor/cef-taiga-retained-discard.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('retainedMemory') is not True:
            raise ValueError('Verified retained tab discard requires native memory acceptance')
    if features.get('singleEntryRetainedDiscard'):
        if not features.get('retainedTabDiscard'):
            raise ValueError('Single-entry retained discard requires retained tab discard')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('singleEntryRetainedMemory') is not True:
            raise ValueError('Verified single-entry retained discard requires native single-entry memory acceptance')
    if features.get('allFrameMemoryInspection'):
        if not features.get('singleEntryRetainedDiscard'):
            raise ValueError('All-frame memory inspection requires single-entry retained discard')
        _matches(manifest, 'memoryFramesPatchSHA256', source / 'Vendor/cef-taiga-memory-frames.patch')
        _matches(manifest, 'memoryStateFlushPatchSHA256', source / 'Vendor/chromium-taiga-memory-state-flush.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('allFrameMemory') is not True:
            raise ValueError('Verified frame inspection requires native all-frame memory acceptance')
    if features.get('lifecycleHandlerFreeze'):
        if not features.get('allFrameMemoryInspection'):
            raise ValueError('Lifecycle handler freezing requires all-frame memory inspection')
        _matches(manifest, 'freezeLifecyclePatchSHA256', source / 'Vendor/cef-taiga-freeze-lifecycle.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('freezeLifecycle') is not True:
            raise ValueError('Verified lifecycle freezing requires native freeze lifecycle acceptance')
    if features.get('dynamicFrameFreeze'):
        if not features.get('lifecycleHandlerFreeze'):
            raise ValueError('Dynamic-frame freezing requires lifecycle handler freezing')
        _matches(manifest, 'dynamicFrameFreezePatchSHA256', source / 'Vendor/cef-taiga-dynamic-frame-freeze.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('dynamicFrameFreeze') is not True:
            raise ValueError('Verified dynamic-frame freezing requires native dynamic-frame freeze acceptance')
    if features.get('sessionStorageRestore'):
        _matches(manifest, 'cefSessionStoragePatchSHA256', source / 'Vendor/cef-taiga-session-storage.patch')
        _matches(manifest, 'chromiumSessionStoragePatchSHA256', source / 'Vendor/chromium-taiga-session-storage.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('sessionStorage') is not True:
            raise ValueError('Verified session storage requires native session storage acceptance')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('primarySessionStorage') is not True:
            raise ValueError('Verified session storage requires primary profile session storage acceptance')
        if (features.get('persistentExtensions') and manifest.get('verified') is True
                and manifest.get('nativeAcceptance', {}).get('primaryExtensionPreferences') is not True):
            raise ValueError('Verified session storage requires primary profile extension preference acceptance')
    if features.get('sessionCookieRestore'):
        _matches(manifest, 'sessionCookiePatchSHA256', source / 'Vendor/cef-taiga-session-cookies.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('sessionCookies') is not True:
            raise ValueError('Verified session cookie restore requires native session cookie acceptance')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('primarySessionCookies') is not True:
            raise ValueError('Verified session cookie restore requires primary profile cookie acceptance')
    if features.get('nativeSessionRestore'):
        _matches(manifest, 'sessionPatchSHA256', source / 'Vendor/chromium-taiga-session.patch')
    if features.get('verifiedPackageInstalls'):
        _matches(manifest, 'packagePatchSHA256', source / 'Vendor/chromium-taiga-packages.patch')
    if features.get('packageActivationReceipt'):
        _matches(manifest, 'packageActivationPatchSHA256', source / 'Vendor/chromium-taiga-package-activation.patch')
    if features.get('noAutomaticAIManifestFetch'):
        _matches(manifest, 'startupPrivacyPatchSHA256', source / 'Vendor/chromium-taiga-startup-privacy.patch')
    if features.get('sitePrivacy'):
        _matches(manifest, 'sitePrivacyPatchSHA256', source / 'Vendor/chromium-taiga-site-privacy.patch')
        if not features.get('googleServicePrivacy'):
            raise ValueError('Site privacy requires the browser network policy')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('sitePrivacy') is not True:
            raise ValueError('Verified site privacy requires native acceptance')
    if features.get('googleServicePrivacy'):
        _matches(manifest, 'googlePrivacyPatchSHA256', source / 'Vendor/chromium-taiga-google-privacy.patch')
        if manifest.get('verified') is True and manifest.get('nativeAcceptance', {}).get('googleServicePrivacy') is not True:
            raise ValueError('Verified Google service privacy requires native network acceptance')
    if features.get('hiddenRootOverlayRelease'):
        _matches(manifest, 'hiddenRootOverlayPatchSHA256', source / 'Vendor/chromium-taiga-hidden-root-overlay.patch')
        if not features.get('hiddenWindowSurfaceEviction'):
            raise ValueError('Hidden root overlay release requires native window surface eviction')
