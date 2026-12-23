"""Build the DevTools frontend overlays for the pinned Chromium SDK."""
import ctypes
import gzip
import json
import re
import shutil

from brand_strings import packed_resources


I18N = 52477
SETTINGS = 53018
THEME = 53016


def javascript(data):
    if data.startswith(b'\x1e\x9b'):
        # GRIT prepends a two-byte marker and a six-byte uncompressed size.
        size = int.from_bytes(data[2:8], 'little')
        if not 0 < size < 2_000_000:
            raise ValueError('Invalid DevTools module size')
        buffer = ctypes.create_string_buffer(size)
        decode = ctypes.CDLL('/usr/lib/libcompression.dylib').compression_decode_buffer
        decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t,
                           ctypes.c_void_p, ctypes.c_int]
        decode.restype = ctypes.c_size_t
        if decode(buffer, size, data[8:], len(data) - 8, None, 0xB02) != size:
            raise ValueError('Cannot decode DevTools module')
        data = buffer.raw
    elif data.startswith(b'\x1f\x8b'):
        data = gzip.decompress(data)
    return data.decode('utf-8')


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError('DevTools module changed. Review the frontend overlay.')
    return text.replace(old, new)


def write_devtools(cef, src, destination):
    resources = cef / 'Release/Chromium Embedded Framework.framework/Resources/resources.pak'
    header = (cef / 'include/cef_pack_resources.h').read_text()
    for name, value in [('CORE_I18N_I18N_JS', I18N), ('UI_SETTINGS_SETTINGS_JS', SETTINGS),
                        ('UI_LEGACY_THEME_SUPPORT_THEME_SUPPORT_JS', THEME)]:
        if not re.search(rf'^#define\s+{name}\s+{value}$', header, re.M):
            raise ValueError('DevTools resource IDs changed in this SDK')
    _, modules = packed_resources(resources.read_bytes(), {I18N, SETTINGS, THEME})
    vendor = src / 'Vendor/DevTools'
    messages = json.loads((vendor / 'ru.json').read_text())
    if not messages.get('panels/elements/elements-meta.ts | elements', {}).get('message'):
        raise ValueError('Missing DevTools translations')
    locale = json.dumps(messages, separators=(',', ':'), ensure_ascii=False)
    i18n = javascript(modules[I18N])
    # Use DevTools' own i18n registration. The English fallback stays intact.
    fetch = 'fetch(Q(e,t)).then(s=>s.json())'
    i18n = replace_once(i18n, fetch, 'e==="ru"?Promise.resolve(' + locale + '):' + fetch)
    settings = javascript(modules[SETTINGS])
    prefix = 'name:"language",type:e.Settings.SettingType.ENUM,defaultValue:'
    settings = replace_once(settings, prefix + '"en-US"', prefix + '"browserLanguage"')
    destination.mkdir(parents=True, exist_ok=True)
    (destination / 'settings.js').write_text(settings)
    # Chromium deliberately renders websites in light mode. Limit this
    # preference to the inspector's own system-theme branch.
    theme = javascript(modules[THEME])
    media = 'window.matchMedia("(prefers-color-scheme: dark)").matches'
    theme = replace_once(theme, media, '(document.documentElement.dataset.taigaTheme==="dark")')
    listener = 'this.#o.addEventListener("change",this.#e)'
    theme = replace_once(theme, listener, listener + ',window.addEventListener("taiga-theme",this.#e)')
    (destination / 'theme.js').write_text(theme)
    overlay = (src / 'Scripts/devtools-theme.js').read_text()
    i18n = replace_once(i18n, 'this.locale=t.navigatorLanguage||"en-US"', 'this.locale="__TAIGA_LOCALE__"')
    (destination / 'i18n.js').write_text(i18n + '\n' + overlay)
    shutil.copyfile(vendor / 'LICENSE', destination / 'LICENSE')
