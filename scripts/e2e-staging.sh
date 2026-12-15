#!/bin/bash
# One real report from a simulator to a real keroseen project. It appears on
# that project's board, and sends whatever that project's notifications send.
# The project key is the app's public token, passed in rather than kept here.
#
#   KEROSEEN_KEY=... BUNDLE_ID=com.example.app scripts/e2e-staging.sh
#   KEROSEEN_API=https://staging-api.keroseen.io (the default)
set -euo pipefail
cd "$(dirname "$0")/.."
# The Xcode xcode-select picked, as xcodebuild elsewhere uses (CI picks the
# newest); /Applications/Xcode.app if that's only the command line tools.
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p | grep -v CommandLineTools || echo /Applications/Xcode.app/Contents/Developer)}"
: "${KEROSEEN_KEY:?the project key}"
: "${BUNDLE_ID:?a bundle ID the project allows}"
API="${KEROSEEN_API:-https://staging-api.keroseen.io}"
DESTINATION="${DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
RUN="sdk-e2e-$(date +%Y%m%d-%H%M%S)"

echo "Run: $RUN"
TEST_RUNNER_KEROSEEN_E2E_STAGING_API="$API" \
TEST_RUNNER_KEROSEEN_E2E_STAGING_KEY="$KEROSEEN_KEY" \
TEST_RUNNER_KEROSEEN_E2E_RUN="$RUN" \
xcodebuild test \
  -project Example/KeroseenExample.xcodeproj -scheme KeroseenUITests \
  -destination "$DESTINATION" -only-testing:KeroseenUITests/StagingReportUITests \
  "PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID" 2>&1 | grep -E "Test Case|error:|TEST (SUCCEEDED|FAILED)"
echo "Look for $RUN on the project's board."
