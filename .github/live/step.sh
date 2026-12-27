# The new tests, and those of what was changed.
set +e
cd "$W"; export QUIET=5 TAIL=80
say() { echo "$(date +%H:%M:%S) $*"; }
one() { # name filter
  say "$1 begins"; ios/scripts/test-logic.sh --filter "$2" > "$OUT/$N-$1.txt" 2>&1; local ok=$?
  tail -c 20000 "$OUT/$N-$1.txt" > /tmp/x; mv /tmp/x "$OUT/$N-$1.txt"; say "$1: exit $ok, $(grep -a 'Test run with' "$OUT/$N-$1.txt" | tr '\n' ' ')"
  grep -aE "error:|recorded an issue" "$OUT/$N-$1.txt" | head -20 | cut -c1-400
  grep -aq "Build complete" "${TMPDIR%/}"/santiago-logic-*/test.log || exit 1
}
one new "(LandAroundTests|aStopIsThereWhereverTheMiddleOfItsSquareLies|theEyeIsNotLiftedByCoarseLandBesideThePicture)"
one stations "(StationTests|LandTests|LandCutTests|TunnelTests|WorldBuildingTests|WorldTileTests|WorldFrameTests)"
one load "WorldLoadTests"
