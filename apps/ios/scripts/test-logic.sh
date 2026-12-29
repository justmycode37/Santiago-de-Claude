#!/bin/bash
# Runs the unit tests of the app's pure logic (engine client helpers, journey planning, line colours …) on the Mac with
# SwiftPM, for when `xcodebuild test` cannot run (no iOS simulator runtime installed). Only the sources that need no
# UIKit or SwiftUI are compiled: the engine's messages, Kante/, Core/AppPlace.swift, AppText.swift and SettingsStore.swift, and every Model/ folder of a
# feature, the world's Metal and the 3D stations' scene. Only test files that carry the line `// LOGIC_TEST` run here; the others need the rest of the app.
# What the camera read is matched by the shared rules in Rust (engine/rust/crates/rules): cargo builds them as a small program that these tests ask through a pipe
# (SantiagoTests/RulesDoor.swift). Without cargo (rustup.rs) the camera's tests fail and say so.
# The rules of the translations (check-strings.mjs) are checked first.
# Usage: apps/ios/scripts/test-logic.sh [--asan] [swift test arguments, e.g. --filter JourneyTests]
set -euo pipefail
asan=0
if [ "${1:-}" = "--asan" ]; then
  asan=1; shift
fi
here="$(cd "$(dirname "$0")/.." && pwd)"
strings=0
node "$here/scripts/check-strings.mjs" || strings=$?
rust="$(cd "$here/../../engine/rust" && pwd)"
command -v cargo >/dev/null || [ ! -f "$HOME/.cargo/env" ] || . "$HOME/.cargo/env"
if command -v cargo >/dev/null; then
  (cd "$rust" && cargo build --quiet --locked -p kante-rules --example door) || exit
  export SANTIAGO_RULES_DOOR="${CARGO_TARGET_DIR:-$rust/target}/debug/examples/door"
fi
work="${TMPDIR:-/tmp}/santiago-logic-$(echo "$here" | shasum | cut -c1-8)"
rm -rf "$work/Sources" "$work/Tests"
mkdir -p "$work/Sources/Santiago" "$work/Tests/SantiagoTests"
S="$here/Santiago"
ln -s "$S/Kante" "$work/Sources/Santiago/Kante"
for f in AppPlace AppText SettingsStore; do ln -s "$S/Core/$f.swift" "$work/Sources/Santiago/$f.swift"; done
n=0
for d in "$S"/*/Model "$S"/*/*/Model "$here"/SantiagoShared/Model; do
  n=$((n + 1))
  ln -s "$d" "$work/Sources/Santiago/Model$n"
