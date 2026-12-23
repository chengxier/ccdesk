#!/bin/bash
# Independent acceptance entry point: one run directory, one pass/fail line.
#
#   bash Scripts/acceptance.sh                 # picks the first on-screen window
#   bash Scripts/acceptance.sh --window-id 1234
#
# Runs the checks that work without the Safari fixture. The fixture battery
# (Scripts/verify-all.sh) needs a Safari window and is listed as skipped here
# instead of silently passing.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$(cd "$HERE/.." && pwd)"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="$PROJECT/Acceptance/runs/$RUN_ID"
WINDOW_ID=""

while [ $# -gt 0 ]; do
  case "$1" in
    --window-id) shift; WINDOW_ID="${1:?--window-id needs a value}" ;;
    --out) shift; OUT="${1:?--out needs a directory}" ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

mkdir -p "$OUT"
[ -n "$(ls -A "$OUT" 2>/dev/null)" ] && { echo "refusing to write into non-empty $OUT" >&2; exit 2; }

RESULTS=()
FAILED=0
run() {
  local name="$1"; shift
  printf '%-26s ' "$name"
  if "$@" > "$OUT/$name.log" 2>&1; then
    printf 'PASS\n'; RESULTS+=("{\"check\":\"$name\",\"ok\":true}")
  else
    printf 'FAIL (see %s)\n' "$OUT/$name.log"
    RESULTS+=("{\"check\":\"$name\",\"ok\":false}"); FAILED=$((FAILED + 1))
  fi
}

echo "Computer Use — acceptance  (run $RUN_ID)"
python3 "$HERE/baseline.py" --run-id "$(basename "$OUT")" > "$OUT/baseline.log" 2>&1 \
  && echo "baseline                   PASS" || { echo "baseline                   FAIL"; FAILED=$((FAILED + 1)); }

run probe-schema python3 "$HERE/probe-app.py" schema

if [ -z "$WINDOW_ID" ]; then
  WINDOW_ID=$(python3 "$HERE/probe-app.py" pick-window 2>/dev/null | tail -1)
fi
if [ -n "$WINDOW_ID" ]; then
  run probe-health python3 "$HERE/probe-app.py" health --window-id "$WINDOW_ID"
  run pointer-routing python3 "$HERE/verify-pointer-routing.py" --app 计算器 --button 7 \
      --write "$OUT/pointer-routing.json"
else
  echo "probe-health / pointer-routing  SKIP (no on-screen window id)"
fi

python3 - "$OUT/summary.json" "${RESULTS[@]}" <<'PY'
import json, sys, time
path, *items = sys.argv[1:]
results = [json.loads(i) for i in items]
summary = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "window_id": None,
           "results": results, "all_passed": all(r["ok"] for r in results),
           "skipped": ["verify-all.sh (needs Safari fixture window)"]}
json.dump(summary, open(path, "w"), ensure_ascii=False, indent=2)
print(f"\nsummary: {path}")
PY

[ "$FAILED" -eq 0 ] && { echo "ACCEPTANCE PASSED"; exit 0; }
echo "$FAILED CHECK(S) FAILED"; exit 1
