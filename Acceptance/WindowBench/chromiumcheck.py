#!/usr/bin/python3
"""Isolated macOS background-input checks. Run /usr/bin/python3 -B chromiumcheck.py NEW_DIR.

Only the app's existing local MCP pairing can send input. The fixture reflects
its own DOM event counters in its title. This script reads them independently
through WindowServer, never connects to a browser debug port and never selects
an existing browser instance. The optional --launch-only flag sends no input.
"""

import argparse
import base64
import io
import json
import os
import plistlib
import re
import runpy
import secrets
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

import AppKit as A
import numpy as np
import objc
import Quartz as Q
from Foundation import NSURL, NSDate, NSRunLoop
from PIL import Image

HERE = Path(__file__).resolve().parent
BROWSERS = {
    "chrome": ("Google Chrome", "com.google.Chrome"),
    "edge": ("Microsoft Edge", "com.microsoft.edgemac"),
}
FIELDS = ["press", "edited", "hits", "x", "y", "drag", "right", "scroll", "meta", "events"]
WS = A.NSWorkspace.sharedWorkspace()


def settle(seconds):
    NSRunLoop.currentRunLoop().runUntilDate_(NSDate.dateWithTimeIntervalSinceNow_(seconds))


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Blocked(Exception):
    pass


def check(value, message):
    if not value:
        raise Blocked(message)


def front():
    current = WS.frontmostApplication()
    return current.processIdentifier() if current else 0


class Sample:
    """Keep only aggregate counts. Never write or print desktop locations."""

    def __init__(self):
        self.done = threading.Event()
        self.pid = 0
        self.data = {
            "samples": 0,
            "front_changes": 0,
            "browser_front": False,
            "pointer_changes": 0,
            "longest_gap_ms": 0,
        }
        self.previous = None
        self.thread = threading.Thread(target=self.poll, daemon=True)

    def poll(self):
        while not self.done.is_set():
            with objc.autorelease_pool():
                point = Q.CGEventGetLocation(Q.CGEventCreate(None))
                now = (time.monotonic(), front(), point.x, point.y)
                if self.pid and now[1] == self.pid:
                    self.data["browser_front"] = True
                if self.previous:
                    self.data["longest_gap_ms"] = max(
                        self.data["longest_gap_ms"], round(1000 * (now[0] - self.previous[0]), 1)
                    )
                    self.data["front_changes"] += int(now[1] != self.previous[1])
                    self.data["pointer_changes"] += int(now[2:] != self.previous[2:])
                self.data["samples"] += 1
                self.previous = now
            self.done.wait(0.010)

    def finish(self):
        self.done.set()
        self.thread.join(timeout=1)
        return dict(self.data)


