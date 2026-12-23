"""Overlay two internal WebUI resources while keeping their original handlers."""
from base64 import b64encode
import gzip
import re
import struct

from brand_strings import packed_resources


# This range is reserved for chrome/grit/extensions_resources.h in the pinned SDK.
HTML_ID = 18700
SCRIPT_ID = 18701

APPEARANCE = """
    /* TAIGA */
    html, html[webui-refresh-2026] {
      background: light-dark(#f5f5f7, #212124);
    }
    html body {
      font-family: -apple-system, BlinkMacSystemFont, sans-serif;
      font-size: 13px;
    }
    extensions-manager {
      --cr-card-background-color: light-dark(#fff, #2d2d31);
      --cr-card-border-radius: 12px;
      --cr-card-shadow: 0 1px 3px light-dark(#0002, #0005);
      --cr-link-color: LinkText;
      --cr-focus-outline-color: AccentColor;
    }
"""

PRODUCT_MARK = re.compile(
    r'<source media="\(prefers-color-scheme: dark\)"\s+'
    r'srcset="//resources/images/chrome_logo_dark\.svg">\s+'
    r'<img id="product-logo"\s+srcset="chrome://theme/current-channel-logo@1x 1x,\s+'
    r'chrome://theme/current-channel-logo@2x 2x"\s+role="presentation">'
)
DEVELOPER_PROMO = re.compile(
    r'<div class="separator" \?hidden="[$][{]!this\.inDevMode}"></div>\s*'
    r'[$][{]this\.inDevMode\s*\?\s*html\x60\s*<div class="cr-nav-menu-item" id="moreExtensions">\s*'
    r'<span id="promo-message-text" class="cr-secondary-text"\s*'
    r'\.innerHTML="[$][{]this\.computeModernWebGuidancePromoText_\(\)}">\s*</span>\s*</div>\s*\x60\s*:\s*(?:""|\x27\x27)}'
)


def icon_data_url(archive):
    if archive[:4] != b'icns':
        raise ValueError('Invalid TAIGA icon archive')
    offset = 8
    while offset + 8 <= len(archive):
        name, size = struct.unpack_from('>4sI', archive, offset)
        if size < 8 or offset + size > len(archive):
            raise ValueError('Invalid TAIGA icon entry')
        if name == b'ic12':
            png = archive[offset + 8:offset + size]
            if png.startswith(b'\x89PNG\r\n\x1a\n'):
                return 'data:image/png;base64,' + b64encode(png).decode('ascii')
        offset += size
    raise ValueError('Missing 64px TAIGA icon')


def write_extension_manager(cef, icon, destination):
    bundle = cef / 'Release/Chromium Embedded Framework.framework/Resources/resources.pak'
    _, resources = packed_resources(bundle.read_bytes(), {HTML_ID, SCRIPT_ID})
    if resources.keys() != {HTML_ID, SCRIPT_ID}:
        raise ValueError('Missing extension manager resources in the pinned SDK')
    html, script = (gzip.decompress(resources[key]).decode('utf-8') for key in (HTML_ID, SCRIPT_ID))
    if html.count('<title>$i18n{title}</title>') != 1 or html.count('</style>') != 1:
        raise ValueError('The extension manager HTML changed. Review its TAIGA overlay.')
    mark = icon_data_url(icon.read_bytes())
    html = html.replace('<title>$i18n{title}</title>',
                        f'<title>Расширения · TAIGA</title>\n  <link rel="icon" href="{mark}">')
    html = html.replace('</style>', APPEARANCE + '  </style>')
    image = f'<img data-taiga-mark id="product-logo" src="{mark}" role="presentation" alt="">'
    script, mark_count = PRODUCT_MARK.subn(lambda _: image, script)
    script, promo_count = DEVELOPER_PROMO.subn('', script)
    store = 'id="web-store-icon" icon="extensions-icons:web_store-custom"'
    if mark_count != 2 or promo_count != 1 or script.count(store) != 1:
        raise ValueError('The extension manager templates changed. Review their TAIGA overlay.')
    script = script.replace(store, 'id="web-store-icon" icon="extensions-icons:chrome-extension"')
    destination.mkdir(parents=True, exist_ok=True)
    (destination / 'extensions.html').write_text(html, encoding='utf-8')
    (destination / 'extensions-en.html').write_text(html.replace('Расширения · TAIGA', 'Extensions · TAIGA'), encoding='utf-8')
    (destination / 'extensions.js').write_text(script, encoding='utf-8')
