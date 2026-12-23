"""Expose just the controlled test pad briefly. Do not move the real pointer."""
from harness import *
import re
begin=read()
def panels(prefix=None):
    return subprocess.check_output([out/'pip'] + ([str(out/prefix)] if prefix else []),text=True)
try:
    start('D',title='虚拟光标定位')
    frame=call('screenshot')
    (out/'show-test-target').touch()
    time.sleep(.2)
    a=action('move',**point(frame,340,474))
    tip=a['screen_point']
    assert wait_for(lambda:'Computer Use Pointer' in panels(),1.2),'visible overlay missing'
    time.sleep(.14)
    capture=panels('visible-')
    print(capture)
    pos=re.search(r'Computer Use Pointer \(([-0-9.]+), ([-0-9.]+), ([-0-9.]+), ([-0-9.]+)\)',capture)
    x,y,w,h=[float(v) for v in pos.groups()]
    err=math.hypot(tip['x']-x-w/2,tip['y']-y-h/2)
    time.sleep(2.1)
    gone='Computer Use Pointer' not in panels()
    desktop=[p for p in read()['desktop'] if p['ms']>=begin['at']]
    front=sorted(set([begin['desktop'][-1]['pid']]+[p['pid'] for p in desktop]))
    result=dict(point=tip,overlay=[x,y,w,h],error_pt=err,expired=gone,front_pids=front,
                pointer_position_changes=sum(p['type']=='poll' for p in desktop))
    print(result)
    (out/'pointer-result.json').write_text(json.dumps(result,indent=2))
    assert err<1 and gone and read()['pid'] not in front
finally:close()
