#!/usr/bin/env python3
"""Ask Claude to continue if its own computer-control session is still open."""
import json, os, pathlib, sys, tempfile

def main():
    event = json.load(sys.stdin)
    transcript = pathlib.Path(event['transcript_path'])
    calls, active, from_plan = {}, None, False
    with transcript.open(encoding='utf-8') as source:
        for line in source:
            try: record = json.loads(line)
            except ValueError: continue
            message = record.get('message') or {}
            content = message.get('content') or []
            if not isinstance(content, list): continue
            for item in content:
                if not isinstance(item, dict): continue
                if item.get('type') == 'tool_use':
                    name = item.get('name', '')
                    prefix = 'mcp__agent-computer-use__'
                    if name.startswith(prefix) and name[len(prefix):] in {
                        'computer_session_open', 'computer_session_close', 'computer_run', 'computer_browser'
                    }:
                        calls[item.get('id')] = name[len(prefix):]
                elif item.get('type') == 'tool_result':
                    action = calls.get(item.get('tool_use_id'))
                    if not action: continue
                    raw = item.get('content')
                    if isinstance(raw, list):
                        raw = next((v.get('text') for v in raw if isinstance(v, dict) and v.get('type') == 'text'), None)
                    try: result = raw if isinstance(raw, dict) else json.loads(raw)
                    except (ValueError, TypeError): continue
                    if not isinstance(result, dict): continue
                    state, sid = result.get('state'), result.get('session_id')
                    if state == 'closed':
                        if (action == 'computer_session_close' and sid == active) or (action == 'computer_run' and from_plan):
                            active, from_plan = None, False
                    elif state == 'active' and isinstance(sid, str) and sid:
                        if action == 'computer_session_open' and result.get('scope') != 'control': continue
                        if action in ('computer_session_open', 'computer_browser', 'computer_run'):
                            active, from_plan = sid, action == 'computer_run'
    if not active: return
    # Bound retries for the same desktop lease; no chat content or credentials stored.
    import hashlib
    tag = hashlib.sha256(active.encode()).hexdigest()
    directory = pathlib.Path(tempfile.gettempdir()) / ('claude-cua-stop-' + str(os.getuid()))
    directory.mkdir(mode=0o700, exist_ok=True)
    path = directory / tag
    try: count = int(path.read_text())
    except (OSError, ValueError): count = 0
    if count >= 3: return
    path.write_text(str(count + 1)); path.chmod(0o600)
    print(json.dumps({'decision':'block','reason':'Your Computer Use control session is still open. Continue the user’s pending task using fresh observations; do not repeat completed actions. When done or unable to proceed, call computer_session_close and report the actual outcome. If you need user input, close the control session before asking.'}))

if __name__ == '__main__':
    try: main()
    except (OSError, ValueError, KeyError, TypeError): pass
