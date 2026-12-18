#!/bin/bash
# Installs the simulator build, launches it with -ATHARVSelfTest and waits for the JSON report.
# Usage: scripts/run_simulator_selftest.sh <path-to-ATHARVCode.app> <report-output-dir> [timeout-seconds]
set -uo pipefail
APP="$1"; OUT="$2"; TIMEOUT="${3:-1500}"
BUNDLE=com.atharv.atharvcode
mkdir -p "$OUT"

UDID=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
data = json.load(sys.stdin)["devices"]
best = None
for runtime, devices in sorted(data.items(), reverse=True):
    if "iOS" not in runtime: continue
    for d in devices:
        if d.get("isAvailable") and "iPad" in d["name"]:
            best = best or d["udid"]
if not best:
    for runtime, devices in sorted(data.items(), reverse=True):
        if "iOS" not in runtime: continue
        for d in devices:
            if d.get("isAvailable"): best = best or d["udid"]
print(best or "")')
[ -n "$UDID" ] || { echo "no available iOS simulator"; exit 2; }
echo "Using simulator $UDID"; xcrun simctl list devices | grep "$UDID" || true
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || true
xcrun simctl install "$UDID" "$APP" || { echo "install failed"; exit 2; }
xcrun simctl launch "$UDID" "$BUNDLE" -ATHARVSelfTest 1
DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
REPORT="$DATA/Documents/ATHARV-selftest.json"
PROGRESS="$DATA/Documents/ATHARV-selftest-progress.txt"
START=$(date +%s); LAST=""
while true; do
  [ -f "$PROGRESS" ] && { CUR=$(tail -n1 "$PROGRESS"); [ "$CUR" != "$LAST" ] && { echo "[$(( $(date +%s) - START ))s] $CUR"; LAST="$CUR"; }; }
  [ -f "$REPORT" ] && break
  if [ $(( $(date +%s) - START )) -gt "$TIMEOUT" ]; then echo "TIMEOUT after ${TIMEOUT}s"; break; fi
  # the app exits when finished or if it crashed
  if ! xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | grep -q "UIKitApplication:$BUNDLE"; then
    sleep 3; [ -f "$REPORT" ] && break
    echo "app is no longer running (crash?)"; break
  fi
  sleep 5
done
[ -f "$PROGRESS" ] && cp "$PROGRESS" "$OUT/"
xcrun simctl spawn "$UDID" log show --last 20m --predicate "process == \"ATHARVCode\"" --style compact > "$OUT/app-log.txt" 2>/dev/null || true
cp -R "$HOME/Library/Logs/DiagnosticReports" "$OUT/crash-reports" 2>/dev/null || true
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
if [ ! -f "$REPORT" ]; then echo "NO REPORT PRODUCED: self-test did not complete"; exit 1; fi
cp "$REPORT" "$OUT/"
python3 - "$REPORT" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
print("Device: %s iOS %s | Python: %s | toolchain bundled: %s" % (r["device"], r["systemVersion"], r["pythonVersion"].split()[0] if r["pythonVersion"] else "?", r["toolchainBundled"]))
for t in r["results"]:
    print("%-5s %-20s %6.1fs" % ("PASS" if t["passed"] else "FAIL", t["name"], t["seconds"]))
    if not t["passed"]: print("      " + t["detail"].replace("\n", "\n      "))
print("SELF-TEST: %d passed, %d failed" % (r["passed"], r["failed"]))
sys.exit(1 if r["failed"] else 0)
PY
