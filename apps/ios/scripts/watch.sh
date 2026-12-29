#!/bin/bash
# Builds and photographs the Apple Watch app (docs/watch.md), without the iPhone app. It is small: it does not wait for the iPhone app's builds
# (scripts/dev.sh), but it runs beside them with little (two jobs, last in the queue for the processor), one watch build and one watch at a time.
#
#   scripts/watch.sh check                       types only, the app and its widgets, in seconds: use this while writing
#   scripts/watch.sh test [Suite …]              the watch's suites of SantiagoTests/ (or these: each a file <Suite>.swift with `// LOGIC_TEST`) on the Mac, with
#                                                what the watch shares with the iPhone's app and nothing else of it: in seconds, beside the iPhone app's tests
#                                                and without their two places. Those that need the engine's messages (OutsidePlanTests …) run in
#                                                scripts/test-logic.sh only, and before a merge all of them do
#   scripts/watch.sh build                       compile; prints errors and warnings only
#   scripts/watch.sh shot <scene> <out.png> [--size 40|42|46|49] [--wait 4] [--loc 46.949,7.439] [--lang de] [--text XXXL] [-- -key value …]
#       runs the built app in a scene (SantiagoWatch/App/WatchScene.swift: "home", "trip", "board" …) and takes a picture
#   scripts/watch.sh shots <out folder> <scene> [scene …] [--size …]    several, with the watch started once; "all": every one there is
#   scripts/watch.sh off                         shuts its simulators down
# On GitHub's Macs, for a branch: gh workflow run iOS --ref <branch> -f only=watch -f scenes="home trip board; trip --size 46 --lang de"
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
key="$(echo "$here" | shasum | cut -c1-8)"
dd="${SANTIAGO_WATCH_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/SantiagoWatch-$key}"
packages="${SANTIAGO_WATCH_PACKAGES:-$HOME/Library/Developer/Xcode/DerivedData/SantiagoWatch-packages}" # (one for all checkouts: 0.7 GB)
locks="${TMPDIR:-/tmp}/santiago-ios-locks"
mkdir -p "$locks"
bundle=app.omniroute.santiago.watchkitapp
app="$dd/Build/Products/Debug-watchsimulator/SantiagoWatch.app"

summary() { grep -E "error:|warning:|BUILD" | grep -vE "appintentsmetadataprocessor|IDERunDestination" | sort -u | head -60; }
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
xcb() {
  local ok
  while :; do
    lockf -kst 60 "$locks/watch-build" nice -n 10 xcodebuild -project "$here/Santiago.xcodeproj" -scheme SantiagoWatch -derivedDataPath "$dd" -clonedSourcePackagesDirPath "$packages" -jobs "${SANTIAGO_BUILD_JOBS:-2}" "$@" 2>&1
    ok=$?
    [ $ok = 75 ] || return $ok
    echo "waits for another watch build $(date +%T)" >&2
  done
}
device() { # the watch of this size, made when it is not there
  local type id
  case "$1" in
    40) type=Apple-Watch-SE-3-40mm ;;
    42) type=Apple-Watch-Series-11-42mm ;;
    46) type=Apple-Watch-Series-11-46mm ;;
    49) type=Apple-Watch-Ultra-3-49mm ;;
    *)
      echo "no watch of size $1" >&2; exit 2
      ;;
  esac
  id=$(xcrun simctl list devices available | grep -F "Santiago Watch $1 (" | grep -oE '[0-9A-F-]{36}' | head -1)
  [ -n "$id" ] || id=$(xcrun simctl create "Santiago Watch $1" "com.apple.CoreSimulator.SimDeviceType.$type")
  echo "$id"
}
hold() { # the one watch simulator there may be, until this script ends
  until mkdir "$locks/watch" 2>/dev/null; do
    kill -0 "$(cat "$locks/watch/pid" 2>/dev/null || echo 0)" 2>/dev/null || {
      sleep 1
      kill -0 "$(cat "$locks/watch/pid" 2>/dev/null || echo 0)" 2>/dev/null || rm -rf "$locks/watch"
    }
    sleep 1
  done
  echo $$ >"$locks/watch/pid"
  trap 'rm -rf "$locks/watch"' EXIT
}