done
# (the world's drawing, but for the one file that knows the map: Metal is on the Mac too)
for f in "$S"/World/*/*.swift; do case "$f" in */Model/* | */WorldLayer.swift | */WorldScenes.swift) ;; *) ln -s "$f" "$work/Sources/Santiago/World-$(basename "$f")" ;; esac; done
# (stores that need neither the app's model nor a screen)
for f in Journey/TripAddons Now/SavedCardStore Outdoors/SiteFiles Outdoors/SportRecorder Outdoors/SportStore Outdoors/SportTripPlanner Outdoors/Ski/LiftStates Outdoors/Ski/SkiDayStore Outdoors/Hiking/HikeStore Explore/ExploreStore Addons/Places/PlacesStore; do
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
cat >"$work/Package.swift" <<'PKG'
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
log="$work/test.log"
ok=0
# Those that draw the world or wait for its tiles run one by one, in a process of their own beside the others. They live on the main thread: all at once each of them only waits for the
# others, against its own clock (measured: `bridgesGiveTheirMemoryBack` 173 s among 234 others, 7 s alone), and what is too slow then is no fault of the app.
# `LocalEngine` measures who answers first, the app or the server, in tenths of a second: among 779 others it lost against its own clock.
# (a suite is asked for by its own name too, without a test's after it: skipped there, all of its tests are)
one='(Bridge|Cableway|FlatSight|GroundPages|GroundShelf|LocalEngine|OutsideBoard|Station|Traffic|TrafficModels|Tunnel|VehicleRoster|WatchPages|World(Ahead|Behind|Door|Line|Load|Names|Render|Rest|Tile))Tests(/|$)'
# (xctests <log>: a run in which nothing matches says no number)
xctests() { grep -aEo "Executed [0-9]+ tests?" "$1" | tail -1 | grep -Eo "[0-9]+" || echo 0; }
both() {
  # (optimised: the world's shapes are worked out again and again, and that alone took 11 of 19 minutes; the run with --asan stays as it was)
  local ok=0 ran all which again others extra=(-Xswiftc -O)
  if [ "${asan:-0}" = 1 ]; then
    extra=(--sanitize=address --scratch-path "$work/.build-asan")
  elif [[ "$(swift --version)" == *"swiftlang-6.3.3.1.3 "* ]]; then
    # Xcode 26.6 crashes in EarlyPerfInliner on WhenUnlocked.deinit (#767). Use SwiftPM's debug build on this compiler.
    extra=()
  fi
  # (one build at a time on this Mac, as in scripts/dev.sh)
  lockf -k "$locks/build" swift build ${SANTIAGO_BUILD_JOBS:+--jobs "$SANTIAGO_BUILD_JOBS"} --build-tests ${extra[@]+"${extra[@]}"} || return
  nice -n 12 swift test --skip-build --ignore-lock ${extra[@]+"${extra[@]}"} "$@" --skip "$one" >"$log.others" 2>&1 &
  others=$!
  # (both read the build's database when they begin: at the same moment one of them finds it locked, and runs nothing)
  for _ in $(seq 40); do
    ! grep -aqE "^(Test Suite|Test Case|◇)" "$log.others" 2>/dev/null && kill -0 $others 2>/dev/null || break
    sleep 0.5
  done
  nice -n 12 swift test --skip-build --ignore-lock --no-parallel ${extra[@]+"${extra[@]}"} "$@" --skip "^(?!.*$one)" || ok=$?
  ran=$(xctests "$log")
  wait $others || ok=$?
  ran=$((ran + $(xctests "$log.others")))
  cat "$log.others"
  # None may be left out by both.
  case $# in 0) which=. ;; 2)
    [ "$1" = --filter ] || return $ok
    which=$2
    ;;
  *) return $ok ;; esac
  ran=$((ran + $(grep -aEo "Test run with [0-9]+" "$log" | awk '{ n += $4 } END { print n + 0 }')))
  all=$(swift test list --skip-build ${extra[@]+"${extra[@]}"} 2>/dev/null | which="$which" perl -ne '$n++ if /$ENV{which}/; END { print $n + 0 }')
  [ "$ran" = "$all" ] && [ "$all" -gt 0 ] || {
    echo "error: $ran tests ran, there are $all"; return 1
  }
  # What failed once more, alone, as in the simulator: a busy Mac is no fault of the app, and is said.
  [ $ok = 0 ] || {
    again=$(perl -ne 'print "$1/$2\n" if /^Test Case .-\[\w+\.(\w+) (\w+)\]. failed/; print "/$1\\(\n" if /^✘ Test (\w+)\(.*? failed after/' "$log" | sort -u)
    [ -n "$again" ] && [ "$(echo "$again" | wc -l)" -le 10 ] &&
      swift test --skip-build --no-parallel ${extra[@]+"${extra[@]}"} --filter "($(echo "$again" | paste -sd '|' -))" >"$log.again" 2>&1 &&
      grep -aqE "Test run with [1-9]|Executed [1-9]" "$log.again" && ok=0 && echo "$again" | sed 's/^/SHAKY, passed the second time: /'
  }
  return $ok
}
export -f both xctests
# Several checkouts test at once on one Mac: two run at a time, after the app's builds (scripts/dev.sh) in priority.
locks="${TMPDIR:-/tmp}/santiago-ios-locks"
mkdir -p "$locks"
export one log asan work locks
# (whichever place is free first; 75 is lockf's word for a taken one)
if [ "$asan" = 1 ]; then
  export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}"
fi
while :; do
  for n in 1 2; do
    ok=0
    SANTIAGO_RESOURCES="$S/Resources/Data" lockf -skt 0 "$locks/logic-$n" bash -c 'both "$@"' both "$@" >"$log" 2>&1 || ok=$?
    [ $ok = 75 ] || break 2
  done
  sleep 3
done
grep -aE "error:|: fatal|Fatal error|^✘|Test Case .*failed" "$log" | sort -u | head -${TAIL:-60} || true
grep -aE "Executed [0-9]+ tests?" "$log" | grep -av "Executed 0 tests" | tail -1 || true
grep -aE "Test run with" "$log" || true
# (a test that this Mac cannot do passes without having looked at anything: it says so)
grep -a "^SHAKY" "$log" || true
grep -aE "^NOT TESTED" "$log" | sort | uniq -c || true
[ $ok = 0 ] || echo "FAILED ($ok), all of it: $log"
[ $strings = 0 ] || echo "FAILED: the texts listed at the top"
[ $ok$strings = 00 ] && echo "PASSED"
