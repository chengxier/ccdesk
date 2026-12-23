"""Verify ephemeral browser tabs on the signed Computer Use release. Local test pages only."""
from pathlib import Path
import sys,time,json,base64,urllib.request,threading,http.server,runpy,subprocess
from chromiumcheck import Sample, NoRedirect, Q, settle
here=Path(__file__).resolve().parent
out=Path(sys.argv[1]).resolve()
out.mkdir(exist_ok=True,parents=True)
test = runpy.run_path(str(here.parents[1]/'Scripts/probe-app.py'))
u,key=test['pairing_from_config']('computer_use')
port=int(sys.argv[2]) if len(sys.argv)>2 else 8765
mode=sys.argv[3] if len(sys.argv)>3 else "foreground"
assert mode in ("foreground", "background", "panel-geometry")
assert port in [8765,18765]
assert u=='http://127.0.0.1:8765/mcp'
pids=subprocess.check_output(['lsof','-nP','-t','-iTCP:'+str(port),'-sTCP:LISTEN'],text=True).split()
app=Path('/Applications/Computer Use.app' if port==8765 else here.parents[1]/'dist/Computer Use.app')
assert len(pids)==1 and subprocess.check_output(['ps','-p',pids[0],'-o','comm='],text=True).strip()==str(app/'Contents/MacOS/AgentCUAApp')
urllib.request.install_opener(urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()))
probe=test['MCP']('http://127.0.0.1:%d/mcp'%port,key)
probe.handshake()
class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ['/A','/B','/C','/D','/E']: self.send_error(404);return
        self.send_response(200);self.send_header('Content-Type','text/html; charset=utf-8')
        self.send_header('Cache-Control','no-store'); self.end_headers()
        self.wfile.write((here/'TabBench.html').read_bytes())
    def log_message(self,*a):pass
server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Page)
threading.Thread(target=server.serve_forever,daemon=True).start()
url='http://127.0.0.1:%d/'%server.server_port
sid=None;active=None;generation=None;cases=[];trace=[];pic=[]
def call(name,expect_error=False,image=None,**args):
    if sid:args['session_id']=sid
    r,ms=probe.call('computer_'+name,args,timeout=12)
    o=test['structured'](r)
    failed=bool(test['is_error'](r))
    trace.append(dict(operation=args.get('operation',name),elapsed_ms=round(ms,2),error=failed,expected_error=expect_error))
    if failed!=expect_error:
        print(name,args.get('operation'),o.get('text','')[:120],flush=True)
        raise AssertionError('mismatched receipt')
    if image:
        data=next(c['data'] for c in r['result']['content'] if c['type']=='image')
        (out/image).write_bytes(base64.b64decode(data))
    return o

def tab(op,expect=False,**args):
    global sid,generation,active
    if sid and op not in ('state','list'):
        args.setdefault('target_generation',generation);args.setdefault('tab_id',active)
    b=call('browser',expect_error=expect,operation=op,**args)
    if expect:return
    assert not sid or sid==b['session_id']
    sid=b['session_id'];active=b['tab_id'];generation=b['target_generation']
    if op!='list' and (b['page'].get('loading') or b['page'].get('needs_state')):
        for _ in range(14):
            time.sleep(.15)
            b=call('browser',operation='state')
            if 'document' in b['page']:break
    assert not b['page']['load_failed']
    return b
def item(b,label):
    return next(e for e in b['page']['document']['elements'] if e['label']==label)
def ok(label,which):
    assert which,label
    cases.append(label);print('PASS',label,flush=True)
def panels():
    rows=Q.CGWindowListCopyWindowInfo(Q.kCGWindowListOptionOnScreenOnly,Q.kCGNullWindowID)
    return [r for r in rows if r.get('kCGWindowOwnerPID')==int(pids[0]) and r.get('kCGWindowLayer')==3 and (r.get('kCGWindowName')=='Computer Use' or (r.get('kCGWindowBounds',{}).get('Width',0)>140 and not r.get('kCGWindowName')))]
def pip(label):
    settle(.16)
    pf=panels()
    if mode=="background":
        ok(label+' hidden with client in background', not pf)
        return
    assert len(pf)==1
    if mode=="panel-geometry":
        b=pf[0]['kCGWindowBounds']
        assert b['Width']>140 and b['Height']>90
        pic.append(dict(name=label,width=b['Width'],height=b['Height']))
        return
    b=pf[0];im=out/(label+'.png')
    subprocess.run(['/usr/sbin/screencapture','-x','-o','-l',str(b['kCGWindowNumber']),str(im)],check=True)
    pic.append({'shot':im.name,'width':b['kCGWindowBounds']['Width'],'height':b['kCGWindowBounds']['Height']})
