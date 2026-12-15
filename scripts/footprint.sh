#!/bin/bash
# What keroseen adds to an app: archives three otherwise identical apps for a
# device (arm64, Release, unsigned), without the SDK, with it, and with it
# and KeroseenDiagnostics, and compares them: core against the first, the
# library against the second. With --launch it also times the example app's launch with
# and without Keroseen.start() on a simulator (XCTApplicationLaunchMetric).
#
#   scripts/footprint.sh            # sizes
#   scripts/footprint.sh --launch   # sizes and launch time
#   scripts/footprint.sh --json     # sizes as JSON, for a CI gate
#
# It fails (exit 1) when keroseen adds more than the budget: 1120 KB to the
# app binary or 460 KB to the download, as CI's Xcode measures them (the
# zipped size moves by a KB or so with any change). Raise a budget only with
# a reason in the CHANGELOG, which says why each one was raised.
# KeroseenDiagnostics has budgets of its own, for what it adds to an app that
# already has core: 110 KB of binary (the plan's, docs/crash-reports.md § 6 in
# the keroseen repo) and 57 KB of download (40, the plan's, then 55 for
# MetricKit's crash and hang reports, then 57 for the guard against its
# serializer: CHANGELOG). An app with core alone
# must not link MetricKit, or anything the library brings.
# With --launch it also fails when the example app launches more than 300 ms
# slower with Keroseen.start() than without (a Simulator is noisy, so the
# budget only catches real regressions: start() doing work at launch).
#
# "Install" is the unpacked .app; "download" is the .app zipped at maximum
# compression, the usual stand-in for the App Store's compressed download
# when no signed App Thinning report is available. Both are for one
# architecture (arm64), as App Thinning delivers.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
# The Xcode xcode-select picked, as xcodebuild elsewhere uses (CI picks the
# newest); /Applications/Xcode.app if that's only the command line tools.
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p | grep -v CommandLineTools || echo /Applications/Xcode.app/Contents/Developer)}"
export PATH="/opt/homebrew/bin:$PATH"
WORK="$ROOT/scripts/.footprint"
BUDGET_BINARY_KB=1120    # added to the app binary (it grows in 16 KB pages, so it jumps; 1024, 1100, 1120 for the floating button: CHANGELOG)
BUDGET_DOWNLOAD_KB=460   # added to the zipped .app, rounded to whole KB (440, 450 for the bindings' hooks, 460 for the floating button: CHANGELOG)
DIAG_BUDGET_BINARY_KB=110   # KeroseenDiagnostics, over core (docs/crash-reports.md § 6); as CI's Xcode reads it: 26.3 reads a 16 KB page more since the bindings' network calls (FOOTPRINT.md)
DIAG_BUDGET_DOWNLOAD_KB=57  # 40, the plan's; 55 for MetricKit's crash and hang reports (51.8 KB); 57 for the guard against its serializer (measured 56.3 KB with Xcode 26.3: CHANGELOG)
BUDGET_LAUNCH_MS=300     # slower launch with Keroseen.start() than without (5 launches on a shared CI simulator vary by ~100 ms; start()'s own cost is held to 50 ms by a hosted test)
LAUNCH=false
JSON=false
for arg in "$@"; do
  case "$arg" in
    --launch) LAUNCH=true ;;
    --json) JSON=true ;;
  esac
done
mkdir -p "$WORK"

(cd scripts/footprint && xcodegen generate --quiet)

archive() {
  local scheme="$1"
  xcodebuild archive -project scripts/footprint/Footprint.xcodeproj -scheme "$scheme" -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$WORK/$scheme.xcarchive" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ARCHS=arm64 > "$WORK/$scheme.log" 2>&1 \
    || { echo "archive of $scheme failed; see $WORK/$scheme.log" >&2; exit 1; }
}

measure() {
  local scheme="$1"
  local app="$WORK/$scheme.xcarchive/Products/Applications/$scheme.app"
  local install=$(du -sk "$app" | cut -f1)
  local binary=$(stat -f%z "$app/$scheme")
  rm -f "$WORK/$scheme.zip"
  (cd "$(dirname "$app")" && zip -qr -9 "$WORK/$scheme.zip" "$scheme.app")
  local download=$(stat -f%z "$WORK/$scheme.zip")
  echo "$install $binary $download"
}

