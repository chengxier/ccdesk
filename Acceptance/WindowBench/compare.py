"""Local signed application acceptance. Coordinates here are the same 2x dots as in the native run."""
from harness import *
import harness
points=[[100,374],[220,474],[340,574],[460,374],[580,474],[700,574],[820,374],[340,474],[100,574],[580,374],[820,574],[460,474]]
def lat(t):
    if not t:return {}
    return dict(n=len(t),p50=round(statistics.median(t),3),p95=round(sorted(t)[math.ceil(.95*len(t))-1],3),max=round(max(t),3))
def timed(name,fn):
    r=fn()
    elapsed.setdefault(name,[]).append(log[-1][2])
    return r
def evidence(name):
    if (out/'pip').exists():subprocess.run([out/'pip',str(out/(name+'-'))],check=True)
def assess(kind,passed):
    checks.append([kind,bool(passed)])
    if not passed:print('FAIL',kind,flush=True)
elapsed={};checks=[];claims=[];errors=[];menu={}
def report():
    s=read()
    desktop=[p for p in s['desktop'] if p['ms']>=begin['at']]
    cursor_moves=[e for e in desktop if e['type']=='poll']
    return dict(latency_ms={k:lat(v) for k,v in elapsed.items()},samples_ms=elapsed,points=points,
       checks=checks,errors=errors,results=claims,preview=menu,click_error_points=lat(errors),
       pointer_samples_at_mouse_down=len(pointer_samples),pointer_at_injected_point=sum(pointer_samples),
       first_front_pid=begin['desktop'][-1]['pid'],front_pids=sorted(set(e['pid'] for e in desktop)),
       switched_to_test_or_controller=any(e['pid'] in (s['pid'],app_pid) for e in desktop),
       pointer_position_changes=len(cursor_moves),
       changes_to_requested_click_points=sum(any(abs(p['x']-x)<1 and abs(p['y']-y)<1 for x,y in screen_points) for p in cursor_moves),
       first_window_state=begin['windows'],last_window_state=s['windows'],calls=log)
