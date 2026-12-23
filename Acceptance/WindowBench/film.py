"""Run the actual local MCP app and record only its floating panel through ScreenCaptureKit."""
from harness import *
import re
label=sys.argv[2] if len(sys.argv)>2 else 'recording'
dst=out/(label+'.mp4')
stop=out/(label+'.stop')
ready=out/(label+'.mp4.ready')
assert not dst.exists(),dst
rec=None
steps=[]
initial=read()
web_state=json.loads((out/'web/web.json').read_text())
actors={initial['pid']:'appkit',web_state['pid']:'webkit',
        int(subprocess.check_output(['pgrep','-x','AgentCUAApp']).splitlines()[0]):'controller'}
phase_times=[]
def step(name):
    phase_times.append((read()['at'],name))
    steps.append([round(time.monotonic()-epoch,3),name])
    print(steps[-1],flush=True)
def gesture(*args,trace=None):
    env=os.environ.copy()
    if trace:env['TRACE']=str(out/(label+'-'+trace+'.json'))
    r=subprocess.run([out/'gesture',*map(str,args)],capture_output=True,text=True,env=env)
    if r.returncode:
        print('gesture failed',r.stdout,r.stderr,flush=True)
        r.check_returncode()
    return r.stdout
def pos():
    return [float(x) for x in re.findall(r'[-0-9.]+',gesture())]
def snap(name):
    subprocess.check_call([out/'pip',str(out/(label+'-'+name+'-'))])
def assert_target(wid):
    first=call('window_previews',include_images=False)
    assert next(w for w in first['windows'] if w['active'])['window_id']==wid
    action('wait',milliseconds=0,expected_error=True)
    new=call('observe')
    assert new['session_target']['window_id']==wid
    return new['screenshot']
try:
    # Match the count and cursor position in the reference using a real AX press.
    start(title='Window Bench')
    page=json.loads((out/'web/web.json').read_text())['window']
    if win('A')['count']==0:
        first=call('observe')
        btn=next(n['element_ref'] for n in first['accessibility']['nodes'] if n.get('label')=='Count +1')
        action('click',element_ref=btn)
        assert wait_for(lambda:win('A')['count']==1)
    call('session_target',target_type='window',target_id=str(page))
    time.sleep(.7)
    call('observe')
    close()
    start(title='Computer Use')
    call('window_previews',window_ids=[page],include_images=False)
    f=call('observe')['screenshot']
    action('move',**point(f,460,474))
    # Allow the standby image and the first WebKit paint to settle before recording.
    time.sleep(1.25)
    x,y,w,h=pos()
    print('origin',x,y,w,h,flush=True)
    assert w==256
    rx=max(0,int(x+w-558));ry=max(0,int(y-40))
    rec=subprocess.Popen([out/'record',dst,str(rx),str(ry),'580','470',stop])
    assert wait_for(lambda:ready.exists(),5)
    epoch=time.monotonic()
    step('Two windows')
    snap('match')
    time.sleep(.8)
    step('Switch by clicking the exposed rear window')
    print(gesture('click',28,95))
    time.sleep(.48)
    web=assert_target(page)
    step('WebKit input')
    action('move',x=638,y=422,frame_id=web['frame_id'])
    time.sleep(.3)
    action('click',x=638,y=422,frame_id=web['frame_id'])
    time.sleep(.55)
    step('Return to AppKit')
    switch('A')
    f=call('screenshot')
    time.sleep(.33)
    action('move',**point(f,100,374))
    time.sleep(.35)
    step('Drag on canvas')
    action('drag',frame_id=f['frame_id'],from_x=100,from_y=374,to_x=700,to_y=574)
    time.sleep(.54)
    step('Drag preview')
    print(gesture('drag',114,78,-203,144,1.0,trace='out'))
    time.sleep(.41)
    step('Drag preview back')
    print(gesture('drag',114,78,203,-144,.85,trace='back'))
    time.sleep(.5)
    step('Enlarge')
    # Exercise the explicit context-menu command without moving the real cursor.
    print(gesture('zoom',130,94))
    time.sleep(.79)
    assert pos()[2] == w + 200, pos()
    snap('large')
    step('Compact')
    # Exercise the explicit context-menu command without moving the real cursor.
    print(gesture('zoom',130,94))
    time.sleep(.6)
    assert pos()[2] == w, pos()
    snap('compact')
    step('Release to dock')
    print(subprocess.check_output([out/'gesture','drag','114','78','-142','98','.55'],
                                  text=True, env=dict(os.environ,DOCK='1')))
    time.sleep(.7)
    print('docked',pos())
    snap('dock')
    step('Prepare five windows')
    call('window_previews',window_ids=[ids['B'],ids['C'],ids['D']],include_images=False)
    time.sleep(.85)
    for name in ['B','C','D','A']:
        step('Switch '+name)
        switch(name)
        f=call('screenshot')
        time.sleep(.3)
        action('move',**point(f,460,474))
        time.sleep(.55)
    snap('five')
    step('End')
    time.sleep(.3)
finally:
    if rec:
        stop.touch()
        rec.wait(timeout=10)
        for path in [stop,ready]:path.unlink(missing_ok=True)
    close()
    samples=[initial['desktop'][-1]]+[r for r in read()['desktop'] if r['ms']>initial['at']]
    def owner(row):return actors.get(row['pid'],'initial' if row['pid']==samples[0]['pid'] else 'other')
    def stage(row):return next((n for t,n in reversed(phase_times) if t<=row['ms']), 'setup')
    traj=[dict(stage=stage(b),before=owner(a),after=owner(b)) for a,b in zip(samples,samples[1:]) if a['pid']!=b['pid']]
    result=dict(start=owner(samples[0]),transitions=traj,ever_test_or_controller=any(r['pid'] in actors for r in samples),
                pointer_changes=sum((a['x'],a['y'])!=(b['x'],b['y']) for a,b in zip(samples,samples[1:])))
    print('desktop',result)
    (out/(label+'-desktop.json')).write_text(json.dumps(result,indent=2))
    (out/(label+'-steps.json')).write_text(json.dumps(steps,indent=2))
