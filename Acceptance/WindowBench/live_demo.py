"""Start an isolated five-window try-out. Do not sample the user's desktop."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

bench = Path(__file__).resolve().parent
duration = 75 if '--smoke' not in sys.argv else 6
if not (Path('/Applications/Computer Use.app/Contents/MacOS/AgentCUAApp')).is_file():
    raise SystemExit('未找到已安装的 Computer Use。')
print('正在打开本机画中画和五个临时测试窗口…', flush=True)
with tempfile.TemporaryDirectory(prefix='Computer-Use-Preview-') as temp:
    folder = Path(temp)
    subprocess.run(['bash', bench/'build.sh', folder, '--demo'], check=True)
    subprocess.run(['open', '-g', '/Applications/Computer Use.app', '--args', '--background'], check=True)
    # This helper starts behind the current app, in its own temporary bundle.
    subprocess.run(['open', '-gn', folder/'Window Bench.app', '--args', folder, '--five', '--demo'], check=True)
    pid = None
    try:
        for _ in range(100):
            if (folder/'state.json').is_file():
                break
            time.sleep(.05)
        import json
        pid = json.loads((folder/'state.json').read_text())['pid']
        sys.argv[1:] = [temp]
        import harness as h
        time.sleep(.7)
        h.start(title='画中画试用')
        try:
            h.call('window_previews',window_ids=list(h.ids.values())[1:],include_images=False)
            generation=1
            def place():
                f=h.call('screenshot')
                h.action('move', **h.point(f,460,474))
            place()
            print('拖动前窗，松手后默认贴角。按住 ⌥ 可自由放置。单击前窗进入对应窗口，切回本终端可继续预览。点露出的后窗切换目标。',flush=True)
            print('悬停可缩放、展开五窗总览或停止。%d 秒后自动关闭试用窗口。' % duration,flush=True)
            end=time.monotonic()+duration
            while time.monotonic()<end:
                time.sleep(.3)
                r=h.call('window_previews',include_images=False)
                if r['target_generation']!=generation:
                    generation=r['target_generation']
                    h.call('observe')
                    place()
                    print('已切换到新的测试窗口。', flush=True)
        finally:
            try:
                h.close()
            except ValueError:
                pass
    except (KeyboardInterrupt, ValueError):
        print('画中画会话已结束或当前控制权不可用。')
    finally:
        if pid:
            proc=subprocess.run(['ps','-p',str(pid),'-o','command='],capture_output=True,text=True)
            if proc.returncode==0 and str(folder/'Window Bench.app/Contents/MacOS/WindowBench') in proc.stdout and '--demo' in proc.stdout:
                try:
                    os.kill(pid,15)
                except ProcessLookupError:
                    pass
        print('试用结束。',flush=True)