cmd="${1:-}"
shift || true
size=42 wait=4 loc=46.9490,7.4390 lang=en text=large extra=() rest=()
while [ $# -gt 0 ]; do
  case "$1" in
    --size)
      size=$2; shift 2
      ;;
    --wait)
      wait=$2; shift 2
      ;;
    --loc)
      loc=$2; shift 2
      ;;
    --lang)
      lang=$2; shift 2
      ;;
    --text)
      text=$2; shift 2
      ;;
    --)
      shift
      extra=("$@"); break
      ;;
    *)
      rest+=("$1"); shift
      ;;
  esac
done
picture() { # picture <scene> <out.png>
  xcrun simctl terminate "$id" $bundle 2>/dev/null
  SIMCTL_CHILD_SANTIAGO_SCENE="$1" limit 60 xcrun simctl launch "$id" $bundle -AppleLanguages "($lang)" ${extra[@]+"${extra[@]}"} >/dev/null || {
    echo "DID NOT START: $1" >&2; return 1
  }
  sleep "$wait"
  mkdir -p "$(dirname "$2")"
  xcrun simctl io "$id" screenshot "$2" >/dev/null 2>&1
  # (looked for once all of it is there: `grep -q` would end the listing early, which counts as a failure here)
  local running
  running="$(xcrun simctl spawn "$id" launchctl list 2>/dev/null)"
  [[ $running == *"$bundle"* ]] || echo "NO LONGER RUNS: $1" >&2
}
ready() {
  [ -d "$app" ] || {
    echo "no build yet: scripts/watch.sh build" >&2; exit 1
  }
  hold
  id=$(device "$size")
  for other in 40 42 46 49; do # (one at a time: this Mac has others to serve)
    [ "$other" = "$size" ] || xcrun simctl shutdown "Santiago Watch $other" 2>/dev/null
  done
  xcrun simctl boot "$id" 2>/dev/null
  limit 240 xcrun simctl bootstatus "$id" >/dev/null 2>&1 || {
    echo "THE WATCH DOES NOT BOOT" >&2; exit 3
  }
  limit 120 xcrun simctl install "$id" "$app" || exit 1
  xcrun simctl privacy "$id" grant location $bundle 2>/dev/null
  xcrun simctl location "$id" set "$loc" 2>/dev/null
  xcrun simctl ui "$id" content_size "$text" 2>/dev/null
}
check() { # check <name> <files …>
  local name=$1; shift
  nice -n 10 xcrun swiftc -typecheck -sdk "$(xcrun --sdk watchsimulator --show-sdk-path)" -target arm64-apple-watchos26.0-simulator -module-name "$name" -D DEBUG \
    -swift-version 5 -default-isolation MainActor $(printf -- '-enable-upcoming-feature %s ' NonisolatedNonsendingByDefault InferIsolatedConformances DisableOutwardActorInference GlobalActorIsolatedTypesUsability InferSendableFromCaptures) \
    "$@" "${both[@]}" 2>&1 | grep -E '(error|warning):' | grep -E "^/|^error" | sort -u
}
sources() { while IFS= read -r f; do both+=("$f"); done < <(
  find "$here/SantiagoShared" -name '*.swift' ! -name TripActivity.swift
  printf "$here/Santiago/%s\n" Design/Palette.swift Design/Symbols.swift Journey/Model/LineColors.swift Core/Model/PlatformPack.swift App/Model/AppSymbol.swift
); }
test_suites() {
  local S="$here/Santiago" work="${TMPDIR:-/tmp}/santiago-watch-$key" t ok
  [ $# -gt 0 ] || set -- $(cd "$here/SantiagoTests" && grep -l "^// LOGIC_TEST" Watch*Tests.swift NearStopsTests.swift 2>/dev/null | sed 's/\.swift$//')
  mkdir -p "$work/Sources" "$work/Tests"
  find "$work/Sources" "$work/Tests" -type l -delete
  for t in Core/Model/PlatformPack.swift App/Model/AppSymbol.swift Journey/Model/LineColors.swift Outside/Watch/Model; do
    [ ! -e "$S/$t" ] || ln -s "$S/$t" "$work/Sources/$(echo "$t" | tr / -)"
  done
  ln -s "$here/SantiagoShared/Model" "$work/Sources/Shared"
  for t in "$@"; do
    ln -s "$here/SantiagoTests/$t.swift" "$work/Tests/$t.swift"
    [ -f "$work/Tests/$t.swift" ] || {
      echo "there is no SantiagoTests/$t.swift" >&2; exit 2
    }
  done
  cat >"$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(
  name: "SantiagoWatchLogic",
  platforms: [.macOS(.v15)],
  targets: [
    .target(name: "Santiago", path: "Sources", swiftSettings: settings),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], path: "Tests", swiftSettings: settings),
  ]
)
PKG
  SANTIAGO_RESOURCES="$S/Resources/Data" lockf -k "$locks/watch-test" nice -n 10 swift test --package-path "$work" --jobs "${SANTIAGO_BUILD_JOBS:-2}" --disable-index-store -Xswiftc -gnone >"$work/test.log" 2>&1
  ok=$?
  grep -aE "error:|Fatal error|^✘|Test Case .*failed" "$work/test.log" | sort -u | head -60
  grep -aE "Executed [0-9]+ tests?" "$work/test.log" | grep -av "Executed 0 tests" | tail -1
  grep -aE "Test run with" "$work/test.log"
  grep -aqE "Test run with [1-9]|Executed [1-9]" "$work/test.log" || {
    echo "NO TEST RAN"
    ok=1
  }
  [ $ok = 0 ] && echo PASSED || {
    echo "FAILED, all of it: $work/test.log"; exit 1
  }
}
case "$cmd" in
  check)
    both=()
    sources
    app_files=()
    while IFS= read -r f; do app_files+=("$f"); done < <(find "$here/SantiagoWatch" -name '*.swift')
    widget_files=("$here"/SantiagoWidgets/{NextTrip,Departures,Places,Controls}/*.swift)
    while IFS= read -r f; do widget_files+=("$f"); done < <(find "$here/SantiagoWatchWidgets" -name '*.swift')
    found="$(
      (check SantiagoWatch "${app_files[@]}") &
      (check SantiagoWatchWidgets "${widget_files[@]}") &
      wait
    )"
    [ -z "$found" ] && echo "types are right" || {
      echo "$found" | sort -u; exit 1
    }
    ;;
  test) test_suites ${rest[@]+"${rest[@]}"} ;;
  build)
    xcb -destination 'generic/platform=watchOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build | summary; exit ${PIPESTATUS[0]}
    ;;
  shot)
    ready
    picture "${rest[0]}" "${rest[1]}"
    ;;
  shots)
    ready
    out="${rest[0]}" scenes=()
    for s in "${rest[@]:1}"; do
      if [ "$s" = all ]; then
        # (as WatchScene.names has them)
        while IFS= read -r one; do scenes+=("$one"); done < <(sed -n '/static let names = \[/,/\]/p' "$here/SantiagoWatch/App/WatchScene.swift" | grep -oE '"[a-z-]+"' | tr -d '"')
      else scenes+=("$s"); fi
    done
    for s in "${scenes[@]}"; do picture "$s" "$out/$(echo "$s" | tr ':/ ' '---')-$size.png"; done
    ;;
  off)
    for s in 40 42 46 49; do xcrun simctl shutdown "Santiago Watch $s" 2>/dev/null; done
    true
    ;;
  *)
    sed -n 2,16p "$0"; exit 2
    ;;
esac
