#!/usr/bin/env python3
"""Write an independent baseline for a run: source manifest, binaries, signature,
running process, and the live MCP tool surface.

    python3 Scripts/baseline.py                 # -> Acceptance/runs/<run-id>/
    python3 Scripts/baseline.py --run-id e0-1

Nothing here changes the app; every step is read-only.
"""
import argparse
import hashlib
import json
import os
import platform
import re
import subprocess
import time
import urllib.request

PROJECT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "/Applications/Computer Use.app"
DIST = os.path.join(PROJECT, "dist/Computer Use.app")
SOURCE_ROOTS = ("Sources", "Tests", "Scripts", "Integrations", "Resources", "Acceptance")


def sh(cmd, timeout=60):
    try:
        out = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
        return out.stdout.strip()
    except Exception as exc:  # noqa: BLE001
        return f"<error: {exc}>"


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def token_from_config(pairing="computer_use"):
    """Return (url, token) for one named pairing; never scans unrelated servers."""
    path = os.path.expanduser("~/.hermes/config.yaml")
    try:
        lines = open(path).read().splitlines()
    except OSError:
        return None, None
    in_servers = False
    in_pairing = False
    url = token = None
    for line in lines:
        if re.match(r"^mcp_servers:\s*$", line):
            in_servers = True
            continue
        if in_servers and re.match(r"^\S", line):
            break
        if in_servers:
            match = re.match(r"^  (\S+):\s*$", line)
            if match:
                in_pairing = match.group(1) == pairing
                continue
            if in_pairing:
                url_match = re.search(r'url:\s*"([^"]+)"', line)
                if url_match:
                    url = url_match.group(1)
                auth = re.search(r'Authorization:\s*"Bearer\s+([^"]+)"', line)
                if auth:
                    token = auth.group(1)
    return url, token


def mcp_surface(url, token):
    if not (url and token):
        return {"ok": False, "reason": "no pairing url/token in ~/.hermes/config.yaml"}

    class MCP:
        def __init__(self):
            self.session = None
            self.n = 0

        def post(self, payload, timeout=30):
            headers = {"Content-Type": "application/json",
                       "Accept": "application/json, text/event-stream",
                       "Authorization": f"Bearer {token}"}
            if self.session:
                headers["Mcp-Session-Id"] = self.session
            req = urllib.request.Request(url, data=json.dumps(payload).encode(),
                                         headers=headers, method="POST")
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                sid = resp.headers.get("mcp-session-id")
                if sid:
                    self.session = sid
                ctype = resp.headers.get("content-type", "")
                raw = resp.read().decode("utf-8", "replace")
            if "text/event-stream" in ctype:
                out = {}
                for line in raw.splitlines():
                    if line.startswith("data:"):
                        msg = json.loads(line[5:].strip())
                        if msg.get("id") == payload.get("id"):
                            out = msg
                return out
            return json.loads(raw or "{}")

        def request(self, method, params=None):
            self.n += 1
            return self.post({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}})

    client = MCP()
    client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                  "clientInfo": {"name": "baseline", "version": "1.0"}})
    client.post({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})
    resp = client.request("tools/list")
    tools = (resp.get("result") or {}).get("tools") or []
    surface = {t["name"]: hashlib.sha256(
        json.dumps(t.get("inputSchema") or {}, sort_keys=True).encode()).hexdigest()[:16] for t in tools}
    return {"ok": bool(tools), "tool_count": len(tools), "schema_sha": surface}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-id", default=time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()))
    parser.add_argument("--pairing", default="computer_use")
    args = parser.parse_args()

    run_dir = os.path.join(PROJECT, "Acceptance", "runs", args.run_id)
    os.makedirs(run_dir, exist_ok=True)

    tracked = set(sh("git ls-files -- .").splitlines())
    untracked = [line[3:] for line in sh("git status --porcelain -uall -- .").splitlines()
                 if line.startswith("?? ")]
    files = {}
    for root in SOURCE_ROOTS:
        root_path = os.path.join(PROJECT, root)
        for base, _dirs, names in os.walk(root_path):
            for name in names:
                full = os.path.join(base, name)
                rel = os.path.relpath(full, PROJECT)
                if "/runs/" in rel or rel.endswith((".log", ".json")) and "/Acceptance/" in rel:
                    continue
                if os.path.getsize(full) > 4 << 20:
                    continue
                files[rel] = {"sha256": sha256(full), "bytes": os.path.getsize(full),
                              "tracked": rel in tracked}
    for rel in untracked:
        full = os.path.join(PROJECT, rel)
        if os.path.isfile(full):
            files.setdefault(rel, {"sha256": sha256(full), "bytes": os.path.getsize(full),
                                   "tracked": False})

    manifest_hash = hashlib.sha256(
        "".join(f"{k}:{v['sha256']}\n" for k, v in sorted(files.items())).encode()).hexdigest()

    binaries = {}
    for label, app in (("dist", DIST), ("installed", APP)):
        exe = os.path.join(app, "Contents/MacOS/AgentCUAApp")
        if os.path.exists(exe):
            binaries[label] = {"path": exe, "sha256": sha256(exe),
                               "bytes": os.path.getsize(exe)}
    signature = sh(f'codesign -dv --verbose=4 "{APP}" 2>&1 | head -12') if os.path.exists(APP) else ""

    pid = sh('pgrep -f "Computer Use.app/Contents/MacOS/AgentCUAApp" | head -1')
    listening = sh('lsof -nP -iTCP:8765 -sTCP:LISTEN | tail -1')

    url, token = token_from_config(args.pairing)
    baseline = {
        "run_id": args.run_id,
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "project": PROJECT,
        "git": {"head": sh("git rev-parse HEAD"), "branch": sh("git branch --show-current"),
                "modified": len([l for l in sh("git status --porcelain -- .").splitlines() if l.startswith(" M")]),
                "untracked": len(untracked)},
        "system": {"macOS": platform.mac_ver()[0], "arch": platform.machine(),
                   "swift": sh("swift --version | head -1")},
        "source": {"file_count": len(files), "manifest_sha256": manifest_hash},
        "binaries": binaries,
        "signature": signature,
        "process": {"pid": pid, "listening": listening},
        "pairing": {"name": args.pairing, "url": url, "token_present": bool(token)},
        "tools": mcp_surface(url, token),
    }

    with open(os.path.join(run_dir, "baseline.json"), "w") as handle:
        json.dump(baseline, handle, ensure_ascii=False, indent=2)
    with open(os.path.join(run_dir, "manifest.sha256"), "w") as handle:
        for rel, meta in sorted(files.items()):
            handle.write(f"{meta['sha256']}  {rel}\n")

    print(json.dumps({k: baseline[k] for k in ("run_id", "git", "source", "binaries", "process")},
                     ensure_ascii=False, indent=2))
    print(f"wrote {run_dir}/baseline.json and manifest.sha256")
    return 0 if baseline["tools"].get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
