"""Build UI-only TAIGA translations without changing upstream packs or licenses.

DataPack v4/v5 layout follows tools/grit/grit/format/data_pack.py in the pinned
browser source. Only local trusted SDK resources are read, at build time.
"""
import json,re,struct

def packed_resources(data, ids=None):
    if len(data)<12:raise ValueError('Invalid resource pack size')
    version=struct.unpack_from('<I',data)[0]
    if version==5:
        encoding,count,aliases=struct.unpack_from('<BxxxHH',data,4);header=12
    elif version==4:
        count,encoding=struct.unpack_from('<IB',data,4);aliases=0;header=9
    else:raise ValueError('Unsupported resource pack version')
    if encoding not in [0,1,2] or count>65_535:raise ValueError('Unsupported resource pack encoding')
    start=header+(count+1)*6+aliases*4
    if start>len(data):raise ValueError('Truncated resource pack index')
    entries=[struct.unpack_from('<HI',data,header+i*6) for i in range(count+1)]
    offsets=[offset for _,offset in entries]
    if offsets[0]<start or offsets[-1]>len(data) or offsets!=sorted(offsets):raise ValueError('Invalid resource pack offsets')
    raw={id:data[offset:entries[i+1][1]] for i,(id,offset) in enumerate(entries[:-1]) if ids is None or id in ids}
    for i in range(aliases):
        id,index=struct.unpack_from('<HH',data,header+(count+1)*6+i*4)
        if index>=count:raise ValueError('Invalid resource alias')
        if ids is None or id in ids:raw[id]=data[entries[index][1]:entries[index+1][1]]
    return encoding,raw

def localized_strings(data, ids=None):
    if len(data)>16_000_000:raise ValueError('Invalid locale pack size')
    encoding,raw=packed_resources(data,ids)
    if encoding not in [1,2]:raise ValueError('Unsupported locale pack encoding')
    try:return {id:value.decode('utf-8' if encoding==1 else 'utf-16-le') for id,value in raw.items()}
    except UnicodeError as error:raise ValueError('Invalid locale text') from error

def branding(data,header,language='ru'):
    names=re.findall(r'#define\s+(\w+)\s+(\d+)',header)
    legal={int(id) for name,id in names if re.search(r'LICENSE|COPYRIGHT|TERMS|CREDITS|AUTHOR|COMPANY_NAME',name)}
    word=re.compile(r'(?<![\w./:-])Chromium(?![\w.-])')
    catalog='https://chromewebstore.google.com/category/extensions'
    manager={
        'IDS_MANAGE_EXTENSIONS_SETTING_WINDOWS_TITLE':'Расширения · TAIGA',
        'IDS_EXTENSIONS_APPS_TITLE':'Приложения',
        'IDS_SETTINGS_ON_STARTUP':'При запуске',
        'IDS_SETTINGS_PEOPLE':'Профиль',
        'IDS_DOWNLOAD_HISTORY_TITLE':'Загрузки',
        'IDS_CLEAR_BROWSING_DATA_TITLE':'Очистить данные',
        'IDS_EXTENSIONS_SIDEBAR_DISCOVER_MORE':f'<a target="_blank" href="{catalog}">Каталог расширений</a>',
        'IDS_EXTENSIONS_NO_INSTALLED_ITEMS':f'Здесь появятся установленные расширения. <a target="_blank" href="{catalog}">Открыть каталог</a>',
        'IDS_EXTENSIONS_ZERO_STATE_CHIPS_IPH_DESCRIPTION':'Расширения добавляют новые возможности в TAIGA',
        'IDS_EXTENSIONS_ZERO_STATE_CHIPS_WITH_LINK_IPH_DESCRIPTION':'добавляют новые возможности в TAIGA.',
        'IDS_EXTENSIONS_ZERO_STATE_PLAIN_LINK_IPH_DESCRIPTION':'Расширения упрощают работу в TAIGA',
        'IDS_EXTENSIONS_ZERO_STATE_PROMO_CUSTOM_ACTION_IPH_DESCRIPTION':'Расширения добавляют возможности и помогают настроить TAIGA под себя.',
        'IDS_EXTENSIONS_SHORTCUT_SCOPE_IN_CHROME':'В TAIGA',
        'IDS_EXTENSIONS_BLOCKLISTED_POTENTIALLY_UNWANTED':'Расширение отключено браузером TAIGA. Оно может быть небезопасным.',
    }
    if language=='en':
        manager={
            'IDS_MANAGE_EXTENSIONS_SETTING_WINDOWS_TITLE':'Extensions · TAIGA',
            'IDS_EXTENSIONS_APPS_TITLE':'Apps',
            'IDS_SETTINGS_PEOPLE':'Profile',
            'IDS_DOWNLOAD_HISTORY_TITLE':'Downloads',
            'IDS_EXTENSIONS_SIDEBAR_DISCOVER_MORE':f'<a target="_blank" href="{catalog}">Extension catalog</a>',
            'IDS_EXTENSIONS_NO_INSTALLED_ITEMS':f'Your installed extensions will appear here. <a target="_blank" href="{catalog}">Browse extensions</a>',
            'IDS_EXTENSIONS_SHORTCUT_SCOPE_IN_CHROME':'In TAIGA',
        }
    strings={str(id):word.sub('TAIGA',value) for id,value in localized_strings(data,{int(id) for _,id in names}).items() if id not in legal and word.search(value)}
    strings.update({id:manager[name] for name,id in names if name in manager})
    return strings

def write_branding(cef,destination,language='ru'):
    locale=cef/f'Release/Chromium Embedded Framework.framework/Resources/{language}.lproj/locale.pak'
    strings=branding(locale.read_bytes(),(cef/'include/cef_pack_strings.h').read_text(),language)
    if not strings:raise ValueError('No product translations found in the selected SDK')
    destination.write_text(json.dumps(strings,ensure_ascii=False,separators=(',',':'))+'\n')
