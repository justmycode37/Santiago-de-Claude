#!/bin/bash
# The AR camera's long tests, with the optimiser on (seconds instead of minutes): the display bench (tools/display-bench), which a
# debug build skips, and all 162 signs of tools/scan-ocr-bench, of which a debug build reads every fifth.
exec "$(dirname "$0")/test-logic.sh" -c release -Xswiftc -enable-testing --filter "DisplayBenchTests|ScanSessionTests" "$@"
