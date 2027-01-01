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
alone() {
  local ok
  while :; do
    lockf -kst 60 "$locks/build" nice "$@"
    ok=$?
    [ $ok = 75 ] || return $ok
    echo "waits for another job on this Mac $(date +%T)" >&2
  done
}
start=$SECONDS
alone xcodebuild -project "$here/Santiago.xcodeproj" -scheme Santiago -derivedDataPath "$dd" -destination "generic/platform=macOS,variant=Mac Catalyst" \
  -jobs "${SANTIAGO_BUILD_JOBS:-6}" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= \
  -skipMacroValidation build-for-testing >"$out/build.log" 2>&1 || {
    grep -E "error:" "$out/build.log" | grep -v '`- ' | sort -u | head -60
    echo "THE BUILD FAILED: $out/build.log"; exit 1
  }
echo "TIMES: built in $((SECONDS - start)) s"
start=$SECONDS bad=0 n=0
# (one test of Swift Testing at a time: side by side they saw each other's language)
export TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1
while read -r count only; do
  n=$((n + 1))
  # shellcheck disable=SC2086
  # (without the last option xcodebuild hangs at the end of the tests, collecting what nobody reads)
  alone perl -e 'alarm shift; exec @ARGV' 1500 xcodebuild -xctestrun "$(ls -t "$dd"/Build/Products/*maccatalyst*.xctestrun "$dd"/Build/Products/*.xctestrun 2>/dev/null | head -1)" \
    -destination "platform=macOS,variant=Mac Catalyst,arch=arm64" -resultBundlePath "$out/$n.xcresult" $only -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 60 -collect-test-diagnostics never test-without-building </dev/null >"$out/$n.log" 2>&1
  status=$?
  xcrun xcresulttool get test-results tests --path "$out/$n.xcresult" >"$out/$n.json" 2>/dev/null
  python3 "$here/scripts/app-tests.py" result "$out/$n.json" "$count" $status || {
    bad=1
    grep -aE "Fatal error|crash" "$out/$n.log" | sort -u | head -5 | cut -c1-300
  }
done <<<"$batches"
echo "TIMES: tested in $((SECONDS - start)) s"
[ $bad = 0 ] && echo "PASSED" || echo "FAILED, all of it: $out"
exit $bad
