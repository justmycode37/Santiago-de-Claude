#!/bin/bash
# Runs the full iOS test suite on a Mac: string check, SwiftPM logic tests, and Xcode Simulator unit tests.
# Usage: apps/ios/scripts/mac-tests.sh
set -euo pipefail

if [ "$(uname)" != "Darwin" ]; then
  echo "mac-tests.sh requires macOS with Xcode installed." >&2
  exit 1
fi

here="$(cd "$(dirname "$0")/.." && pwd)"
node "$here/scripts/check-strings.mjs"
"$here/scripts/test-logic.sh"

destination="${SANTIAGO_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro}"
xcodebuild \
  -project "$here/Santiago.xcodeproj" \
  -scheme Santiago \
  -destination "$destination" \
  -only-testing:SantiagoTests \
  CODE_SIGNING_ALLOWED=NO \
  test
