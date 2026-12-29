#!/bin/bash
# Runs the unit tests of the app's pure logic (engine client helpers, journey planning, line colours …) on the Mac with
# SwiftPM, for when `xcodebuild test` cannot run (no iOS simulator runtime installed). Only the sources that need no
# UIKit or SwiftUI are compiled: the engine's messages, Kante/, Core/AppPlace.swift, AppText.swift and SettingsStore.swift, and every Model/ folder of a
# feature, the world's Metal and the 3D stations' scene. Only test files that carry the line `// LOGIC_TEST` run here; the others need the rest of the app.
# The rules of the translations (check-strings.mjs) are checked first.
# Usage: apps/ios/scripts/test-logic.sh [--asan] [swift test arguments, e.g. --filter JourneyTests]
set -euo pipefail
asan=0
if [ "${1:-}" = "--asan" ]; then asan=1; shift; fi
here="$(cd "$(dirname "$0")/.." && pwd)"
strings=0; node "$here/scripts/check-strings.mjs" || strings=$?
work="${TMPDIR:-/tmp}/santiago-logic-$(echo "$here" | shasum | cut -c1-8)"
rm -rf "$work/Sources" "$work/Tests"
mkdir -p "$work/Sources/Santiago" "$work/Tests/SantiagoTests"
S="$here/Santiago"
ln -s "$S/Kante" "$work/Sources/Santiago/Kante"
for f in AppPlace AppText SettingsStore; do ln -s "$S/Core/$f.swift" "$work/Sources/Santiago/$f.swift"; done
n=0
for d in "$S"/*/Model "$S"/*/*/Model "$here"/SantiagoShared/Model; do n=$((n+1)); ln -s "$d" "$work/Sources/Santiago/Model$n"; done
# (the world's drawing, but for the one file that knows the map: Metal is on the Mac too)
for f in "$S"/World/*/*.swift; do case "$f" in */Model/*|*/WorldLayer.swift|*/WorldScenes.swift) ;; *) ln -s "$f" "$work/Sources/Santiago/World-$(basename "$f")" ;; esac; done
# (stores that need neither the app's model nor a screen)
for f in Journey/TripAddons Now/SavedCardStore Outdoors/SiteFiles Outdoors/SportRecorder Outdoors/SportStore Outdoors/SportTripPlanner Outdoors/Ski/LiftStates Outdoors/Ski/SkiDayStore Outdoors/Hiking/HikeStore Explore/ExploreStore; do
  ln -s "$S/$f.swift" "$work/Sources/Santiago/$(basename "$f").swift"