class Browser:
    def __init__(self, kind, temp, report, force_ax=False):
        self.name, self.bundle = BROWSERS[kind]
        self.path = Path("/Applications") / (self.name + ".app")
        self.nonce = secrets.token_hex(7)
        self.title = re.compile(r"CUATest" + self.nonce + r":([0-9_]+):end")
        self.profile = temp / "blank"
        self.app = self.wid = None
        self.pid = 0
        self.force_ax = force_ax
        self.report = report
        report["browser"] = self.name

    def owns(self):
        if not self.app or self.app.isTerminated() or not self.pid:
            return False
        cmd = subprocess.run(
            ["/bin/ps", "-ww", "-p", str(self.pid), "-o", "command="],
            check=False,
            capture_output=True,
            text=True,
        ).stdout
        profile_arg = "--user-data-dir=" + str(self.profile)
        return (profile_arg + " ") in cmd and self.app.bundleIdentifier() == self.bundle

    def start(self, sampler, allow_visible=False):
        check(self.path.exists(), "browser unavailable")
        info = plistlib.loads((self.path / "Contents/Info.plist").read_bytes())
        check(info["CFBundleIdentifier"] == self.bundle, "unexpected browser identity")
        self.report["version"] = info["CFBundleShortVersionString"]
        self.profile.mkdir(mode=0o700)
        url = (HERE / "ChromiumBench.html").as_uri() + "#" + self.nonce
        args = [
            "--user-data-dir=" + str(self.profile),
            "--disable-background-networking",
            "--disable-default-apps",
            "--disable-extensions",
            "--disable-sync",
            "--disable-component-update",
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-search-engine-choice-screen",
            "--disable-background-mode",
            "--disable-translate",
            "--window-position=200,280",
            "--window-size=670,474",
            "--host-resolver-rules=MAP * ~NOTFOUND",
            "--proxy-server=http://127.0.0.1:1",
            "--disable-features=msEdgeFirstRunExperience,msEdgeStartupBoost,msEdgeWelcomePage",
        ]
        self.report["launch_mode"] = (
            "visible" if allow_visible else "no-startup-window + start-minimized"
        )
        if not allow_visible:
            args.extend(["--no-startup-window", "--start-minimized"])
        if self.force_ax:
            args.append("--force-renderer-accessibility")
        self.report["force_renderer_accessibility"] = self.force_ax
        args.append("--app=" + url)
        old = {p.processIdentifier() for p in WS.runningApplications()}
        flags = (
            A.NSWorkspaceLaunchNewInstance
            | A.NSWorkspaceLaunchWithoutActivation
            | A.NSWorkspaceLaunchWithoutAddingToRecents
        )
        if not allow_visible:
            flags |= A.NSWorkspaceLaunchAndHide
        app, error = WS.launchApplicationAtURL_options_configuration_error_(
            NSURL.fileURLWithPath_(str(self.path)),
            flags,
            {A.NSWorkspaceLaunchConfigurationArguments: args},
            None,
        )
        check(app is not None and not error, "launch failed")
        check(app.processIdentifier() not in old, "not an isolated instance")
        self.app = app
        self.pid = sampler.pid = app.processIdentifier()
        check(self.owns(), "profile or pid mismatch")
        for _ in range(70):
            settle(0.1)
            if not allow_visible:
                check(
                    not sampler.data["browser_front"] and not app.isActive(),
                    "startup activated browser",
                )
            check(not app.isTerminated(), "isolated application exited")
            rows = (
                Q.CGWindowListCopyWindowInfo(Q.kCGWindowListOptionOnScreenOnly, Q.kCGNullWindowID)
                or []
            )
            candidates = [
                r
                for r in rows
                if r.get("kCGWindowOwnerPID") == self.pid
                and r.get("kCGWindowLayer") == 0
                and self.title.search(r.get("kCGWindowName", ""))
            ]
            if len(candidates) == 1:
                self.wid = int(candidates[0]["kCGWindowNumber"])
                self.report["id"] = self.wid
                settle(0.35)
                self.report["before"] = self.read()
                return
        rows = Q.CGWindowListCopyWindowInfo(Q.kCGWindowListOptionAll, Q.kCGNullWindowID) or []
        self.report["offscreen_tagged_windows"] = sum(
            1
            for r in rows
            if r.get("kCGWindowOwnerPID") == self.pid
            and self.title.search(r.get("kCGWindowName", ""))
        )
        raise Blocked("no visible fixture window matching isolated PID and title")

    def read(self):
        rows = Q.CGWindowListCopyWindowInfo(Q.kCGWindowListOptionIncludingWindow, self.wid) or []
        matches = [
            self.title.search(r.get("kCGWindowName", ""))
            for r in rows
            if r.get("kCGWindowOwnerPID") == self.pid and r.get("kCGWindowNumber") == self.wid
        ]
        check(len(matches) == 1 and matches[0], "fixture window disappeared or changed")
        values = [int(x) for x in matches[0][1].split("_")]
        check(len(values) == len(FIELDS), "title counters malformed")
        return dict(zip(FIELDS, values))

    def guard(self):
        check(self.owns(), "isolated process no longer present")
        check(
            not self.app.isActive() and front() != self.pid,
            "browser became active, refusing further input",
        )
        return self.read()

    def close(self):
        if self.owns():
            self.app.terminate()
            for _ in range(40):
                settle(0.08)
                if self.app.isTerminated():
                    break
        self.report["isolated_browser_closed"] = not self.app or bool(self.app.isTerminated())


