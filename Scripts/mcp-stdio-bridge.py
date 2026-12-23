#!/usr/bin/env python3
"""Expose the paired local HTTP server to stdio-only desktop MCP hosts."""
import json
import signal
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


def stop(_signum, _frame):
    raise SystemExit(0)


def run():
    # Read the existing paired entry; never copy its token into another config.
    config = json.loads((Path.home() / ".claude.json").read_text())
    server = config["mcpServers"]["agent-computer-use"]
    endpoint = server["url"]
    parsed = urllib.parse.urlparse(endpoint)
    if parsed.scheme != "http" or parsed.hostname not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("Computer Use must use a local HTTP endpoint")
    headers = dict(server.get("headers", {}))
    headers.update({"Content-Type": "application/json", "Accept": "application/json"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    transport = None
    try:
        for line in sys.stdin.buffer:
            request = None
            try:
                request = json.loads(line)
                if not isinstance(request, dict):
                    raise ValueError("Expected a JSON-RPC object")
                active_headers = dict(headers)
                if transport:
                    active_headers["Mcp-Session-Id"] = transport
                http = urllib.request.Request(endpoint, data=json.dumps(request).encode(),
                                              headers=active_headers, method="POST")
                with opener.open(http, timeout=330) as response:
                    transport = response.headers.get("Mcp-Session-Id", transport)
                    body = response.read()
                    if body and "id" in request:
                        result = json.loads(body)
                        sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
                        sys.stdout.flush()
            except Exception as error:
                # Do not replay a possibly dispatched action or print credentials.
                if isinstance(request, dict) and "id" in request:
                    detail = ("HTTP " + str(error.code)) if isinstance(error, urllib.error.HTTPError) else type(error).__name__
                    result = {"jsonrpc": "2.0", "id": request["id"], "error": {
                        "code": -32000, "message": "Computer Use connection failed (" + detail + "). Reconnect, then open a fresh desktop session."}}
                    sys.stdout.write(json.dumps(result) + "\n")
                    sys.stdout.flush()
                else:
                    print("Computer Use bridge could not process a notification.", file=sys.stderr)
    finally:
        if transport:
            try:
                headers["Mcp-Session-Id"] = transport
                with opener.open(urllib.request.Request(endpoint, headers=headers, method="DELETE"), timeout=3):
                    pass
            except Exception:
                pass


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        run()
    except Exception:
        print("Computer Use bridge could not load its existing local pairing.", file=sys.stderr)
        sys.exit(1)
