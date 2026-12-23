# Window Bench

This fixture tests the signed macOS app through its loopback MCP endpoint. It uses overlapping AppKit windows with identical titles and a nonpersistent WKWebView that loads local HTML. Start Computer Use first. The test harness reads the existing local `computer_use` pairing with the project's `Scripts/probe-app.py`. It requires control scope, Screen Recording and Accessibility. It does not edit pairings.

Run from the project root on a 2× display. Use the default compact panel size and leave room at its left and bottom for the recording. The recorder captures only the floating panel over a dark background, without audio. Use an empty output directory for each run.

```sh
bench="$PWD/Acceptance/WindowBench"
out="$(mktemp -d "$PWD/.build/window-bench.XXXXXX")"
bash "$bench/build.sh" "$out"
open -g "$out/Window Bench.app" --args "$out" --four
open -g "$out/web/Web Bench.app" --args "$out/web"
sleep 2
python3 "$bench/film.py" "$out" Computer-Use
python3 "$bench/compare.py" "$out"
python3 "$bench/pointercheck.py" "$out"
python3 "$bench/webcheck.py" "$out"
```

- `film.py` uses a real accessibility press on an empty fixture, then exercises rear-window selection, a WebKit click, AppKit drag, two panel drags, enlargement, restore release to dock and five-window switching with Web Bench. The gesture helper posts directly to the test panel. Free drags use Option and check destination error. A separate release tests the default corner docking. A click that resizes the panel intentionally changes its origin.
- `compare.py` reads each window’s counters, text and received coordinates separately from the tool receipts. `comparison.json` contains the observations, tool times in milliseconds and rejected stale-frame probes. A changed mouse position during a run can also come from the user. Check whether it coincided with any requested point.
- `pointercheck.py` briefly exposes the click-through test pad and measures the separate desktop pointer window and its expiry.
- `webcheck.py` checks JS and AX results, including a Unicode replacement and insertion after a composed character. It can run against a fresh Web Bench before the recording for a cold first observation.
- For manual checks, run `python3 "$bench/interactive.py" "$out"` by itself with the fixtures open. The session lasts up to 80 seconds. Switch by clicking the exposed portion of another preview, hover for controls, or drag the front image. Stop from the panel to finish early.

Close both test applications after testing. The temporary `state.json` contains frontmost process IDs and mouse-position samples. Delete it after evaluation. Keep only the fixture screenshots, measurements and recording intended for comparison. No recording tool is bundled into the production app.

## Local try-out

`python3 -B Acceptance/WindowBench/live_demo.py` opens five temporary demonstration windows for 75 seconds. It uses the installed application and the existing local pairing. Clicking a rear card re-observes the selected demo window and places a virtual pointer on its canvas. The demo fixture saves only the IDs of its own windows in a temporary directory. It skips the desktop sampling and the recording helpers used in the measurements above. The optional `--smoke` switch shortens this run to six seconds.

### Isolated WebKit tabs

Run `/usr/bin/python3 -B Acceptance/WindowBench/tabcheck.py "$out/tabs" 8765` on the installed, paired build with no other live agent session. It uses local pages and the app’s own WebKit tabs. The external Chrome and Edge matrix is separate. It requires a temporary profile and can bring a browser to the front. Never substitute a personal browser profile for the fixture.

### Covered web view on first launch

After building the fixtures above, close any existing test apps. With a free local lease, run `/usr/bin/python3 -B Acceptance/WindowBench/overlap.py "$out" "$out/cold-1"`. Use a new directory for each run. This starts a fresh Web Bench behind a sibling from the same process. The first action must increment exactly one web counter with no Command flag. The sibling must receive no click, stay above the target and the application must stay in the background. The optional `--warm` and `--settled` switches are diagnostic controls only.

### Motion traces

Run `swift test --filter MotionTraceTests`. The replay uses 1,086 time steps at five stack depths. `Motion/trace.tsv` holds group, frame, drag state, programmatic state, time delta in seconds and target x and y in points. Groups 0 through 3 use the irregular timestamps from a recorded switch sequence, groups 4 and 5 use measured drag paths, and 6 through 8 use generated corner moves at 30, 60 and 120 Hz. `Motion/expected.csv` contains group, frame, depth, stiffness, damping, position x/y, velocity x/y, settled state and filtered drag velocity x/y.

The numerical reference was sampled locally on arm64 from the motion functions in the installed desktop host 26.1215.61830 (46709), sky.node SHA-256 `610fd26928007bc18a57efeb94e0fad686b6454acceed68b7af590ab29489f76`. Only numerical fixtures are needed for this test. Matching arithmetic does not establish matching screen pixels, scheduling, animation triggers or all host settings.

### Nonactivating overlay check

Use a fresh directory and run the following pointer-only test. The fixture and the local interactive demo opt into accessory activation at launch, so opening them does not request a foreground application switch. The normal four-window compatibility test keeps its regular activation policy.

```sh
out="$(mktemp -d "$PWD/.build/pointer-check.XXXXXX")"
bash Acceptance/WindowBench/build.sh "$out" --overlay-check
open -gn "$out/Window Bench.app" --args "$out" --four --overlay-check
sleep 1
python3 -B Acceptance/WindowBench/pointercheck.py "$out"
```

Inspect the overlay and preview images separately, verify the target's frontmost PID was absent, and close only this test fixture. The target is exposed briefly and ignores mouse events during that interval.

## Version 0.6 client presence and local plans

Run visual tests in the foreground client terminal. The preview disappears when that app loses focus. The main image opens the associated window, the exposed rear image changes the target, and the zoom test uses the explicit context-menu item. The tests do not move the system pointer.

For an isolated single-call check, start a fresh five-window fixture with the build script above and pass its output directory to `python3 -B Acceptance/WindowBench/directcheck.py`. The script checks invalid plans, duplicate dispatch protection, assertion failures, Unicode field replacement, target changes, and retained sessions. It expects every initial count to be zero.

Use `/usr/bin/python3 -B Acceptance/WindowBench/tabcheck.py OUT 8765 background` when the calling app is in the background. For the foreground test, omit the last argument to capture the floating panel, or use `panel-geometry` to inspect only its presence and dimensions.
