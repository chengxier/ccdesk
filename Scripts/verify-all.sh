#!/bin/bash
# One-command release verification for Computer Use.app.
#
# Runs every scripted check against the installed app and prints a summary.
# Requires: the app running (MCP ready), Safari with the fixture window, and the
# agent bearer token. The token is read from ~/.hermes/config.yaml by default;
# override with COMPUTER_USE_MCP_TOKEN.
#
#   bash Scripts/verify-all.sh                    # -> Acceptance/runs/<run-id>/verify
#   bash Scripts/verify-all.sh --long             # adds the 90 s lease takeover case
#   bash Scripts/verify-all.sh --out /tmp/run-42  # explicit output directory
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$(cd "$HERE/.." && pwd)"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$PROJECT/Acceptance/runs/$RUN_ID/verify"
LONG=0
while [ $# -gt 0 ]; do
  case "$1" in
    --long) LONG=1 ;;
    --out) shift; OUT="${1:?--out needs a directory}" ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ -z "${COMPUTER_USE_MCP_TOKEN:-}" ]; then
  COMPUTER_USE_MCP_TOKEN=$(grep -A3 'computer_use:' ~/.hermes/config.yaml 2>/dev/null \
    | grep Authorization | head -1 | sed 's/.*Bearer //;s/"//')
fi
if [ -z "${COMPUTER_USE_MCP_TOKEN:-}" ]; then
  echo "No bearer token: set COMPUTER_USE_MCP_TOKEN or configure ~/.hermes/config.yaml" >&2
  exit 2
fi
export COMPUTER_USE_MCP_TOKEN

mkdir -p "$OUT"
if [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then
  echo "refusing to overwrite existing results in $OUT (pass a fresh --out)" >&2
  exit 2
fi
echo "run id: $RUN_ID"
echo "out:    $OUT"
RESULTS=()
FAILED=0

run() {
  local name="$1"; shift
  printf '%-24s ' "$name"
  if "$@" > "$OUT/$name.log" 2>&1; then
    printf 'PASS\n'
    RESULTS+=("{\"check\":\"$name\",\"ok\":true}")
  else
    printf 'FAIL  (see %s)\n' "$OUT/$name.log"
    RESULTS+=("{\"check\":\"$name\",\"ok\":false}")
    FAILED=$((FAILED + 1))
  fi
}

echo "Computer Use — verification battery"
echo "app: $(pgrep -f 'Computer Use.app/Contents/MacOS/AgentCUAApp' >/dev/null && echo running || echo NOT RUNNING)"
echo

run fixture-suite      python3 "$HERE/fixture-suite.py" --rounds 3 --write "$OUT/fixture-suite.json"
run precision-test     python3 "$HERE/precision-test.py" --clicks 10 --write "$OUT/precision.json"
run recovery-matrix    python3 "$HERE/recovery-matrix.py" --takeover-wait 0 --write "$OUT/recovery.json"
run modes-test         python3 "$HERE/modes-test.py" --write "$OUT/modes.json"
run tool-probe         python3 "$HERE/tool-probe.py" --write "$OUT/tool-probe.json"
run preview-soak       python3 "$HERE/preview-soak.py" --seconds 20 --write "$OUT/soak.json"
run session-churn      python3 "$HERE/session-churn.py" --cycles 8 --write "$OUT/churn.json"
run large-window-test  python3 "$HERE/large-window-test.py" --write "$OUT/large-window.json"

if [ "$LONG" = "1" ]; then
  run lease-takeover   python3 "$HERE/recovery-matrix.py" --takeover-wait 95 --write "$OUT/recovery-long.json"
fi

python3 - "$OUT/summary.json" "${RESULTS[@]}" <<'PY'
import json, sys, time
path, *items = sys.argv[1:]
results = [json.loads(item) for item in items]
summary = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "results": results,
           "all_passed": all(r["ok"] for r in results)}
with open(path, "w") as handle:
    json.dump(summary, handle, ensure_ascii=False, indent=2)
print(f"\nsummary written to {path}")
PY

echo
if [ "$FAILED" -eq 0 ]; then
  echo "ALL CHECKS PASSED"
  exit 0
fi
echo "$FAILED CHECK(S) FAILED"
exit 1
