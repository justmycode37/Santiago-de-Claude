#!/bin/bash
# Runs the stations' tests and draws pictures of them with the world's renderer on the Mac, compiling only the world (a tenth of `test-logic.sh`):
# look.sh <folder> "name light|dark Station_name,zoom,pitch,bearing,metres east,metres north" …   STATIONS=file: another file than the app's
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"; to="$1"; shift; mkdir -p "$to"
export STATION_SHOTS="$to" STATION_LOOK="$(printf '%s\n' "$@")" SANTIAGO_RESOURCES="$here/Santiago/Resources/Data"
work="${TMPDIR:-/tmp}/santiago-stations-$(echo "$here" | shasum | cut -c1-8)"; W="$work/Sources/Santiago"; T="$work/Tests/SantiagoTests"
rm -rf "$W" "$T"; mkdir -p "$W" "$T"
ln -s "$here/Santiago/World/Model" "$W/Model"
for f in "$here"/Santiago/World/*/*.swift; do case "$f" in */Model/*|*/WorldLayer.swift|*/WorldScenes.swift) ;; *) ln -s "$f" "$W/" ;; esac; done
for f in StationTests WorldPicture RepoFiles; do ln -s "$here/SantiagoTests/$f.swift" "$T/"; done
cat > "$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(name: "SantiagoStations", platforms: [.macOS(.v15)], targets: [.target(name: "Santiago", swiftSettings: settings), .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], swiftSettings: settings)])
PKG
cd "$work"; ok=0
# (what things cost is only true of a release build)
release=(); [ -n "${STATION_COST:-}" ] && release=(-c release -Xswiftc -enable-testing)
nice swift test ${release[@]+"${release[@]}"} > test.log 2>&1 || ok=$?
grep -E "error:|recorded an issue" test.log | sort -u | head -40 || true
grep -E "^LOOK|^COST|^TROUBLE|Test run with" test.log || true
exit $ok
