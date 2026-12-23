"""One-shot control acceptance. Run with a fresh five-window fixture directory."""
import json
from time import monotonic
import harness as h

rows = []
def run(name, steps, fail=False, **params):
    req = dict(request_id=name, steps=steps, window_id=h.ids['A'])
    if 'app' in params:
        del req['window_id']
    req.update(params)
    start = monotonic()
    r = h.call('run', expected_error=fail, **req)
    rows.append(dict(task=name, ms=round((monotonic()-start)*1000,1), response=r))
    print(name, rows[-1]['ms'], r, flush=True)
    return r

def counts():
    return [h.win(n)['count'] for n in 'ABCDE']

assert counts() == [0]*5
click = {'click': 'Count +1'}
initial = {'expect': 'Window A 0 / 0'}
bad = {'expect': 'Window A 9 / 9'}
sequence = [initial, click, {'expect': 'Window A 1 / 0'}]
assert 'text' in run('bad-step', [click, {'pause': 5}], True)
assert 'text' in run('ambiguous-window', [click], True, app='Window Bench')
r = run('first-window', [{'window_id':h.ids['A']}, initial], app='Window Bench')
assert r['state']=='closed' and r['completed']==2
r = run('precondition', [bad, click], True)
assert r['state']=='closed' and not r['input_attempted'] and counts()==[0]*5
r = run('known-target', sequence)
assert r['state']=='closed' and r['results'][2]['verified']=='Window A 1 / 0'
assert r == run('known-target', sequence)
assert 'text' in run('known-target', [click], True)
assert counts()==[1,0,0,0,0]
r = run('failed-expect', [click,bad,click], True)
assert r['state']=='closed' and r['completed']==1 and r['input_attempted']
assert r == run('failed-expect',[click,bad,click],True)
assert counts()==[2,0,0,0,0]
r = run('multi-window', [{'expect':'Window A 2 / 0'}, {'window_id':h.ids['B']},
                         {'expect':'Window B 0 / 0'}, click, {'expect':'Window B 1 / 0'},
                         {'window_id':h.ids['A']}, {'expect':'Window A 2 / 0'}])
assert r['completed']==7 and counts()==[2,1,0,0,0]
r = run('compact-read',[{'read':True}],keep_open=True)
h.sid = r['session_id']
try:
    assert r['state']=='active'
    assert any('Window A' in v for v in r['results'][0]['labels'])
    assert h.call('accessibility_tree')['nodes']
finally:
    h.close()
r = run('value-column',[{'expect':'2 / 0'}, {'fill':'Input A','text':'Local test 文字'}, {'expect':'Input A: Local test 文字'}])
assert r['state']=='closed' and r['results'][-1]['verified']=='Input A: Local test 文字'
assert h.wait_for(lambda: h.win('A')['text']=='Local test 文字')
r = run('retain-reuse',[{'read': True}],keep_open=True)
try:
    assert 'text' in run('refuse-different',[click],True,window_id=h.ids['B'])
    resumed = run('resume',[{'expect':'Window A 2 / 0'}, click, {'expect':'3 / 0'}])
    assert resumed['state']=='closed' and resumed['completed']==3
except BaseException:
    h.sid=r['session_id']
    h.close()
    raise
assert counts()==[3,1,0,0,0]
(h.out/'direct-results.json').write_text(json.dumps(rows,indent=2))