def main():
    global sid
    b=tab('open',title='WebKit · Tab Bench',url=url+'A')
    first=active
    ok('isolated hidden session',b['visible'] is False and b['delivery_mode']=='background' and b['page']['title']=='Tab A')
    ok('protected value omitted', 'hidden-fixture-value' not in json.dumps(b))
    old=item(b,'Count +1')['ref']
    b=tab('click',ref=old)
    ok('single click','Count 1' in b['page']['document']['text'])
    tab('click',True,ref=old)
    b=tab('state')
    ok('duplicate reference rejected', 'Count 1' in b['page']['document']['text'])
    b=tab('fill',ref=item(b,'Bench input')['ref'],text='后台输入 🧭')
    ok('unicode and input event',item(b,'Bench input')['value']=='后台输入 🧭' and '后台输入 🧭' in b['page']['document']['text'])
    tab('fill',True,ref=item(b,'Protected')['ref'],text='discard')
    b=tab('state')
    tab('click',True,ref=item(b,'Disabled')['ref'])
    call('action',expect_error=True,action_type='wait',milliseconds=0)
    call('session_target',expect_error=True,target_type='window',target_id='1')
    call('screenshot',expect_error=True,preview_only=True,target_generation=generation)
    ok('protected field, disabled button, desktop input, desktop target and widget blocked',True)
    b=tab('state')
    b=tab('move',ref=item(b,'Count +1')['ref'])
    settle(.35)
    call('screenshot',image='hidden-a.jpg')
    pip('hidden-a-pip')
    pos=call('cursor_position')
    ok('virtual pointer',bool(pos))
    b=tab('scroll',pixels=580)
    ok('scroll',b['page']['document']['scroll_y']>0)
    b=tab('scroll',pixels=-580)
    oldRef=item(b,'Count +1')['ref']
    b=tab('new_tab',url=url+'B')
    second=active
    ok('new tab with generation',generation==2 and first!=active and len(b['tabs'])==2)
    tab('click',True,ref=oldRef)
    tab('select',True,tab_id=first,target_generation=1)
    b=tab('state')
    ok('old tab and stale generation rejected',b['page']['title']=='Tab B' and 'Count 0' in b['page']['document']['text'])
    b=tab('fill',ref=item(b,'Bench input')['ref'],text='标签 B')
    settle(.68)
    pip('hidden-b-pip')
    for name in ['C','D','E']:
        b=tab('new_tab',url=url+name)
        ok('open '+name,b['page']['title']=='Tab '+name)
    tab('new_tab',True,url=url+'A')
    b=tab('list')
    previews=call('window_previews',include_images=False)
    ok('five previews, sixth refused',len(previews['windows'])==5 and sum(x['active'] for x in previews['windows'])==1 and len(b['tabs'])==5)
    settle(.94)
    pip('hidden-five-pip')
    b=tab('select',tab_id=first)
    ok('A preserved after switching',item(b,'Bench input')['value']=='后台输入 🧭' and 'Count 1' in b['page']['document']['text'])
    b=tab('click',ref=item(b,'Count +1')['ref'])
    ok('click after switch','Count 2' in b['page']['document']['text'])
    settle(.8)
    pip('hidden-five-return')
    b=tab('close_tab',tab_id=second)
    ok('inactive tab closed',second not in b['tabs'] and len(b['tabs'])==4)
    b=tab('choose',ref=item(b,'Priority')['ref'],text='High')
    ok('select label and DOM change',item(b,'Priority')['value']=='high' and 'Priority high changes 1' in b['page']['document']['text'])
    b=tab('choose',ref=item(b,'Priority')['ref'],text='high')
    ok('unchanged selection is idempotent','changes 1' in b['page']['document']['text'])
    for bad in ['Locked','Same','Missing']:
        tab('choose',True,ref=item(b,'Priority')['ref'],text=bad)
        b=tab('state')
        ok('reject '+bad,item(b,'Priority')['value']=='high')
    for op,wanted,events in [('check',True,1),('check',True,1),('uncheck',False,2)]:
        b=tab(op,ref=item(b,'Flag')['ref'])
        ok('checkbox '+op+' '+str(events),item(b,'Flag')['checked']==wanted and 'flags '+str(events) in b['page']['document']['text'])
    b=tab('check',ref=item(b,'Option')['ref'])
    ok('radio selection',item(b,'Option')['checked'])
    tab('uncheck',True,ref=item(b,'Option')['ref'])
    b=tab('state')
    tab('click',True,ref=item(b,'Blocked')['ref'])
    b=tab('state')
    ok('ARIA disabled and radio reset refused',item(b,'Blocked')['disabled'] and item(b,'Option')['checked'])
    b=tab('fill',ref=item(b,'Notes')['ref'],text='文字 <b>Test</b>')
    ok('contenteditable literal markup',item(b,'Notes')['value']=='文字 <b>Test</b>')
    b=tab('hover',ref=item(b,'Shadow button')['ref'])
    ok('shadow hover', 'Hover observed' in b['page']['document']['text'])
    b=tab('click',ref=item(b,'Shadow button')['ref'])
    ok('shadow click','Shadow clicked' in b['page']['document']['text'])
    b=tab('scroll',ref=item(b,'Inside')['ref'],pixels=180)
    settle(.22)
    b=tab('state')
    ok('nested scrolling','Panel 180' in b['page']['document']['text'])
    tab('select',True,tab_id=second)
    tab('navigate',True,url='file:///nonexistent')
    tab('navigate',True,url='javascript:void(0)')
    b=tab('navigate',url=url+'D')
    ok('navigate and local scheme protection',b['page']['title']=='Tab D')
    b=tab('back')
    ok('history back',b['page']['title']=='Tab A')
    b=tab('forward')
    ok('history forward',b['page']['title']=='Tab D')
    b=tab('reload')
    ok('reload',b['page']['title']=='Tab D')
    ok('release',call('session_close')['state']=='closed')
    sid=None;settle(.48)
    ok('no orphan PiP',not panels())
sampler=Sample();sampler.pid=int(pids[0]);sampler.thread.start()
try:main()
finally:
    if sid:
        try:call('session_close')
        except Exception:pass
    metrics=sampler.finish()
    server.shutdown();server.server_close()
    (out/'hidden-checks.json').write_text(json.dumps(dict(checks=cases,toolCalls=trace,panels=pic,background=metrics),ensure_ascii=False,indent=2))
    print(metrics,flush=True)
