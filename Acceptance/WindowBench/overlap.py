"""Probe a covered web canvas without letting the sibling take the event."""
from pathlib import Path
import json,subprocess as sp,sys,time,os,signal,runpy,urllib.request
from chromiumcheck import Q,Sample,NoRedirect,front,settle
f=Path(sys.argv[1]).resolve()/'web'
out=Path(sys.argv[2]).resolve()
out.mkdir(exist_ok=False)
base=Path(__file__).resolve().parents[2]
t=runpy.run_path(str(base/'Scripts/probe-app.py'))
url,token=t['pairing_from_config']('computer_use')
assert url=='http://127.0.0.1:8765/mcp'
urllib.request.install_opener(urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()))
probe=t['MCP'](url,token);probe.handshake()
sid=None
def call(n,**kw):
    if sid:kw['session_id']=sid
    response,_=probe.call('computer_'+n,kw,timeout=12)
    if t['is_error'](response):raise RuntimeError('rejected '+n)
    return t['structured'](response)
def read():return json.loads((out/'web.json').read_text())
def order(pid):
    return [int(w['kCGWindowNumber']) for w in Q.CGWindowListCopyWindowInfo(17,0) if w.get('kCGWindowOwnerPID')==pid]
(out/'WebBench.html').write_bytes((f/'WebBench.html').read_bytes())
sampler=Sample();sampler.thread.start()
pid=None;report={}
try:
    app=f/'Web Bench.app'
    sp.check_call(['open','-gn',app,'--args',out,'--overlap'])
    for i in range(130):
        if (out/'web.json').exists():break
        settle(.075)
    state=read()
    assert sp.check_output(['ps','-p',str(state['pid']),'-o','comm='],text=True).strip()==str(app/'Contents/MacOS/WebBench')
    pid=state['pid'];sampler.pid=pid; wid=state['window']; cover=state['cover']
    assert front()!=pid and order(pid).index(cover)<order(pid).index(wid)
    sid=call('session_open',target_id=str(wid),target_type='window',title='WebKit · sibling test',delivery_mode='background')['session_id']
    if '--warm' in sys.argv:
        tree=call('accessibility_tree',max_elements=130)
        report['ax_roles']=[node['role'] for node in tree['nodes']]
    if '--settled' in sys.argv:settle(.7)
    img=call('screenshot')
    assert img['session_target']['window_id']==wid and front()!=pid
    r=call('action',action_type='click',frame_id=img['frame_id'],x=img['pixel_width']*.31,y=img['pixel_height']*.5)
    settle(.48)
    after=read();events=json.loads((out/'events.json').read_text())
    report.update(route=r.get('route'),hits=after.get('hits'),modifier=after.get('meta'),cover_received=any(e['wid']==cover and e['type'] in (1,2) for e in events),order_preserved=order(pid).index(cover)<order(pid).index(wid))
finally:
    try:
        if sid:report['closed']=call('session_close')['state']=='closed'
    finally:
        if pid and sp.run(['ps','-p',str(pid),'-o','comm='],capture_output=True,text=True).stdout.strip()==str(app/'Contents/MacOS/WebBench'):os.kill(pid,signal.SIGTERM)
        report['samples']=sampler.finish();print(report)
        (out/'result.json').write_text(json.dumps(report,indent=2))
assert report['hits']==1 and report['modifier'] is False and not report['cover_received'] and report['order_preserved']
assert not report['samples']['front_changes'] and not report['samples']['pointer_changes']
