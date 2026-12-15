#!/bin/bash
# The wire format against the API's own schema: parses KeroseenDiagnostics'
# golden copies (Tests/KeroseenDiagnosticsTests/Fixtures, which WireTests holds
# the SDK's bytes to) and any items given (what scripts/e2e.sh's mock took)
# with keroseen's zod schemas, AppDiagnosticItem and AppDiagnosticsInput
# (packages/api/src/contracts/diagnostics.ts). The diagnostics route isn't in
# the API's exported JSON Schema (packages/api/schema/app-sdk.schema.json) yet,
# so this reads the source: it needs a keroseen checkout with its packages
# installed and @keroseen/shared built.
#
#   KEROSEEN_REPO=~/projects/keroseen scripts/check-diagnostics-contract.sh
#   KEROSEEN_REPO=~/projects/keroseen scripts/check-diagnostics-contract.sh /tmp/mock-diagnostics/*.json
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="$(cd "${KEROSEEN_REPO:-../keroseen}" 2>/dev/null && pwd || true)"
TSX="$REPO/packages/api/node_modules/.bin/tsx"
if [ -z "$REPO" ] || [ ! -x "$TSX" ]; then
  echo "check-diagnostics-contract: needs the keroseen repo with its packages installed; set KEROSEEN_REPO" >&2
  exit 2
fi
export PATH="/opt/homebrew/bin:$PATH"
FILES=(Tests/KeroseenDiagnosticsTests/Fixtures/*.json "$@")
"$TSX" scripts/diagnostics-contract.mts "$REPO" "${FILES[@]}"