def run(kind, args):
    report = {
        "actions": [],
        "opened_session": False,
        "passed": False,
        "launch_only": args.launch_only,
    }
    with tempfile.TemporaryDirectory(prefix="cua-isolated-") as tmp:
        browser = Browser(kind, Path(tmp), report, args.ax)
        launch = Sample()
        launch.thread.start()
        try:
            try:
                previous = WS.frontmostApplication()
                browser.start(launch, args.allow_visible_launch)
                if args.allow_visible_launch and browser.app.isActive():
                    # Only restore the pre-launch owner while this temporary
                    # process itself is still active. Do not fight a new choice.
                    if previous and not previous.isTerminated() and front() == browser.pid and browser.owns():
                        report["restored_after_launch"] = bool(previous.activateWithOptions_(0))
                        settle(0.4)
                    print(
                        "Waiting up to 25 seconds for the fixture to leave the foreground.",
                        flush=True,
                    )
                    for _ in range(250):
                        settle(0.10)
                        if not browser.app.isActive() and front() != browser.pid:
                            settle(0.35)
                            break
            finally:
                report["launch"] = launch.finish()
            if not args.allow_visible_launch:
                check(not report["launch"]["browser_front"], "launch activated the browser")
            browser.guard()
            if not args.launch_only:
                exercise(browser, report)
        except Blocked as e:
            report["blocked"] = str(e)
        except Exception as e:  # noqa: BLE001 - only report type and location, never paired headers
            report["unexpected"] = type(e).__name__
            import traceback

            report["line"] = traceback.extract_tb(e.__traceback__)[-1].lineno
        finally:
            browser.close()
            if not report["isolated_browser_closed"]:
                report["passed"] = False
            (args.out / (kind + ".json")).write_text(json.dumps(report, indent=2) + "\n")
    print(kind, report, flush=True)
    return (
        "blocked" not in report
        and "unexpected" not in report
        and report["isolated_browser_closed"]
        and (args.launch_only or report.get("passed"))
    )


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--browser", choices=sorted(BROWSERS), default="chrome")
    parser.add_argument(
        "--allow-visible-launch",
        action="store_true",
        help="Explicitly allow startup to activate a new, empty test window. Input still requires background.",
    )
    parser.add_argument("--launch-only", action="store_true")
    parser.add_argument(
        "--ax",
        action="store_true",
        help="Explicitly enable the renderer AX tree in the empty profile",
    )
    opts = parser.parse_args()
    check(Q.CGPreflightScreenCaptureAccess(), "observer lacks permission to verify fixture titles")
    opts.out.mkdir(parents=True, exist_ok=False)
    return 0 if run(opts.browser, opts) else 1


