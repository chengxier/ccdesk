"""Two local applications. Effects are read out of WebKit's JS, independently of MCP."""
from harness import *

def web():
    return json.loads((out/'web/web.json').read_text())
begin=read()
before=web()
evidence={'before':before,'actions':[],'checks':{}}
def check(key,value):
    evidence['checks'][key]=bool(value)
    print('OK' if value else 'FAIL',key,flush=True)
def do(name,kind,**kw):
    r=action(kind,**kw)
    evidence['actions'].append([name,log[-1][2],r.get('route'),r.get('effect'),r.get('warning')])
    return r
try:
    start('A',title='网页与窗口联动')
    call('session_target',target_type='window',target_id=str(before['window']))
    o=call('observe',save_image='web')
    def fields():
        return [n for n in (o.get('accessibility') or {}).get('nodes',[]) if n['role']=='AXTextField']
    check('field on first observation',len(fields())==1)
    if not fields():
        time.sleep(.4)
        o=call('observe',save_image='web')
    frame=o['screenshot']
    fld=fields()[0]['element_ref']
    btn=next(n['element_ref'] for n in o['accessibility']['nodes'] if n['role']=='AXButton' and 'Count' in n['label'])
    check('same 2x resolution as reference',frame['pixel_width']==1260 and frame['pixel_height']==992)
    args=lambda x,y:dict(x=x,y=y,frame_id=frame['frame_id'])
    do('button','click',element_ref=btn)
    check('button',wait_for(lambda:web()['count']==before['count']+1))
    do('canvas','click',**args(638,422))
    check('single hit',wait_for(lambda:web()['hits']==before['hits']+1))
    evidence['canvas']=web()
    check('same canvas point',web().get('x')==287 and web().get('y')==31)
    check('no Command on canvas',web().get('meta')==False)
    do('drag','drag',frame_id=frame['frame_id'],from_x=238,from_y=420,to_x=646,to_y=512)
    check('drag',wait_for(lambda:web()['drag']==before['drag']+1))
    check('no Command on drag',web().get('meta')==False)
    do('right','click',button='right',**args(712,412))
    check('right',wait_for(lambda:web()['right']==before['right']+1))
    do('scroll','scroll',scroll_direction='down',scroll_amount=1,**args(656,380))
    check('scroll',wait_for(lambda:web()['scroll']>before['scroll']))
    do('focus','click',**args(490,282))
    first='中文与 Emoji ✏️ '+str(before['count'])
    r=do('type CJK','type_text',text=first,replace=True)
    check('independent DOM readback',r['effect']=='verified' and wait_for(lambda:web()['value']==first))
    r=do('set','set_value',element_ref=fld,text='原生与网页 🧭 对照')
    check('set',r['effect']=='verified' and wait_for(lambda:web()['value']=='原生与网页 🧭 对照'))
    do('select','select_text',element_ref=fld,text='网页',prefix='原生与',suffix=' 🧭')
    r=do('type','type_text',text='WebKit')
    check('matching native replacement',r['effect']=='verified' and wait_for(lambda:web()['value']=='原生与WebKit 🧭 对照'))
    do('select after','select_text',element_ref=fld,text='🧭',selection_type='cursor_after')
    do('paste','paste',text=' ✓')
    check('insert after composed emoji',wait_for(lambda:web()['value']=='原生与WebKit 🧭 ✓ 对照'))
    o=call('observe',save_image='web-result')
    check('AX also reflects JS state',any(web()['value'] in n['label'] for n in fields()))
    time.sleep(.22)
    if (out/'pip').exists():subprocess.run([out/'pip',str(out/'web-')],check=True)
    switch('A')
    check('returned to the same sibling',call('screenshot')['session_target']['window_id']==ids['A'])
finally:
    close()
    time.sleep(.2)
    evidence['after']=web()
    desktop=[p for p in read()['desktop'] if p['ms']>=begin['at']]
    evidence['pointer_position_changes']=sum(p['type']=='poll' for p in desktop)
    evidence['front_pids']=sorted(set([begin['desktop'][-1]['pid']]+[p['pid'] for p in desktop]))
    check('web fixture never activated',before['pid'] not in evidence['front_pids'])
    (out/'web-verified.json').write_text(json.dumps(evidence,ensure_ascii=False,indent=2))
    print(evidence['actions'])
if not all(evidence['checks'].values()):sys.exit(1)
