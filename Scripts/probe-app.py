#!/usr/bin/env python3
"""Probe the Computer Use app's MCP endpoint with the standard library only.

    python3 Scripts/probe-app.py schema     # tool names + required params
    python3 Scripts/probe-app.py windows    # list_windows, no session opened
    python3 Scripts/probe-app.py health     # open a window session, observe, close

The bearer token is read from ~/.hermes/config.yaml
(mcp_servers.computer_use.headers.Authorization) unless --token is given.
"""
import argparse
import json
import re
import sys
import time
import urllib.request

DEFAULT_URL = "http://127.0.0.1:8765/mcp"
CONFIG = "~/.hermes/config.yaml"


def pairing_from_config(name):
    """(url, token) for exactly one mcp_servers entry; no cross-server token reuse."""
    import os
    try:
        lines = open(os.path.expanduser(CONFIG)).read().splitlines()
    except OSError:
        return None, None
    in_servers = in_pairing = False
    url = token = None
    for line in lines:
        if re.match(r"^mcp_servers:\s*$", line):
            in_servers = True
            continue
        if in_servers and re.match(r"^\S", line):
            break
        if not in_servers:
            continue
        entry = re.match(r"^  (\S+):\s*$", line)
        if entry:
            in_pairing = entry.group(1) == name
            continue
        if in_pairing:
            found = re.search(r'url:\s*"([^"]+)"', line)
            if found:
                url = found.group(1)
            auth = re.search(r'Authorization:\s*"Bearer\s+([^"]+)"', line)
            if auth:
                token = auth.group(1)
    return url, token


def is_error(resp):
    if not isinstance(resp, dict):
        return True
    if resp.get("error"):
        return True
    return bool((resp.get("result") or {}).get("isError"))


class MCP:
    def __init__(self, url, token):
        self.url = url
        self.token = token
        self.session = None
        self.n = 0

    def _post(self, payload, timeout=120):
        headers = {"Content-Type": "application/json",
                   "Accept": "application/json, text/event-stream",
                   "Authorization": f"Bearer {self.token}"}
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        req = urllib.request.Request(self.url, data=json.dumps(payload).encode(),
                                     headers=headers, method="POST")
        t0 = time.perf_counter()
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            sid = resp.headers.get("mcp-session-id")
            if sid:
                self.session = sid
            ctype = resp.headers.get("content-type", "")
            raw = resp.read().decode("utf-8", "replace")
        dt = (time.perf_counter() - t0) * 1000
        if "text/event-stream" in ctype:
            out = {}
            for line in raw.splitlines():
                if line.startswith("data:"):
                    msg = json.loads(line[5:].strip())
                    if msg.get("id") == payload.get("id"):
                        out = msg
            return out, dt
        return json.loads(raw or "{}"), dt

    def request(self, method, params=None, timeout=120):
        self.n += 1
        return self._post({"jsonrpc": "2.0", "id": self.n, "method": method,
                           "params": params or {}}, timeout)

    def notify(self, method, params=None):
        try:
            self._post({"jsonrpc": "2.0", "method": method, "params": params or {}}, 30)
        except Exception:
            pass

    def call(self, tool, args, timeout=120):
        return self.request("tools/call", {"name": tool, "arguments": args}, timeout)

    def handshake(self):
        self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                    "clientInfo": {"name": "probe-app", "version": "1.0"}})
        self.notify("notifications/initialized")


