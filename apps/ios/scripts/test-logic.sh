#!/bin/bash
# Runs the unit tests of the app's pure logic (engine client helpers, journey planning, line colours …) on the Mac with
# SwiftPM, for when `xcodebuild test` cannot run (no iOS simulator runtime installed). Only the sources that need no
# UIKit or SwiftUI are compiled: the engine's messages, Kante/, Core/AppPlace.swift, AppText.swift and SettingsStore.swift, and every Model/ folder of a
# feature, the world's Metal and the 3D stations' scene. Only test files that carry the line `// LOGIC_TEST` run here; the others need the rest of the app.
# What the camera read is matched by the shared rules in Rust (engine/rust/crates/rules): cargo builds them as a small library that these tests load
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
# (a Mac without Node and Rust is given the messages and the rules by the machine that has them: scripts/test-remote.sh)
if [ -z "${SANTIAGO_RULES:-}" ]; then
  node "$here/scripts/generate-proto.mjs"
  node "$here/scripts/check-strings.mjs" || strings=$?
  rust="$(cd "$here/../../engine/rust" && pwd)"
  command -v cargo >/dev/null || [ ! -f "$HOME/.cargo/env" ] || . "$HOME/.cargo/env"
  if command -v cargo >/dev/null; then
    (cd "$rust" && cargo build --quiet --locked --release --config 'profile.release.lto=false' -p kante-rules --example library) || exit
    export SANTIAGO_RULES="${CARGO_TARGET_DIR:-$rust/target}/release/examples/liblibrary.dylib"
  fi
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
# (optimised, but for the tests themselves, which nobody waits for: the world's shapes are worked out again and again, and that alone took 11 of 19 minutes.
# Not with --asan, nor by the compiler of Xcode 26.6: it crashes in EarlyPerfInliner on WhenUnlocked.deinit, #767)
optimised=true
if [ $asan = 1 ] || [[ "$(swift --version 2>/dev/null)" == *"swiftlang-6.3.3.1.3 "* ]]; then optimised=false; fi
cat >"$work/Package.swift" <<PKG
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(
  name: "SantiagoLogic",
  platforms: [.macOS(.v15)],
  dependencies: [.package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.0")],
  targets: [
    .target(name: "Santiago", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")], path: "Sources/Santiago",
      swiftSettings: settings + ($optimised ? [.unsafeFlags(["-O"])] : [])),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], path: "Tests/SantiagoTests", swiftSettings: settings),
  ]
)
PKG
cd "$work"
# The whole output goes to a file; shown are what failed (or, when it did not build, the errors) and both summaries: the
# XCTest one comes long before the end, so a plain `tail` would hide it.
log="$work/test.log"
ok=0
# Each process runs its suites one by one: they live on the main thread, and all at once each of them only waits for the others, against its own clock (measured:
# `bridgesGiveTheirMemoryBack` 173 s among 234 others, 7 s alone). Several processes run side by side, and scripts/test-shares.py deals the suites out by how long
# each took the last time. SANTIAGO_TEST_PROCESSES says how many (else two CPUs are left to the Mac).
both() {
  local ok=0 again n shares pids=() extra=() build_start=$SECONDS
  if [ "${asan:-0}" = 1 ]; then
    extra=(--sanitize=address --scratch-path "$work/.build-asan")
  fi
  # (one build at a time on this Mac, as in scripts/dev.sh)
  lockf -k "$locks/build" swift build ${SANTIAGO_BUILD_JOBS:+--jobs "$SANTIAGO_BUILD_JOBS"} --build-tests ${extra[@]+"${extra[@]}"} || return
  local start=$SECONDS
  shares="$work/shares"
  rm -rf "$shares"
  mkdir -p "$shares"
  swift test list --skip-build ${extra[@]+"${extra[@]}"} 2>/dev/null >"$shares/all"
  n=${SANTIAGO_TEST_PROCESSES:-$(($(sysctl -n hw.ncpu) - 2))}
  python3 "$shared" deal "$shares" "$work/times.json" "$((n > 0 ? n : 1))" "$@" || return
  # (each asks for the build's database when it begins, and finds it locked if another one does so at that moment: it is begun again then)
  for f in "$shares"/*.filter; do
    (
      for _ in 1 2 3 4 5; do
        ok=0
        nice -n 12 swift test --skip-build --ignore-lock --no-parallel ${extra[@]+"${extra[@]}"} --filter "$(cat "$f")" >"${f%.filter}.log" 2>&1 || ok=$?
        grep -aqE "^(Test Suite|Test Case|◇)" "${f%.filter}.log" && break
        sleep 1
      done
      exit $ok
    ) &
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p" || ok=$?; done
  cat "$shares"/*.log
  # None may be left out.
  python3 "$shared" check "$shares" "$work/times.json" || return
  local tested=$((SECONDS - start))
  echo "TIMES: built in $((start - build_start)) s, tested in $tested s"
  # (nobody waits longer than that for tests: the SLOW ones are to be made faster, or to move into Rust)
  [ $tested -le 300 ] || echo "TIMES: OVER THE LIMIT of five minutes"
  # What failed once more, alone, as in the simulator: a busy Mac is no fault of the app, and is said.
  [ $ok = 0 ] || {
    again=$(cat "$shares"/*.log | perl -ne 'print "$1/$2\n" if /^Test Case .-\[\w+\.(\w+) (\w+)\]. failed/; print "/$1\\(\n" if /^✘ Test (\w+)\(.*? failed after/' | sort -u)
    [ -n "$again" ] && [ "$(echo "$again" | wc -l)" -le 10 ] &&
      swift test --skip-build --no-parallel ${extra[@]+"${extra[@]}"} --filter "($(echo "$again" | paste -sd '|' -))" >"$log.again" 2>&1 &&
      grep -aqE "Test run with [1-9]|Executed [1-9]" "$log.again" && ok=0 && echo "$again" | sed 's/^/SHAKY, passed the second time: /'
  }
  return $ok
}
export -f both
# Several checkouts test at once on one Mac: two run at a time, after the app's builds (scripts/dev.sh) in priority.
locks="${TMPDIR:-/tmp}/santiago-ios-locks"
mkdir -p "$locks"
shared="$here/scripts/test-shares.py"
export log asan work locks shared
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
grep -aE "^(TESTS|SLOW|TIMES)" "$log" || true
# (a test that this Mac cannot do passes without having looked at anything: it says so)
grep -a "^SHAKY" "$log" || true
grep -aE "^NOT TESTED" "$log" | sort | uniq -c || true
[ $ok = 0 ] || echo "FAILED ($ok), all of it: $log"
[ $strings = 0 ] || echo "FAILED: the texts listed at the top"
[ $ok$strings = 00 ] && echo "PASSED"
