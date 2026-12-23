"""Exercise duplicate and changing page-backdrop captures in signed Development."""
import argparse
import json
from pathlib import Path
from time import monotonic, sleep
from urllib.parse import quote

from check_webrtc import native_test_profile, wait_for


PAGE = """<!doctype html><meta charset=utf-8><title>TAIGA backdrop fixture</title>
<style>
body { margin:0; height:20000px; user-select:none;
  background:repeating-linear-gradient(#e14138 0 550px,#11b6a0 550px 1100px,
    #2848ad 1100px 1650px,#bd4ed7 1650px 2200px,#e9bd39 2200px 2750px) }
</style>"""


def check(command):
    url = 'data:text/html,' + quote(PAGE)
    tab = command('open', {'url': url})['id']
    command('window', {'focus': True})

    def backdrop():
        return command('geometry', {'diagnostics': True})['toolbarBackdrop']

    def capture_settled(after):
        geometry = command('geometry', {'diagnostics': True})
        if next(window['occluded'] for window in geometry['nativeWindows'] if window['main']):
            command('window', {'focus': True})
            return None
        state = geometry['toolbarBackdrop']
        if state['attempts'] > after and not state['capturePending'] and not state['captureInFlight']:
            return state

    def input_event(kind, **parameters):
        command('cdp', {'tab': tab, 'method': 'Input.dispatchMouseEvent',
                        'params': {'type': kind, 'x': 130, 'y': 180, **parameters}})

    assert not command('settings', {})['blurPanels'] and backdrop()['source'] == 'solid'
    command('settings', {'blurPanels': True})
    wait_for(lambda: backdrop()['hasPageImage'])
    before = backdrop()
    after = before
    for _ in range(5):
        input_event('mousePressed', button='left', clickCount=1)
        input_event('mouseReleased', button='left', clickCount=1)
        after = wait_for(lambda: capture_settled(after['attempts']))

    report = {
        'build': int(command('status', {})['build']),
        'unchangedCaptureAttempts': after['attempts'] - before['attempts'],
        'unchangedPageRenders': after['captures'] - before['captures'],
        'unchangedCapturesSkipped': after.get('unchangedCaptures', 0) - before.get('unchangedCaptures', 0),
    }
    start = monotonic()
    while monotonic() - start < 3:
        input_event('mouseWheel', deltaX=0, deltaY=110)
        sleep(.065)
    scrolling = backdrop()
    report['changedRendersDuringScroll'] = scrolling['captures'] - after['captures']
    scroll = command('cdp', {'tab': tab, 'method': 'Runtime.evaluate', 'params': {
        'expression': 'window.scrollY', 'returnByValue': True, 'throwOnSideEffect': True,
    }})
    report['scrolledPixels'] = scroll['result']['value']

    sleep(1.2)
    settled = backdrop()
    sleep(.6)
    idle = backdrop()
    report['chromeSettlesWhenIdle'] = idle['attempts'] == settled['attempts']
    report['transitionImageReleased'] = not idle.get('hasTransitionImage', True)

    command('open', {'url': url})
    command('window', {'focus': True})
    new_tab = wait_for(lambda: capture_settled(idle['attempts']))
    report['newTabReceivesOwnImage'] = new_tab['hasPageImage'] and new_tab['captures'] > idle['captures']
    command('settings', {'blurPanels': False})
    wait_for(lambda: not backdrop()['captureInFlight'])
    stopped = backdrop()
    assert stopped['source'] == 'solid' and not stopped['hasPageImage'] and not stopped['hasTransitionImage']
    input_event('mouseWheel', deltaX=0, deltaY=120)
    sleep(.8)
    report['solidDisablesCaptures'] = backdrop()['attempts'] == stopped['attempts'] and not backdrop()['capturePending']
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    with native_test_profile(args.app, foreground=True) as (command, _):
        result = check(command)
    result['cleanNativeExit'] = True
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result))
    assert result['unchangedCaptureAttempts'] >= 5 and result['unchangedPageRenders'] == 0, 'Static page blur was rebuilt'
    assert result['unchangedCapturesSkipped'] >= 5
    assert 3 <= result['changedRendersDuringScroll'] <= 7 and result['scrolledPixels'] > 1000
    assert result['chromeSettlesWhenIdle'] and result['transitionImageReleased']
    assert result['newTabReceivesOwnImage'] and result['solidDisablesCaptures']