def exercise(browser, report):
    """Call only Computer Use.app and treat the DOM counters as the action oracle."""
    probe = runpy.run_path(str(HERE.parents[1] / "Scripts/probe-app.py"))
    endpoint, token = probe["pairing_from_config"]("computer_use")
    check(
        token and re.fullmatch(r"http://127\.0\.0\.1:[0-9]+/mcp", endpoint or ""),
        "loopback pairing unavailable",
    )
    urllib.request.install_opener(
        urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    )
    client = probe["MCP"](endpoint, token)
    client.handshake()
    sid = None
    actions = report["actions"] = []
    report["closed"] = False

    def call(name, **args):
        if sid:
            args["session_id"] = sid
        if name not in ("session_close",):
            browser.guard()
        r, dt = client.call("computer_" + name, args, timeout=12)
        obj = probe["structured"](r)
        error = probe["is_error"](r)
        if name == "action":
            rec = {k: obj.get(k) for k in ("route", "effect", "text_delivery_verified") if k in obj}
            rec.update(error=error, ms=round(dt, 1))
            if error:
                desc = str(obj)
                rec["issue"] = next(
                    (
                        x
                        for x in (
                            "background_unavailable",
                            "AXPress was attempted",
                            "uncertain",
                            "stale",
                            "not available",
                            "accessibility",
                            "field",
                            "protected",
                        )
                        if x.lower() in desc.lower()
                    ),
                    "refused",
                )
            return rec
        check(not error, name + " rejected")
        if name in ("screenshot", "accessibility_tree"):
            tg = obj.get("session_target", {})
            check(
                tg.get("window_id") == browser.wid
                and tg.get("delivery_mode") == "background"
                and tg.get("target_generation") == generation,
                "wrong target or route",
            )
            check(obj.get("foreground_app", {}).get("pid") != browser.pid, "browser activated")
        if name == "screenshot":
            im = next(x for x in r["result"]["content"] if x["type"] == "image")
            return obj, Image.open(io.BytesIO(base64.b64decode(im["data"]))).convert("RGB")
        return obj

    def locate(role, label, attempts=4):
        for i in range(attempts):
            result = call("accessibility_tree", max_elements=500)
            nodes = result["nodes"]
            relevant = [
                n
                for n in nodes
                if n.get("role") == role and label in n.get("label", "") and n.get("enabled")
            ]
            if len(relevant) == 1:
                return relevant[0]["element_ref"]
            settle(0.22)
        report["ax_nodes"] = len(nodes)
        report["ax_fields"] = sum(n.get("role") == "AXTextField" for n in nodes)
        return None

    def act(label, kind, predicate, **kw):
        before = browser.guard()
        rec = call(
            "action",
            action_type=kind,
            target_generation=generation,
            request_id=browser.nonce + "-" + label,
            **kw,
        )
        rec["operation"] = label
        for _ in range(20):
            settle(0.045)
            after = browser.read()
            if predicate(before, after):
                break
        settle(0.09)
        after = browser.read()
        rec["confirmed"] = bool(predicate(before, after))
        rec["dom"] = after
        actions.append(rec)
        browser.guard()

    def frame():
        f, image = call("screenshot")
        p = np.array(image, dtype=np.int16)
        check(image.size == (f["pixel_width"], f["pixel_height"]), "unexpected frame dimensions")
        ys, xs = np.where((np.abs(p - [76, 99, 202]) < 23).all(axis=2))
        check(len(xs) > 30000, "fixture pad not visible")
        x, y, w, h = map(
            int, (xs.min(), ys.min(), xs.max() - xs.min() + 1, ys.max() - ys.min() + 1)
        )
        check(abs(w / h - 454 / 146) < 0.035 and len(xs) > 0.90 * w * h, "ambiguous pad location")
        return f["frame_id"], lambda u, v: (round(x + w * u / 454), round(y + h * v / 146))

    check(all(v == 0 for v in browser.read().values()), "fixture is not blank")
    sampler = Sample()
    sampler.pid = browser.pid
    sampler.thread.start()
    try:
        windows = call("list_windows", app=browser.app.localizedName())["windows"]
        check(
            any(
                w.get("id") == browser.wid and browser.title.search(w.get("title", ""))
                for w in windows
            ),
            "isolated window not present in MCP",
        )
        opening = call(
            "session_open",
            title="Browser Bench · " + browser.name,
            target_type="window",
            target_id=str(browser.wid),
            delivery_mode="background",
        )
        sid = opening["session_id"]
        report["opened_session"] = True
        generation = opening["target_generation"]
        check(opening["delivery_mode"] == "background", "unexpected delivery mode")
        report["background"] = True
        ref = locate("AXButton", "Bench +1")
        if ref:
            act("button", "click", lambda a, b: b["press"] == a["press"] + 1, element_ref=ref)
        else:
            actions.append(
                {"operation": "button", "confirmed": False, "issue": "AXButton not found"}
            )
        ref = locate("AXTextField", "Bench field")
        if ref:
            act(
                "text",
                "set_value",
                lambda a, b: b["edited"] == 1 and b["events"] > a["events"],
                element_ref=ref,
                text="后台 42 🧭",
            )
        else:
            actions.append(
                {"operation": "text", "confirmed": False, "issue": "AXTextField not found"}
            )
        fid, pt = frame()
        x, y = pt(171, 62)
        act(
            "canvas",
            "click",
            lambda a, b: (
                b["hits"] == a["hits"] + 1 and abs(b["x"] - 171) <= 2 and abs(b["y"] - 62) <= 2
            ),
            x=x,
            y=y,
            frame_id=fid,
        )
        fid, pt = frame()
        x, y = pt(85, 40)
        xx, yy = pt(303, 100)
        act(
            "drag",
            "drag",
            lambda a, b: b["drag"] == a["drag"] + 1,
            from_x=x,
            from_y=y,
            to_x=xx,
            to_y=yy,
            frame_id=fid,
        )
        fid, pt = frame()
        x, y = pt(240, 65)
        act(
            "scroll",
            "scroll",
            lambda a, b: b["scroll"] > a["scroll"],
            frame_id=fid,
            x=x,
            y=y,
            scroll_direction="down",
            scroll_amount=1,
        )
        fid, pt = frame()
        x, y = pt(307, 84)
        act(
            "context",
            "click",
            lambda a, b: b["right"] == a["right"] + 1,
            x=x,
            y=y,
            button="right",
            frame_id=fid,
        )
        report["after"] = browser.read()
    finally:
        try:
            if sid:
                report["closed"] = call("session_close")["state"] == "closed"
            settle(0.25)
        finally:
            report["during_session"] = sampler.finish()
    report["dom_checks_passed"] = (
        len(actions) == 6
        and all(a["confirmed"] for a in actions)
        and report["after"]["meta"] == 0
        and report["after"]["press"] == 1
        and report["after"]["hits"] == 2
    )
    during = report["during_session"]
    report["session_passed"] = bool(
        report["closed"]
        and report["dom_checks_passed"]
        and not any(a.get("error") for a in actions)
        and not during["browser_front"]
        and during["samples"] >= 2
        and during["front_changes"] == 0
        and during["pointer_changes"] == 0
    )
    launch = report["launch"]
    report["passed"] = bool(
        report["session_passed"]
        and not launch["browser_front"]
        and launch["front_changes"] == 0
        and launch["pointer_changes"] == 0
    )


if __name__ == "__main__":
    sys.exit(main())
