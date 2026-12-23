import pathlib,plistlib,sys,shutil,os,json
from engine_manifest import FRAMEWORK, read_sdk_identity, validate_engine_manifest
from brand_strings import write_branding
from brand_extension_manager import write_extension_manager
from devtools_resources import write_devtools
from check_build_output import APP_FOLDERS
app,build,src,cef=map(pathlib.Path,sys.argv[1:])
try:
 cef_commit, chromium_version = read_sdk_identity(cef/'include/cef_version.h')
 engine_file = cef/'taiga-engine.json'
 if engine_file.exists():
  engine = json.loads(engine_file.read_text())
  validate_engine_manifest(engine, cef/'Release'/FRAMEWORK, src)
  if (engine.get('cefCommit'), engine.get('chromiumVersion')) != (cef_commit, chromium_version):
   raise ValueError('Engine manifest does not match the CEF SDK header')
 else:
  engine = dict(cefCommit=cef_commit, chromiumVersion=chromium_version, proprietaryCodecs=False,
                verified=False, features=dict(nativeExtensionWindows=False, browserProtocolControl=False, persistentExtensions=False))
except (OSError, ValueError) as error:
 raise SystemExit(str(error)) from error
bundle_id=os.environ.get('TAIGA_BUNDLE_ID','app.taiga.browser')
agent=bundle_id=='app.taiga.browser.agent'
display_name=os.environ.get('TAIGA_DISPLAY_NAME','TAIGA Agent' if agent else 'TAIGA')
def plist(path,data):
 path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(plistlib.dumps(data))
base=dict(CFBundleName='TAIGA',CFBundleDisplayName=display_name,CFBundleIdentifier=bundle_id,CFBundleVersion=os.environ.get('TAIGA_BUILD_NUMBER','1'),CFBundleShortVersionString='0.1.0',CFBundlePackageType='APPL',LSMinimumSystemVersion='26.0',NSHighResolutionCapable=True,NSPrincipalClass='TAApplication',CFBundleExecutable='TAIGA',CFBundleIconFile='AppIcon',NSCameraUsageDescription='Доступ к камере для видеозвонков на сайтах.',NSMicrophoneUsageDescription='Доступ к микрофону для звонков и записи на сайтах.',NSSupportsAutomaticGraphicsSwitching=True,CFBundleURLTypes=[dict(CFBundleURLName='Web',CFBundleURLSchemes=['http','https'])])
(app/'Contents/Helpers').mkdir(parents=True,exist_ok=True)
shutil.copy2(build/'TAIGA FDM Bridge',app/'Contents/Helpers/TAIGA FDM Bridge')
shutil.copy2(build/'TAIGA Translation',app/'Contents/Helpers/TAIGA Translation')
shutil.copy2(build/'TAIGA Session Codec',app/'Contents/Helpers/TAIGA Session Codec')
shutil.copy2(build/'TAIGA Activation',app/'Contents/Helpers/TAIGA Activation')
base['CFBundleDevelopmentRegion']='ru'
base['CFBundleLocalizations']=['ru','en']
base['TAIGAActivationBridgeVersion']=1
base['TAIGASessionCodecVersion']=1
base['TAIGAStorageTransferVersion']=1
base['TAIGAProfileLockVersion']=1
base['TAIGAIsolatedAppKitVersion']=1
base['TAIGASupportFolder']=APP_FOLDERS.get(bundle_id,'TAIGA Development' if bundle_id.endswith('.dev') else 'TAIGA')
base['NSLocalNetworkUsageDescription']='Для локальных страниц, устройств в вашей сети и прямых соединений во время звонков на сайтах.'
base['NSBluetoothAlwaysUsageDescription']='Для входа на сайты с ключами доступа с устройств рядом и подключения Bluetooth-устройств по запросу сайта.'
base['NSLocationUsageDescription']='Чтобы передавать геопозицию сайтам, которым вы разрешите к ней доступ.'
base['CFBundleDocumentTypes']=[dict(CFBundleTypeName='Web and PDF documents',CFBundleTypeRole='Viewer',LSHandlerRank='Alternate',LSItemContentTypes=['public.html','public.xhtml','com.adobe.pdf','public.svg-image'])]
if agent:
 del base['CFBundleURLTypes'],base['CFBundleDocumentTypes']
plist(app/'Contents/Info.plist',base)
for i,suffix in enumerate(['',' (Alerts)',' (GPU)',' (Renderer)',' (Plugin)']):
 name='TAIGA Helper'+suffix; d=app/'Contents/Frameworks'/f'{name}.app'/'Contents';(d/'MacOS').mkdir(parents=True,exist_ok=True);shutil.copy2(build/'TAIGA Helper',d/'MacOS'/name)
 plist(d/'Info.plist',dict(CFBundleIdentifier=f'{bundle_id}.helper{i}',CFBundleName=name,CFBundleExecutable=name,CFBundleVersion='1',CFBundlePackageType='APPL',LSUIElement=True,LSBackgroundOnly=True))
# An incremental build can still contain the retired single background.
(app/'Contents/Resources/wallpaper.jpg').unlink(missing_ok=True)
for f in (src/'Resources').glob('*'):
 if f.is_file():shutil.copy2(f,app/'Contents/Resources'/f.name)
 elif f.name in ['VOT','MiniApps','OfflineTranslation','Wallpapers','en.lproj','ru.lproj']:shutil.copytree(f,app/'Contents/Resources'/f.name,dirs_exist_ok=True)

(app/'Contents/Resources/engine.json').write_text(json.dumps(engine,indent=2)+'\n')
write_branding(cef,app/'Contents/Resources/branding-ru.json')
write_devtools(cef,src,app/'Contents/Resources/DevTools')
write_branding(cef,app/'Contents/Resources/branding-en.json',language='en')
write_extension_manager(cef,src/'Resources/AppIcon.icns',app/'Contents/Resources/ExtensionManager')
