#!/bin/bash
# Runs the stations' tests and draws pictures of them with the world's renderer on the Mac, compiling only the world (a tenth of `test-logic.sh`):
# look.sh <folder> "name light|dark Station_name,zoom,pitch,bearing,metres east,metres north,metres panned" …   STATIONS=file: another file than the app's
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
to="$1"; shift
mkdir -p "$to"
export STATION_SHOTS="$to" STATION_LOOK="$(printf '%s\n' "$@")" SANTIAGO_RESOURCES="$here/Santiago/Resources/Data"
work="${TMPDIR:-/tmp}/santiago-stations-$(echo "$here" | shasum | cut -c1-8)"
W="$work/Sources/Santiago"
T="$work/Tests/SantiagoTests"
# Nothing changed since the last build: only draw. (A release build compiles everything in one, minutes on a busy Mac.)
skip=""
[ -f "$work/built" ] && [ -z "$(find -L "$here/Santiago/World" "$here/SantiagoTests" "${BASH_SOURCE[0]}" -name '*.s[wh]*' -newer "$work/built" -print -quit)" ] && skip=--skip-build
if [ -z "$skip" ]; then
  rm -rf "$W" "$T"
  mkdir -p "$W/Model" "$T"
  # (without the tunnels' heights, the rides and the names: they need the timetable's types and the flat map's, which the world itself does not)
  for f in "$here"/Santiago/World/Model/*; do case "$f" in */TunnelHeights.swift | */CablewayRide.swift | */NamePicture.swift) ;; *) ln -s "$f" "$W/Model/" ;; esac; done
  for f in "$here"/Santiago/World/*/*.swift; do case "$f" in */Model/* | */WorldLayer.swift | */WorldScenes.swift | */WorldRides.swift | */Names/*) ;; *) ln -s "$f" "$W/" ;; esac; done
  for f in StationTests WorldPicture RepoFiles; do ln -s "$here/SantiagoTests/$f.swift" "$T/"; done
  cat >"$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(name: "SantiagoStations", platforms: [.macOS(.v15)], targets: [.target(name: "Santiago", swiftSettings: settings), .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], swiftSettings: settings)])
PKG
fi
cd "$work"
ok=0
# (a release build: what things cost is only true of one, and the land is read ten times faster)
began="$(mktemp)"
if [ -z "$skip" ]; then
  rm -f built
  nice swift build --build-tests -c release -Xswiftc -enable-testing >test.log 2>&1 && mv "$began" built || ok=$?
fi
[ $ok = 0 ] && { nice swift test --skip-build -c release -Xswiftc -enable-testing >test.log 2>&1 || ok=$?; }
grep -E "error:|recorded an issue" test.log | sort -u | head -40 || true
grep -E "^LOOK|^COST|^TROUBLE|Test run with" test.log || true
exit $ok