archive Baseline
archive WithKeroseen
archive WithDiagnostics
read -r B_INSTALL B_BINARY B_DOWNLOAD <<< "$(measure Baseline)"
read -r K_INSTALL K_BINARY K_DOWNLOAD <<< "$(measure WithKeroseen)"
read -r D_INSTALL D_BINARY D_DOWNLOAD <<< "$(measure WithDiagnostics)"
XCODE=$(xcodebuild -version | sed -n 1p)

if $JSON; then
  cat <<EOF
{"xcode": "$XCODE", "arch": "arm64",
 "binary_bytes": {"baseline": $B_BINARY, "with_keroseen": $K_BINARY, "added": $((K_BINARY - B_BINARY))},
 "install_kb": {"baseline": $B_INSTALL, "with_keroseen": $K_INSTALL, "added": $((K_INSTALL - B_INSTALL))},
 "download_bytes": {"baseline": $B_DOWNLOAD, "with_keroseen": $K_DOWNLOAD, "added": $((K_DOWNLOAD - B_DOWNLOAD))},
 "diagnostics": {"binary_bytes": {"with_diagnostics": $D_BINARY, "added": $((D_BINARY - K_BINARY))},
                 "install_kb": {"with_diagnostics": $D_INSTALL, "added": $((D_INSTALL - K_INSTALL))},
                 "download_bytes": {"with_diagnostics": $D_DOWNLOAD, "added": $((D_DOWNLOAD - K_DOWNLOAD))}}}
EOF
else
  kb() { awk "BEGIN { printf \"%.1f KB\", $1 / 1024 }"; }
  echo "keroseen footprint ($XCODE, Release, arm64)"
  printf "  %-26s %12s %14s %10s\n" "" "without" "with keroseen" "added"
  printf "  %-26s %12s %14s %10s\n" "App binary" "$(kb $B_BINARY)" "$(kb $K_BINARY)" "$(kb $((K_BINARY - B_BINARY)))"
  printf "  %-26s %12s %14s %10s\n" "Install (.app on disk)" "${B_INSTALL} KB" "${K_INSTALL} KB" "$((K_INSTALL - B_INSTALL)) KB"
  printf "  %-26s %12s %14s %10s\n" "Download (zipped .app)" "$(kb $B_DOWNLOAD)" "$(kb $K_DOWNLOAD)" "$(kb $((K_DOWNLOAD - B_DOWNLOAD)))"
  echo "KeroseenDiagnostics, over core"
  printf "  %-26s %12s %14s %10s\n" "" "core" "with library" "added"
  printf "  %-26s %12s %14s %10s\n" "App binary" "$(kb $K_BINARY)" "$(kb $D_BINARY)" "$(kb $((D_BINARY - K_BINARY)))"
  printf "  %-26s %12s %14s %10s\n" "Install (.app on disk)" "${K_INSTALL} KB" "${D_INSTALL} KB" "$((D_INSTALL - K_INSTALL)) KB"
  printf "  %-26s %12s %14s %10s\n" "Download (zipped .app)" "$(kb $K_DOWNLOAD)" "$(kb $D_DOWNLOAD)" "$(kb $((D_DOWNLOAD - K_DOWNLOAD)))"
fi

# Budgets (whole KB, rounded).
ADDED_BINARY_KB=$(( (K_BINARY - B_BINARY + 512) / 1024 ))
ADDED_DOWNLOAD_KB=$(( (K_DOWNLOAD - B_DOWNLOAD + 512) / 1024 ))
OVER=false
if [ "$ADDED_BINARY_KB" -gt "$BUDGET_BINARY_KB" ]; then
  echo "Over budget: keroseen adds ${ADDED_BINARY_KB} KB to the binary (budget ${BUDGET_BINARY_KB} KB)" >&2; OVER=true