app_pid=int(subprocess.check_output(['pgrep','-x','AgentCUAApp']).splitlines()[0])
begin=read();screen_points=[];pointer_samples=[]
try:
    opened=timed('open',lambda:start('A',title='四窗操作对照'))
    initial=call('screenshot')
    previews=timed('prewarm',lambda:call('window_previews',window_ids=list(ids.values())[1:],save_image='preview'))
    assess("four independent windows",len(previews['windows'])==len(ids) and sum(w['active'] for w in previews['windows'])==1)
    time.sleep(.45)
    last=None
    old_field=None
    for index,name in enumerate(ids):
        if index:
            sw=timed('switch',lambda:switch(name))
            assess(name+' generation',sw['target_generation']==index+1)
            action('click',**point(last,100,374),expected_error=True)
            action('type_text',element_ref=old_field,text='stale',expected_error=True)
            action('wait',milliseconds=0,target_generation=index,expected_error=True)
        o=timed('observe',lambda:call('observe',save_image='observed-'+name))
        frame=o['screenshot'];last=frame
        assess(name+' geometry',frame['pixel_width']==920 and frame['pixel_height']==664)
        nodes=o['accessibility']['nodes']
        assess(name+' own AX tree',any(('Window '+name) in n.get('label','') for n in nodes))
        fld=next(n['element_ref'] for n in nodes if n['role']=='AXTextField');old_field=fld
        btn=next(n['element_ref'] for n in nodes if n.get('label')=='Count +1')
        right_before=read()['windows']
        for j,(x,y) in enumerate(points):
            base=win(name)
            a=timed('click',lambda:action('click',**point(frame,x,y),request_id=name+str(j)))
            screen_points.append([a['screen_point']['x'],a['screen_point']['y']])
            if j==0:
                replay=action('click',**point(frame,x,y),request_id=name+str(j))
                assess(name+' dedup',replay['deduplicated'])
            ok=wait_for(lambda:win(name)['hits']==base['hits']+1,.28)
            if ok:
                xy=win(name)['last'];error=math.hypot(xy[0]+20-x/2,312-xy[1]-y/2)
                errors.append(error)
                # The receiving app samples the system pointer separately in sendEvent.
                # Save only whether it coincided with the injected point, never its path.
                sample=next((e for e in reversed(read()['events']) if e['event']==1 and e['wid']==ids[name]),None)
                if sample and sample['gx']==screen_points[-1][0] and sample['gy']==screen_points[-1][1]:
                    pointer_samples.append(math.hypot(sample['x']-sample['gx'],sample['y']-sample['gy'])<1)
            else:error=None
            claims.append([name,j,ok,error])
            assess(name+' dot '+str(j),ok and error<.5)
        if index==0:
            time.sleep(.28);evidence('active')
            zoom=call('zoom',frame_id=frame['frame_id'],region=[40,304,880,624],save_image='zoom')
            assess('zoom',zoom['pixel_width']>=839)
        position=call('cursor_position')
        assess(name+' virtual cursor',[position['x'],position['y']]==points[-1])
        c0=win(name)
        timed('button',lambda:action('click',element_ref=btn))
        assess(name+' button',wait_for(lambda:win(name)['count']==c0['count']+1))
        timed('right',lambda:action('click',**point(frame,460,474),button='right'))
        assess(name+' right',wait_for(lambda:win(name)['right']==c0['right']+1,.45))
        timed('scroll',lambda:action('scroll',**point(frame,460,474),scroll_direction='down',scroll_amount=1))
        assess(name+' scroll',wait_for(lambda:win(name)['scroll']>c0['scroll'],.45))
        timed('drag',lambda:action('drag',frame_id=frame['frame_id'],from_x=100,from_y=374,to_x=700,to_y=574))
        assess(name+' drag',wait_for(lambda:win(name)['drags']==c0['drags']+1,.45) and win(name)['last']==[330,25])
        timed('focus',lambda:action('click',**point(frame,180,234)))
        timed('select',lambda:action('press_key',key='cmd+a'))
        phrase='窗口对照 🧭 123'
        a=timed('type',lambda:action('type_text',text=phrase))
        assess(name+' type',a['text_delivery_verified'] and wait_for(lambda:win(name)['text']==phrase))
        text='文档 '+name+' · 已核验 🧭'
        a=timed('set',lambda:action('type_text',text=text,element_ref=fld,replace=True,expect={'element_ref':fld,'field_value':text}))
        assess(name+' readback',a['effect']=='verified' and wait_for(lambda:win(name)['text']==text))
        after=read()['windows']
        assess(name+' siblings',all(w==v for w,v in zip(right_before,after) if w['name']!=name))
        assess(name+' nonactive',all(not w['active'] for w in after))
        print(name,len(errors),{k:lat(v)['p50'] for k,v in elapsed.items()},flush=True)
    for name in list(ids)*2:
        sw=timed('switch',lambda:switch(name))
        frame=timed('screenshot',lambda:call('screenshot'))
        assess(name+' hot window frame',frame['session_target']['window_id']==ids[name] and frame['logical_bounds']==next(w['bounds'] for w in previews['windows'] if w['window_id']==ids[name]))
    call('session_target',target_type='window',target_id='4294967280',expected_error=True)
    assess('failed switch retains target',call('screenshot')['session_target']['window_id']==ids[name])
    steps=[dict(action_type='move',**point(frame,x,y)) for x,y in points]
    b=call('batch',actions=steps,include_final_screenshot=True)
    assess('move batch',b['succeeded'] and len(b['steps'])==12)
    time.sleep(2.2)
    menu=call('preview_stats')
    action('move',**point(frame,580,474))
    time.sleep(.35)
    evidence('last')
finally:
    close();time.sleep(.15)
    r=report()
    (out/'comparison.json').write_text(json.dumps(r,indent=2,ensure_ascii=False))
    print({k:r[k] for k in ('latency_ms','preview','click_error_points','first_front_pid','front_pids','switched_to_test_or_controller','pointer_position_changes','changes_to_requested_click_points')})
    print(len(checks),'checks',sum(not x[1] for x in checks),'failed')
if not all(c[1] for c in checks):sys.exit(1)
