import json,os,runpy,sys,time,base64,statistics,subprocess,math
from pathlib import Path
root=Path(__file__).resolve().parents[2]
out=Path(sys.argv[1]).resolve()
probe=runpy.run_path(str(root/'Scripts/probe-app.py'))
url,token=probe['pairing_from_config']("computer_use")
if not token or not url or not url.startswith("http://127.0.0.1:"):raise RuntimeError("Local pairing not configured")
m=probe['MCP'](url,token)
m.handshake()
def read():
    return json.loads((out/'state.json').read_text())
def win(name):
    return next(w for w in read()['windows'] if w['name']==name)
ids={w['name']:w['id'] for w in read()['windows']}
sid=None
log=[]
def call(name,expected_error=False,save_image=None,**args):
    if sid and name not in ['session_open']:args['session_id']=sid
    r,dt=m.call("computer_"+name,args)
    obj=probe['structured'](r)
    fail=probe['is_error'](r)
    if fail!=expected_error:
        print(name,'unexpected result',str(obj)[:480],flush=True)
        raise ValueError(name)
    if save_image:
        photos=[i for i in r['result']['content'] if i.get('type')=='image']
        for i,image in enumerate(photos):
            (out/(save_image+str(i)+'.jpg')).write_bytes(base64.b64decode(image['data']))
    log.append([name,args.get('action_type'),round(dt,3),fail,obj.get('route')])
    return obj
def start(which='A',title='Window Bench',mode='background'):
    global sid
    w=call('list_windows',app='Window Bench')['windows']
    assert all(any(x['id']==wid for x in w) for wid in ids.values()),(w,ids)
    r=call('session_open',target_id=str(ids[which]),target_type='window',title=title,delivery_mode=mode)
    sid=r['session_id']
    return r
def switch(which):
    return call('session_target',target_type='window',target_id=str(ids[which]))
def close():
    global sid
    if sid:call('session_close')
    sid=None
def action(kind,**args):return call('action',action_type=kind,**args)
def wait_for(predicate,timeout=1.2):
    t=time.monotonic()
    while time.monotonic()-t<timeout:
        if predicate():return True
        time.sleep(.012)
    return False
def point(frame,x,y,**kw):
    return dict(frame_id=frame['frame_id'],x=x*frame['pixel_width']/920,y=y*frame['pixel_height']/664,**kw)
if __name__=='__main__':
    try:
        start()
        o=call('observe',save_image='shot')
        print(o['screenshot'],flush=True)
        print([(n['role'],n.get('label'),n.get('value')) for n in o.get('accessibility',{}).get('nodes',[])],flush=True)
        print(call('window_previews',window_ids=list(ids.values())[1:],save_image='small'),flush=True)
        print(action('click',**point(o['screenshot'],340,474)))
        print(action('click',**point(o['screenshot'],160,152)))
        print(action('click',**point(o['screenshot'],200,234)))
        print(action('type_text',text='窗口对照 🧭 123',replace=True))
        time.sleep(.65);print(read()['windows'],log,flush=True)
        time.sleep(4)
    finally:close()