done
# (the 3D stations' scene: SceneKit and Core Text only, but for the view it is shown in)
mkdir -p "$work/Sources/Santiago/Scene"
for f in "$S"/Station3D/Scene/*.swift; do case "$f" in *View.swift) ;; *) ln -s "$f" "$work/Sources/Santiago/Scene/$(basename "$f")" ;; esac; done
# (a copy of the resources the logic reads)
mkdir -p "$work/Sources/Santiago/Resources"
for t in "$here"/SantiagoTests/*.swift; do
  if ! grep -q "LOGIC_TEST" "$t"; then continue; fi
  ln -s "$t" "$work/Tests/SantiagoTests/$(basename "$t")"
done
cat > "$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(
  name: "SantiagoLogic",
  platforms: [.macOS(.v15)],
  dependencies: [.package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.0")],
  targets: [
    .target(name: "Santiago", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")], path: "Sources/Santiago", swiftSettings: settings),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], path: "Tests/SantiagoTests", swiftSettings: settings),
  ]
)
PKG
cd "$work"
# The whole output goes to a file; shown are what failed (or, when it did not build, the errors) and both summaries: the
# XCTest one comes long before the end, so a plain `tail` would hide it.
log="$work/test.log"; ok=0
# Those that draw the world or wait for its tiles run after all the others, one by one. They live on the main thread: all at once each of them only waits for the
# others, against its own clock (measured: `bridgesGiveTheirMemoryBack` 173 s among 234 others, 7 s alone), and what is too slow then is no fault of the app.
# (a suite is asked for by its own name too, without a test's after it: skipped there, all of its tests are)
one='(Bridge|Cableway|FlatSight|GroundPages|GroundShelf|Station|Traffic|TrafficModels|Tunnel|VehicleRoster|World(Ahead|Behind|Door|Line|Load|Names|Render|Rest|Tile))Tests(/|$)'
# (xctests <lines of the log to leave out>: a run in which nothing matches says no number, and the one before it must not count again)
xctests() { tail -n +$(($1 + 1)) "$log" | grep -aEo "Executed [0-9]+ tests?" | tail -1 | grep -Eo "[0-9]+" || echo 0; }
# A test that never ends is named, and the run goes on without it: once nothing has been heard for QUIET minutes while tests run (the longest one takes 3), those that began and did not end.
# And how much memory the tests take at most, looked at every 3 s, with those that were running then.
# (`swift test` keeps what the tests say to itself for a while: what they write into `events` themselves is there at once. That lies beside the folder: whoever has the folder's name in the command is ended, and `swift test` has to say the rest.)
running() { # events or log
  perl -ne 's{\\/}{/}g; if (/"kind":"(test\w+)"/ && $1 =~ /^test(Started|Ended|Skipped)$/) { my $k = $1; next unless m{"testID":"(?:[^"]*/)?([^"/]+)/[^"/]+\.swift:\d+:\d+"}; $k eq "Started" ? $on{$1} = 1 : delete $on{$1}; next }
    next if /^\W*Test (run|case passing) /; if (/^\W*Test (?:Case )?(.+?) started\.?$/) { $on{$1} = 1 } elsif (/^\W*Test (?:Case )?(.+?)(?: with \d+ test cases?)? (?:passed|failed|skipped)\b/) { delete $on{$1} }
    END { print "$_\n" for sort keys %on }' "$1" 2>/dev/null
}
watched() { # swift test …
  local ok=0 eye most=0 now last events="$work.events"
  rm -f "$work/most" "$work/stuck" "$events"
  while sleep 3; do
    grep -aq "Build complete" "$log" || continue
    now=$(ps -axo rss=,command= | awk -v w="$(basename "$work")/" 'index($0, w) && !/awk -v w=/ && $1 > m { m = $1 } END { print int(m / 1024) }')
    if [ "$now" -gt $((most + most / 20)) ]; then most=$now; echo "MEMORY at most $now MB, with $(running "$events" | paste -sd, - | cut -c1-600)" > "$work/most"; fi
    last=$(stat -f %m "$log" "$events" 2>/dev/null | sort -n | tail -1)
    [ $(($(date +%s) - last)) -ge $((${QUIET:-10} * 60)) ] || continue
    touch "$work/stuck"; pkill -f "$(basename "$work")/"; break
  done & eye=$!
  swift test --event-stream-version 0 --event-stream-output-path "$events" "$@" || ok=$?
  kill $eye 2>/dev/null; wait $eye 2>/dev/null
  if [ -f "$work/stuck" ]; then ok=1; { running "$log"; running "$events"; } | sort -u | sed 's/^/error: it began and did not end: /'; fi
  cat "$work/most" 2>/dev/null
  rm -f "$events"
  return $ok
}
both() {
  local ok=0 ran all which first extra=()
  if [ "${asan:-0}" = 1 ]; then
    extra=(--sanitize=address --scratch-path "$work/.build-asan")
  fi
  watched ${extra[@]+"${extra[@]}"} "$@" --skip "$one" || ok=$?
  # (it did not build: there is nothing new to run)
  [ $ok = 0 ] || grep -aq "Build complete" "$log" || return $ok
  ran=$(xctests 0); first=$(wc -l < "$log")
  watched --skip-build --no-parallel ${extra[@]+"${extra[@]}"} "$@" --skip "^(?!.*$one)" || ok=$?
  # None may be left out by both.
  case $# in 0) which=. ;; 2) [ "$1" = --filter ] || return $ok; which=$2 ;; *) return $ok ;; esac
  ran=$((ran + $(xctests "$first") + $(grep -aEo "Test run with [0-9]+" "$log" | awk '{ n += $4 } END { print n + 0 }')))
  all=$(swift test list --skip-build ${extra[@]+"${extra[@]}"} 2>/dev/null | which="$which" perl -ne '$n++ if /$ENV{which}/; END { print $n + 0 }')
  [ "$ran" = "$all" ] || { echo "error: $ran tests ran, there are $all"; return 1; }
  return $ok
}
export -f both xctests running watched; export one log asan work
# Several checkouts test at once on one Mac: two run at a time, after the app's builds (scripts/dev.sh) in priority.
locks="${TMPDIR:-/tmp}/santiago-ios-locks"; mkdir -p "$locks"
# (whichever place is free first; 75 is lockf's word for a taken one)
if [ "$asan" = 1 ]; then
  export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}"
fi
while :; do
  for n in 1 2; do
    ok=0; SANTIAGO_RESOURCES="$S/Resources/Data" lockf -skt 0 "$locks/logic-$n" nice -n 12 bash -c 'both "$@"' both "$@" > "$log" 2>&1 || ok=$?
    [ $ok = 75 ] || break 2
  done
  sleep 3
done
grep -aE "error:|: fatal|Fatal error|^✘|Test Case .*failed" "$log" | sort -u | head -${TAIL:-60} || true
grep -aE "Executed [0-9]+ tests?" "$log" | grep -av "Executed 0 tests" | tail -1 || true
grep -aE "Test run with" "$log" || true
# (a test that this Mac cannot do passes without having looked at anything: it says so)
grep -aE "^NOT TESTED" "$log" | sort | uniq -c || true
grep -a "^MEMORY" "$log" || true
[ $ok = 0 ] || echo "FAILED ($ok), all of it: $log"
[ $strings = 0 ] || echo "FAILED: the texts listed at the top"
[ $ok$strings = 00 ] && echo "PASSED"
