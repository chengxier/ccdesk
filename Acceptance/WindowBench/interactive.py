"""Hold a background session while exercising the preview controls."""
from harness import *
before=read()
try:
    s=start(title='多窗口预览')
    previews=call('window_previews',window_ids=list(ids.values())[1:],include_images=False)
    frame=call('screenshot')
    action('move',**point(frame,460,474))
    print('READY',ids,flush=True)
    last=1
    for _ in range(320):
        time.sleep(.25)
        if (out/'end-preview').exists():break
        r=call('window_previews',include_images=False)
        if r['target_generation']!=last:
            last=r['target_generation']
            action('wait',milliseconds=0,expected_error=True)
            new=call('observe')
            print('SWITCH',new['session_target'],flush=True)
            action('wait',milliseconds=0)
            subprocess.run([out/'pip',str(out/('selected-'+str(last)+'-'))])
finally:
    try:close()
    except ValueError:pass
    (out/'end-preview').unlink(missing_ok=True)
