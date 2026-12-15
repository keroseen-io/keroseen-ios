#!/bin/bash
# End to end on a simulator: starts scripts/mock-api.py on this Mac, runs the
# example app's UI tests against it (the report flow, the sheet's check and
# "what's sent" pages, the sheet's layout at the largest accessibility text
# size, the floating button's styles and keroseen's own button, and a handled
# error through KeroseenDiagnostics), then checks what the mock received
# (headers, parts, data keys, screen trail; the Help menu's report; the
# handled error's item). Nothing leaves the Mac. It fails if a UI test fails
# or the report or the item isn't as the API expects. With KEROSEEN_REPO (a
# keroseen checkout) it also parses the item with the API's own schema
# (scripts/check-diagnostics-contract.sh).
#
#   scripts/e2e.sh                         # iPhone 17 simulator
#   DESTINATION='platform=iOS Simulator,name=iPhone 16e' scripts/e2e.sh
#   OLDER_API=1 scripts/e2e.sh             # an API from before device_profile (no accepts)
#   DERIVED_DATA=/tmp/dd scripts/e2e.sh    # build there, not in Xcode's DerivedData
#   RESULT_BUNDLE=ui.xcresult scripts/e2e.sh   # with code coverage, for scripts/coverage.py
#   PORT=8820 scripts/e2e.sh               # the mock on another port (default 8799)
set -euo pipefail
cd "$(dirname "$0")/.."
# The Xcode xcode-select picked, as xcodebuild elsewhere uses (CI picks the
# newest); /Applications/Xcode.app if that's only the command line tools.
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p | grep -v CommandLineTools || echo /Applications/Xcode.app/Contents/Developer)}"
PORT="${PORT:-8799}"
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
WORK="$(mktemp -d)"
OUT="$WORK/reports"
DIAGNOSTICS="$WORK/diagnostics"
# A key of its own each run, so the app never starts from settings an earlier
# run cached (they're kept for an hour, per API and key).
KEY="kp_e2e_$(date +%s)"
BUNDLE="${RESULT_BUNDLE:-$WORK/e2e.xcresult}"
COVERAGE=()
if [ -n "${RESULT_BUNDLE:-}" ]; then
  rm -rf "$RESULT_BUNDLE"
  COVERAGE=(-enableCodeCoverage YES)
fi

MOCK_FLAGS=(--network-bodies --key "$KEY" --diagnostics handled_errors --diagnostics-out "$DIAGNOSTICS")
[ -n "${OLDER_API:-}" ] && MOCK_FLAGS+=(--no-accepts)
python3 scripts/mock-api.py --port "$PORT" --out "$OUT" "${MOCK_FLAGS[@]}" 2>"$WORK/mock.log" &
MOCK=$!
# With a simulator's id, the example app's microphone is turned off for the
# UI test of that state, and put back to "ask" afterwards.
SIM_ID=""
MIC_DENIED=""
if [[ "$DESTINATION" == id=* ]]; then
  SIM_ID="${DESTINATION#id=}"
  # simctl privacy needs the simulator running (CI's may not be yet).
  xcrun simctl boot "$SIM_ID" 2>/dev/null || true
  xcrun simctl bootstatus "$SIM_ID" -b >/dev/null 2>&1 || true
  if xcrun simctl privacy "$SIM_ID" revoke microphone io.keroseen.example 2>"$WORK/privacy.log"; then
    MIC_DENIED=1
  else
    # Otherwise the microphone-off test skips itself and the run looks green without it.
    echo "e2e: couldn't turn the example app's microphone off on $SIM_ID: $(cat "$WORK/privacy.log")" >&2
    kill $MOCK 2>/dev/null || true
    exit 1
  fi
fi
finish() {
  kill $MOCK 2>/dev/null || true
  if [ -n "$MIC_DENIED" ]; then xcrun simctl privacy "$SIM_ID" reset microphone io.keroseen.example 2>/dev/null || true; fi
}
trap finish EXIT
sleep 1

set +e
TEST_RUNNER_KEROSEEN_E2E_API="http://127.0.0.1:$PORT" TEST_RUNNER_KEROSEEN_E2E_KEY="$KEY" TEST_RUNNER_KEROSEEN_E2E_MIC_DENIED="$MIC_DENIED" xcodebuild test \
  -project Example/KeroseenExample.xcodeproj -scheme KeroseenUITests \
  -destination "$DESTINATION" -only-testing:KeroseenUITests/ReportFlowUITests -only-testing:KeroseenUITests/SheetUITests \
  -only-testing:KeroseenUITests/SheetLayoutUITests -only-testing:KeroseenUITests/ButtonStylesUITests \
  -only-testing:KeroseenUITests/DiagnosticsUITests \
  ${DERIVED_DATA:+-derivedDataPath "$DERIVED_DATA"} ${COVERAGE[@]+"${COVERAGE[@]}"} \
  -resultBundlePath "$BUNDLE" > "$WORK/xcodebuild.log" 2>&1
STATUS=$?
set -e
grep -E "Test Case|error:|Executed|TEST (SUCCEEDED|FAILED)" "$WORK/xcodebuild.log" || true

python3 - "$OUT" "${OLDER_API:-}" "$DIAGNOSTICS" <<'PY'
import json, os, re, sys
out, older_api, diagnostics = sys.argv[1], bool(sys.argv[2]), sys.argv[3]
reports = [d for d in os.listdir(out)] if os.path.isdir(out) else []
def comment(r):
    return json.load(open(os.path.join(out, r, "data.json"))).get("comment", "")
