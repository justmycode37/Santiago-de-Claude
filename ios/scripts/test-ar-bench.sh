#!/bin/bash
# Replays the display bench (tools/display-bench) through the AR camera's matcher, with the optimiser on: about ten seconds
# instead of seven minutes in a debug build, where the test is skipped.
exec "$(dirname "$0")/test-logic.sh" -c release -Xswiftc -enable-testing --filter DisplayBenchTests "$@"
