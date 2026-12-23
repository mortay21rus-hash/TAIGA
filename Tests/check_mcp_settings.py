"""Real app-bound MCP settings operations, identity rejection and exact restoration."""
import argparse,json
from pathlib import Path
from check_webrtc import native_test_profile,wait_for

def check(c):
    bundle='app.taiga.browser.dev'
    baseline=c('settings',{})
    bound=lambda args:c('settings',{'requiredBundle':bundle,**args})
    def rejected(args,fragment):
        try:c('settings',args)
        except RuntimeError as error:
            assert fragment in str(error),str(error)
        else:raise AssertionError('Invalid settings command was accepted')
        assert c('settings',{})==baseline,'Rejected command changed preferences'
    try:
        assert bound({})==baseline,'Bound default read differs from the unbound read'
        assert bound({'operation':'status'})==baseline
        shade=.2 if baseline['shade']!=.2 else .3
        changed=bound({'operation':'update','shade':shade})
        assert changed=={**baseline,'shade':shade}
        assert c('settings',{})==changed
        assert bound({'operation':'update','shade':baseline['shade']})==baseline
        for style in ('pastel', 'bright', 'solid', 'contrast'):
            for hue in ('blue', 'turquoise', 'green', 'yellow', 'orange', 'coral', 'purple'):
                theme = style + '-' + hue
                assert bound(dict(operation='update', theme=theme)) == {**baseline, 'theme': theme}
        assert bound(dict(operation='update', theme=baseline['theme'])) == baseline
        rejected({'requiredBundle': bundle, 'theme': 'solid-pink', 'shade': shade}, 'Неверный тип')
        updates = dict(wallpaperPreset='night', wallpaperSeason='spring', startPageFrost=100, clockUsesPageFrost=False)
        assert bound({'operation': 'update', **updates}) == {**baseline, **updates}
        assert bound({'operation': 'update', **{k: baseline[k] for k in updates}}) == baseline
        rejected({'requiredBundle': bundle, 'wallpaperPreset': 'silk', 'startPageFrost': -1}, 'Матовость')
        style = dict(baseline['clock'], font='rounded', weight='bold', width=140, glass=95)
        assert bound({'operation': 'update', 'clock': style}) == {**baseline, 'clock': style}
        partial = bound({'operation': 'update', 'clock': {'transparency': 45}})
        assert partial == {**baseline, 'clock': dict(style, transparency=45)}
        assert bound({'operation': 'update', 'clock': baseline['clock']}) == baseline
        rejected({'requiredBundle': bundle, 'shade': shade, 'clock': {'glass': 101}}, 'диапазона')
        for identity in ['app.taiga.browser.agent',False]:
            rejected({'requiredBundle':identity,'operation':'update','shade':shade},'другого экземпляра')
        rejected({'requiredBundle':bundle,'operation':'update','unrecognizedPreference':True},'Неизвестная')
        rejected({'requiredBundle':bundle,'operation':'status','shade':shade},'Неверное действие')
        rejected({'requiredBundle':bundle,'operation':'update','shade':1},'Затемнение')
        rejected({'requiredBundle':bundle,'operation':'invalid'},'Неверное действие')
        def windows():
            return {w['number'] for w in c('window',{'diagnostics':True})['nativeWindows']
                    if not w['main'] and not w['ownedSurface'] and w['visible'] and w['class']=='NSWindow'}
        before=windows()
        assert bound({'operation':'show'})==baseline
        wait_for(lambda:bool(windows()-before))
        return {'complete':True,'build':c('status',{})['build'],'onlyIsolatedProfile':True,
                'boundDefaultRead':True,'boundExplicitRead':True,'boundUpdateAndRestore':True,'clockPatchAndRestore':True,'wallpaperAndFrostRestored':True,
                'boundSettingsWindowShown':True,'wrongBundleAndTypeRejected':True,
                'unknownPreferenceRejected':True,'malformedOperationsRejected':True,
                'outOfRangeRejected':True,'finalPreferencesExact':c('settings',{})==baseline}
    finally:c('settings',{'operation':'update','shade':baseline['shade']})

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--app',type=Path,required=True);p.add_argument('--report',type=Path,required=True);a=p.parse_args()
    with native_test_profile(a.app) as (c,_):proof=check(c)
    proof['cleanNativeExit']=True;a.report.write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof))