flow = [r for r in reports if comment(r).startswith("The Pay button stays grey")]
menu = [r for r in reports if comment(r).startswith("Opened from the Help menu")]
assert len(flow) == 1 and len(menu) == 1 and len(reports) == 2, f"expected the flow's report and the Help menu's, got {[comment(r) for r in reports]}"
# Opened from keroseen's item in the app's Help menu: the tap on it isn't the app's.
steps = [s["description"] for s in json.load(open(os.path.join(out, menu[0], "data.json"))).get("screen_trail", [])]
assert not any("Report a problem" in s for s in steps), f"the tap on keroseen's own item was recorded: {steps}"
reports = flow
folder = os.path.join(out, reports[0])
check = json.load(open(os.path.join(folder, "check.json")))
data = json.load(open(os.path.join(folder, "data.json")))
names = [p["name"] for p in check["parts"]]
assert names[:3] == ["data", "screenshot", "video"], names
assert data.get("recording_seconds", 0) >= 1, data.get("recording_seconds")
# A native app: the SDK's header alone, no binding after it, and no framework.
assert re.fullmatch(r"ios/\d+\.\d+\.\d+", check["headers"]["X-Keroseen-SDK"]), check["headers"]
assert "framework" not in data["app_context"], "a native app sends no framework"
assert check["headers"]["Idempotency-Key"] == reports[0]
assert data["screen_name"] == "Checkout › Payment", data["screen_name"]
assert data["comment"].startswith("The Pay button stays grey"), data["comment"]
assert data["app_context"]["bundle_id"] == "io.keroseen.example"
assert data["app_context"]["disk_free_mb"] is None, "free storage was left off"
profile = data["app_context"].get("device_profile")
if older_api:
    assert profile is None, "an API without accepts gets no device_profile"
else:
    assert profile and all("thermal_level" in s for s in profile), f"the config accepts device_profile, so it goes: {profile}"
trail = [s["description"] for s in data.get("screen_trail", [])]
assert "Opened Checkout › Payment" in trail, trail
assert any(s.startswith("Tapped") for s in trail), trail
calls = data.get("network_log", [])
sign_in = [c for c in calls if c["url"].endswith("/api/example/sign-in")]
assert sign_in, [c["url"] for c in calls]
assert sign_in[0]["status"] == 401 and sign_in[0]["method"] == "POST", sign_in[0]
body = sign_in[0].get("request_body") or ""
assert "[redacted]" in body and "hunter2" not in body and "ana@example.com" in body, body
assert "Wrong email or password" in (sign_in[0].get("response_body") or ""), sign_in[0]
assert all("?" not in c["url"] for c in calls), "no query strings"
logs = [l["message"] for l in data.get("app_logs", [])]
assert "Payment opened with a saved card" in logs, logs
print("e2e: the mock API received a valid report:")
print("  parts:", ", ".join(f'{p["name"]} ({p["bytes"]} bytes)' for p in check["parts"]))
print("  screen:", data["screen_name"], "| trail:", len(trail), "steps | calls:", len(calls), "| logs:", len(logs), "lines",
      "| device profile:", f"{len(profile)} readings" if profile else "none (older API)")
print("  sign-in call body as sent:", body)
print("  saved in", folder)

# The handled error (DiagnosticsUITests): one item, as the API's schema takes it.
taken = sorted(f for f in os.listdir(diagnostics) if not f.endswith(".check.json")) if os.path.isdir(diagnostics) else []
assert len(taken) == 1, f"expected one diagnostic item, got {taken}"
item = json.load(open(os.path.join(diagnostics, taken[0])))
item_check = json.load(open(os.path.join(diagnostics, taken[0].replace(".json", ".check.json"))))
assert item["kind"] == "handled", item["kind"]
assert item_check["headers"]["X-Keroseen-SDK"] == check["headers"]["X-Keroseen-SDK"], "the library sends core's SDK header"
assert item_check["headers"]["X-Keroseen-Bundle-Id"] == "io.keroseen.example"
error = item["error"]
assert error == {"domain": "KeroseenExample.CheckoutError", "code": 0, "context": "Checkout",
                 "description": "The card was declined. Receipt to [redacted:email]"}, error
assert item["screen"] == "Home", item.get("screen")
assert item["app_context"]["channel"] == "debug" and "locale" not in item["app_context"], item["app_context"]
assert any(n.startswith("KeroseenExample") for n in item["app_images"]), item["app_images"]
frames = item["threads"][0]["frames"]
assert item["threads"][0]["attributed"] and item["images"][frames[0]["image"]] in item["app_images"], "the first frame is the app's call"
print("e2e: the mock API took a valid handled error:", error["domain"], error["code"], "on", item["screen"], "|", len(frames), "frames in",
      len(item["images"]), "binaries | app's:", ", ".join(item["app_images"]))
PY
if [ -n "${KEROSEEN_REPO:-}" ]; then
  scripts/check-diagnostics-contract.sh "$DIAGNOSTICS"/*[0-9a-f].json
fi
echo "Result bundle (with screenshots): $BUNDLE"
if [ "$STATUS" -ne 0 ]; then
  echo "e2e: a UI test failed (xcodebuild exited $STATUS); the log is $WORK/xcodebuild.log" >&2
  exit "$STATUS"
fi
