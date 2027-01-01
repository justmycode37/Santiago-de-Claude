#!/bin/bash
# The tests that need the app, in the app itself, built for macOS (Mac Catalyst). No simulator. Widgets and the Share extension are for the iPhone alone.
#   scripts/test-app.sh                                     all of them, one batch after another
#   scripts/test-app.sh NowStoreTests ShellHostTests/testTheWindowFollowsTheSetting
# The app opens a window, so somebody has to be logged in at the Mac's screen; from another computer: scripts/test-remote.sh app.
# The Rust library for it has to be there: scripts/build-engine.sh aarch64-apple-ios-macabi
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
dd="${SANTIAGO_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/Santiago-$(echo "$here" | shasum | cut -c1-8)}"
out="$dd/app-tests"
locks="${TMPDIR:-/tmp}/santiago-ios-locks"
mkdir -p "$locks"
case "${1:-}" in -*)
  sed -n '2,6s/^# \{0,1\}//p' "$0"; exit 2
  ;;
esac

[ "$(stat -f %Su /dev/console)" != root ] || {
  echo "Nobody is logged in at this Mac's screen: the app cannot open a window" >&2; exit 3
}
compgen -G "$here/KanteEngine/KanteEngine.xcframework/ios-arm64*-maccatalyst" >/dev/null || {
  echo "No library for macOS: scripts/build-engine.sh aarch64-apple-ios-macabi" >&2; exit 3
}
[ -n "${SANTIAGO_GENERATED:-}" ] || node "$here/scripts/generate-proto.mjs" || exit
batches=$(python3 "$here/scripts/app-tests.py" batches "$@") || {
  echo "$batches"; exit 2
}
rm -rf "$out"
mkdir -p "$out"

# With Reduce Motion the map flies nowhere. UIKit is asked, as the app asks it: macOS keeps the setting in two places, and they may differ.
sdk="$(xcrun --sdk macosx --show-sdk-path)" support="$sdk/System/iOSSupport"
echo 'import UIKit; exit(UIAccessibility.isReduceMotionEnabled ? 7 : 0)' >"$out/calm.swift"
xcrun swiftc -target arm64-apple-ios26.0-macabi -sdk "$sdk" -Fsystem "$support/System/Library/Frameworks" -I "$support/usr/lib/swift" \
  -L "$support/usr/lib/swift" -o "$out/calm" "$out/calm.swift" && "$out/calm"
case $? in
  0) ;;
  7)
    echo "Reduce Motion is on for the app: defaults write com.apple.Accessibility ReduceMotionEnabled -bool false" >&2; exit 3
    ;;
  *)
    echo "UIKit could not be asked about Reduce Motion" >&2; exit 3
    ;;
esac

# (one heavy job at a time on a Mac, as in scripts/dev.sh; 75 is lockf's word for a taken one)
alone() { # <lock> <command…>
  local ok lock="$locks/$1"
  shift
  while :; do
    lockf -kst 60 "$lock" nice "$@"
    ok=$?
    [ $ok = 75 ] || return $ok
    echo "waits for another job on this Mac $(date +%T)" >&2
  done
}
start=$SECONDS
# (without data for a debugger, and in few batches: each looks through the whole app again)
alone build xcodebuild -project "$here/Santiago.xcodeproj" -scheme Santiago -derivedDataPath "$dd" -destination "generic/platform=macOS,variant=Mac Catalyst" \
  -jobs "${SANTIAGO_BUILD_JOBS:-6}" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= \
  DEBUG_INFORMATION_FORMAT= GCC_GENERATE_DEBUGGING_SYMBOLS=NO OTHER_SWIFT_FLAGS='$(inherited) -driver-batch-count 3' \
  COMPILER_INDEX_STORE_ENABLE=NO EXCLUDED_SOURCE_FILE_NAMES="$(python3 "$here/scripts/app-tests.py" unneeded)" -skipMacroValidation build-for-testing >"$out/build.log" 2>&1 || {
    grep -E "error:" "$out/build.log" | grep -v '`- ' | sort -u | head -60
    echo "THE BUILD FAILED: $out/build.log"; exit 1
  }
echo "TIMES: built in $((SECONDS - start)) s"
start=$SECONDS bad=0
# (one test of Swift Testing at a time: side by side they saw each other's language)
export TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1
run="$(ls -t "$dd"/Build/Products/*maccatalyst*.xctestrun "$dd"/Build/Products/*.xctestrun 2>/dev/null | head -1)"
tested() { # <number of the batch>
  local count only status home="$out/home-$1"
  read -r count only <<<"$(sed -n "$1p" <<<"$batches")"
  mkdir -p "$home/Library/Preferences"
  # shellcheck disable=SC2086
  # (without the last option xcodebuild hangs at the end of the tests, collecting what nobody reads)
  TEST_RUNNER_CFFIXED_USER_HOME="$home" TEST_RUNNER___CFPREFERENCES_AVOID_DAEMON=1 perl -e 'alarm shift; exec @ARGV' 1500 xcodebuild -xctestrun "$run" \
    -destination "platform=macOS,variant=Mac Catalyst,arch=arm64" -resultBundlePath "$out/$1.xcresult" $only -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 60 -collect-test-diagnostics never test-without-building </dev/null >"$out/$1.log" 2>&1
  status=$?
  xcrun xcresulttool get test-results tests --path "$out/$1.xcresult" >"$out/$1.json" 2>/dev/null
  python3 "$here/scripts/app-tests.py" result "$out/$1.json" "$count" $status || {
    grep -aE "Fatal error|crash" "$out/$1.log" | sort -u | head -5 | cut -c1-300
    return 1
  }
}
export -f tested
export here out run batches
# Several apps at a time, each with a home of its own: the tests wait for what is shown far more than for the Mac.
# (the home is for files alone: the settings of all would be in one place, and a test clears its own before it begins. With the second each app has them to itself, in its memory)
alone build xargs -P "${SANTIAGO_TEST_PROCESSES:-2}" -n 1 bash -c 'tested "$1"' - <<<"$(seq "$(wc -l <<<"$batches")")" || bad=1
echo "TIMES: tested in $((SECONDS - start)) s"
[ $bad = 0 ] && echo "PASSED" || echo "FAILED, all of it: $out"
exit $bad