def structured(resp):
    result = (resp or {}).get("result", resp) or {}
    sc = result.get("structuredContent")
    if isinstance(sc, dict) and sc:
        return sc
    for block in result.get("content") or []:
        if block.get("type") == "text":
            try:
                return json.loads(block["text"])
            except Exception:
                return {"text": block["text"]}
    return result


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("command", choices=["schema", "windows", "health", "pick-window"])
    ap.add_argument("--pairing", default="computer_use")
    ap.add_argument("--url")
    ap.add_argument("--token")
    ap.add_argument("--window-id")
    args = ap.parse_args()

    url, token = pairing_from_config(args.pairing)
    url = args.url or url
    token = args.token or token
    if not url or not token:
        sys.exit(f"pairing '{args.pairing}' has no url/token in {CONFIG}; pass --url and --token")
    m = MCP(url, token)
    m.handshake()

    if args.command == "schema":
        r, dt = m.request("tools/list")
        tools = (r.get("result") or {}).get("tools") or []
        if is_error(r) or not tools:
            print(json.dumps(r, ensure_ascii=False)[:500], file=sys.stderr)
            sys.exit("tools/list returned an error or no tools")
        for t in sorted(tools, key=lambda x: x["name"]):
            sch = t.get("inputSchema") or {}
            print(f'{t["name"]}: required={sch.get("required") or []} '
                  f'props={len(sch.get("properties") or {})}')
        print(f"-- {len(tools)} tools in {dt:.0f} ms")
        return

    r, dt = m.call("computer_list_windows", {})
    if is_error(r):
        sys.exit(f"list_windows failed: {json.dumps(r, ensure_ascii=False)[:400]}")
    lw = structured(r)
    print(f"list_windows {dt:.0f} ms — {len(lw.get('windows') or [])} windows")
    if args.command == "pick-window":
        wins = lw.get("windows") or []
        preferred = next((w for w in wins if w.get("app") == "计算器" and w.get("on_screen")), None)
        fallback = next((w for w in wins if w.get("on_screen") and w.get("app")), None)
        target = preferred or fallback
        if target:
            print(target["id"])
        return

    if args.command == "windows":
        for w in (lw.get("windows") or [])[:15]:
            print(" ", json.dumps(w, ensure_ascii=False))
        return

    if not args.window_id:
        sys.exit("health needs --window-id (pick one from `windows`); the probe does not choose for you")
    wins = lw.get("windows") or []
    target = next((w for w in wins if str(w.get("id")) == str(args.window_id)), None)
    if target is None:
        sys.exit(f"window {args.window_id} is not in list_windows; re-run `windows`")
    if not target.get("on_screen"):
        sys.exit(f"window {args.window_id} is off-screen; pick an on-screen window")

    sid = None
    failed = False
    try:
        r, dt = m.call("computer_session_open", {"target_type": "window",
                                                 "target_id": str(args.window_id),
                                                 "title": "probe health",
                                                 "delivery_mode": "background"})
        if is_error(r):
            sys.exit(f"session_open failed: {json.dumps(r, ensure_ascii=False)[:400]}")
        opened = structured(r)
        sid = opened.get("session_id")
        print(f"session_open {dt:.0f} ms — {json.dumps(opened, ensure_ascii=False)[:200]}")
        if not sid:
            sys.exit("session_open returned no session_id")
        r, dt = m.call("computer_observe", {"session_id": sid, "max_elements": 40})
        if is_error(r):
            failed = True
            print(f"observe FAILED: {json.dumps(r, ensure_ascii=False)[:300]}")
        else:
            obs = structured(r)
            nodes = (obs.get("accessibility") or {}).get("nodes") or []
            print(f"observe {dt:.0f} ms — {len(nodes)} nodes, "
                  f"scope={str(obs.get('observation_scope'))[:90]}")
        r, dt = m.call("computer_preview_stats", {"session_id": sid})
        if is_error(r):
            failed = True
            print(f"preview_stats FAILED: {json.dumps(r, ensure_ascii=False)[:300]}")
        else:
            print(f"preview_stats {dt:.0f} ms — {json.dumps(structured(r), ensure_ascii=False)[:200]}")
    finally:
        if sid:
            try:
                r, dt = m.call("computer_session_close", {"session_id": sid})
                closed = structured(r)
                if is_error(r) or closed.get("state") != "closed":
                    failed = True
                    print(f"session_close NOT CONFIRMED: {json.dumps(r, ensure_ascii=False)[:300]}")
                else:
                    print(f"session_close {dt:.0f} ms — state={closed.get('state')}")
            except Exception as exc:  # noqa: BLE001
                failed = True
                print(f"session_close raised: {exc}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
