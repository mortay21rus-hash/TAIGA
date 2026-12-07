"""Exercise the real bundler: missing privacy text causes a macOS TCC abort."""
import gzip
import hashlib
import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import struct
import sys
import tempfile
import unittest


class BundlePrivacyTests(unittest.TestCase):
    def bundle_fixture(self, manifest_version=None, *, bundle_id='app.taiga.browser.dev'):
        script = pathlib.Path(__file__).resolve().parents[1] / 'Scripts/bundle.py'
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary)
            app, build, source, cef = [root / name for name in ('TAIGA.app', 'build', 'source', 'cef')]
            (app / 'Contents/Resources').mkdir(parents=True)
            build.mkdir()
            (source / 'Resources').mkdir(parents=True)
            cef.mkdir()
            locale = cef / 'Release/Chromium Embedded Framework.framework/Resources/ru.lproj/locale.pak'
            locale.parent.mkdir(parents=True)
            locale.write_bytes(struct.pack('<IBxxxHH', 5, 1, 1, 0) +
                               struct.pack('<HIHI', 103, 24, 0, 32) + b'Chromium')
            logo = ('<source media="(prefers-color-scheme: dark)" srcset="//resources/images/chrome_logo_dark.svg">\n'
                    '<img id="product-logo" srcset="chrome://theme/current-channel-logo@1x 1x, '
                    'chrome://theme/current-channel-logo@2x 2x" role="presentation">')
            promo = ('<div class="separator" ?hidden="${!this.inDevMode}"></div>'
                     '${this.inDevMode?html\x60<div class="cr-nav-menu-item" id="moreExtensions">'
                     '<span id="promo-message-text" class="cr-secondary-text" '
                     '.innerHTML="${this.computeModernWebGuidancePromoText_()}"></span></div>\x60:""}')
            html = gzip.compress(b'<title>$i18n{title}</title><style></style>')
            js = gzip.compress((logo * 2 + promo +
                                'id="web-store-icon" icon="extensions-icons:web_store-custom"').encode())
            offset = 12 + 3 * 6
            (locale.parents[1] / 'resources.pak').write_bytes(
                struct.pack('<IBxxxHHHIHIHI', 5, 1, 2, 0, 18700, offset, 18701, offset + len(html),
                            0, offset + len(html) + len(js)) + html + js)
            shutil.copyfile(script.parents[1] / 'Resources/AppIcon.icns', source / 'Resources/AppIcon.icns')
            (cef / 'include').mkdir()
            (cef / 'include/cef_pack_strings.h').write_text('#define IDS_PRODUCT_NAME 103\n')
            (cef / 'include/cef_version.h').write_text(
                '#define CEF_COMMIT_HASH "cf671c072925b27823a61181152f4f288e8e4306"\n'
                '#define CHROME_VERSION_MAJOR 156\n#define CHROME_VERSION_MINOR 0\n'
                '#define CHROME_VERSION_BUILD 8078\n#define CHROME_VERSION_PATCH 88\n')
            if manifest_version is not None:
                framework = locale.parents[2] / 'Chromium Embedded Framework'
                framework.write_bytes(b'fixture framework')
                (cef / 'taiga-engine.json').write_text(json.dumps({
                    'cefCommit': 'cf671c072925b27823a61181152f4f288e8e4306',
                    'chromiumVersion': manifest_version,
                    'frameworkSHA256': hashlib.sha256(framework.read_bytes()).hexdigest(),
                    'features': {},
                }))
            # These are copied, never executed or signed by the bundler test.
            (build / 'TAIGA Helper').write_bytes(b'fixture helper')
            (build / 'TAIGA FDM Bridge').write_bytes(b'fixture bridge')
            (build / 'TAIGA Translation').write_bytes(b'fixture translator')
            (build / 'TAIGA Session Codec').write_bytes(b'fixture session codec')
            (build / 'TAIGA Activation').write_bytes(b'fixture activation')
            environment = os.environ.copy()
            environment.pop('TAIGA_DISPLAY_NAME', None)
            environment['TAIGA_BUNDLE_ID'] = bundle_id
            subprocess.run([sys.executable, str(script), str(app), str(build), str(source), str(cef)],
                           env=environment, check=True, capture_output=True)
            self.assertEqual((app / 'Contents/Helpers/TAIGA Translation').read_bytes(), b'fixture translator')
            self.assertEqual((app / 'Contents/Helpers/TAIGA Session Codec').read_bytes(), b'fixture session codec')
            self.assertEqual((app / 'Contents/Helpers/TAIGA Activation').read_bytes(), b'fixture activation')
            manager = app / 'Contents/Resources/ExtensionManager'
            self.assertIn('Расширения · TAIGA', (manager / 'extensions.html').read_text())
            self.assertEqual((manager / 'extensions.js').read_text().count('data-taiga-mark'), 2)
            return (plistlib.loads((app / 'Contents/Info.plist').read_bytes()),
                    json.loads((app / 'Contents/Resources/engine.json').read_text()))

    def test_browser_bundle_describes_bluetooth_needed_for_site_sign_in(self):
        info, _ = self.bundle_fixture()
        reason = info.get('NSBluetoothAlwaysUsageDescription')
        self.assertIsInstance(reason, str, 'macOS terminates Bluetooth sign-in without this declaration')
        self.assertTrue(reason.strip())
        for key in ('NSCameraUsageDescription', 'NSMicrophoneUsageDescription',
                    'NSLocalNetworkUsageDescription', 'NSLocationUsageDescription'):
            self.assertIsInstance(info.get(key), str)
            self.assertTrue(info[key].strip())

    def test_agent_bundle_does_not_claim_browser_or_document_handlers(self):
        info, _ = self.bundle_fixture(bundle_id='app.taiga.browser.agent')
        self.assertEqual(info['CFBundleDisplayName'], 'TAIGA Agent')
        self.assertNotIn('CFBundleURLTypes', info)
        self.assertNotIn('CFBundleDocumentTypes', info)

    def test_installer_can_identify_the_candidate_lock_protocol_before_launch(self):
        info, _ = self.bundle_fixture()
        self.assertEqual(info.get('TAIGAProfileLockVersion'), 1,
                         'Update preflight must recognize coordinated profile ownership without starting the candidate')
        self.assertEqual(info.get('TAIGASessionCodecVersion'), 1)
        self.assertEqual(info.get('TAIGAIsolatedAppKitVersion'), 1,
                         'Native maintenance must recognize isolated window preferences before launch')

    def test_stock_sdk_reports_its_own_release(self):
        _, engine = self.bundle_fixture()
        self.assertEqual(engine['chromiumVersion'], '156.0.8078.88')
        self.assertFalse(engine['proprietaryCodecs'])

    def test_custom_manifest_cannot_relabel_the_sdk_release(self):
        with self.assertRaises(subprocess.CalledProcessError) as raised:
            self.bundle_fixture(manifest_version='156.0.8078.80')
        self.assertIn(b'SDK header', raised.exception.stderr)


if __name__ == '__main__':
    unittest.main()