fi
if [ "$ADDED_DOWNLOAD_KB" -gt "$BUDGET_DOWNLOAD_KB" ]; then
  echo "Over budget: keroseen adds ${ADDED_DOWNLOAD_KB} KB to the download (budget ${BUDGET_DOWNLOAD_KB} KB)" >&2; OVER=true
fi
$JSON || echo "  Budget: ${ADDED_BINARY_KB} of ${BUDGET_BINARY_KB} KB binary, ${ADDED_DOWNLOAD_KB} of ${BUDGET_DOWNLOAD_KB} KB download"
DIAG_BINARY_KB=$(( (D_BINARY - K_BINARY + 512) / 1024 ))
DIAG_DOWNLOAD_KB=$(( (D_DOWNLOAD - K_DOWNLOAD + 512) / 1024 ))
if [ "$DIAG_BINARY_KB" -gt "$DIAG_BUDGET_BINARY_KB" ]; then
  echo "Over budget: KeroseenDiagnostics adds ${DIAG_BINARY_KB} KB to the binary (budget ${DIAG_BUDGET_BINARY_KB} KB)" >&2; OVER=true
fi
if [ "$DIAG_DOWNLOAD_KB" -gt "$DIAG_BUDGET_DOWNLOAD_KB" ]; then
  echo "Over budget: KeroseenDiagnostics adds ${DIAG_DOWNLOAD_KB} KB to the download (budget ${DIAG_BUDGET_DOWNLOAD_KB} KB)" >&2; OVER=true
fi
$JSON || echo "  KeroseenDiagnostics budget: ${DIAG_BINARY_KB} of ${DIAG_BUDGET_BINARY_KB} KB binary, ${DIAG_DOWNLOAD_KB} of ${DIAG_BUDGET_DOWNLOAD_KB} KB download"
# An app with core alone links nothing the library brings (MetricKit, from step 7).
if otool -L "$WORK/WithKeroseen.xcarchive/Products/Applications/WithKeroseen.app/WithKeroseen" | grep -q MetricKit; then
  echo "An app with core alone links MetricKit" >&2; OVER=true
fi

if $LAUNCH; then
  DESTINATION="${DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
  rm -rf "$WORK/launch.xcresult"
  TEST_RUNNER_KEROSEEN_MEASURE_LAUNCH=1 xcodebuild test -project Example/KeroseenExample.xcodeproj -scheme KeroseenUITests \
    -destination "$DESTINATION" -only-testing:KeroseenUITests/LaunchTimeUITests -resultBundlePath "$WORK/launch.xcresult" \
    > "$WORK/launch.log" 2>&1 || { echo "launch test failed; see $WORK/launch.log" >&2; exit 1; }
  echo "Launch time, example app on the Simulator (5 launches each; a Simulator is not a device):"
  grep -E "measured \[Duration \(AppLaunch\)" "$WORK/launch.log" | sed -E 's/.*LaunchTimeUITests (test[A-Za-z]+)\]. measured \[Duration \(AppLaunch\), s\] average: ([0-9.]+), relative standard deviation: ([0-9.]+%).*/  \1: \2 s (RSD \3)/' | tee "$WORK/launch.txt"
  WITH_S=$(sed -nE 's/.*testLaunchWithKeroseen: ([0-9.]+) s.*/\1/p' "$WORK/launch.txt")
  WITHOUT_S=$(sed -nE 's/.*testLaunchWithoutKeroseen: ([0-9.]+) s.*/\1/p' "$WORK/launch.txt")
  if [ -z "$WITH_S" ] || [ -z "$WITHOUT_S" ]; then
    echo "Couldn't read the launch times; see $WORK/launch.log" >&2; OVER=true
  else
    ADDED_MS=$(awk "BEGIN { printf \"%d\", ($WITH_S - $WITHOUT_S) * 1000 }")
    echo "  Budget: ${ADDED_MS} of ${BUDGET_LAUNCH_MS} ms added to launch"
    if [ "$ADDED_MS" -gt "$BUDGET_LAUNCH_MS" ]; then
      echo "Over budget: keroseen adds ${ADDED_MS} ms to launch (budget ${BUDGET_LAUNCH_MS} ms)" >&2; OVER=true
    fi
  fi
fi

$OVER && exit 1
exit 0
