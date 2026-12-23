#!/bin/bash
# Runs the AR camera's logic tests (Santiago/AR/Core: the display matcher, vehicle tracks, bearings, sign text; and the
# Kante adapters) on the Mac with SwiftPM, without an iOS simulator runtime. The same tests run in the app's test bundle with
# `xcodebuild -scheme Santiago test`.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="${TMPDIR:-/tmp}/santiago-arcore-$(echo "$here" | shasum | cut -c1-8)"
rm -rf "$work/Sources" "$work/Tests"
mkdir -p "$work/Sources/Santiago" "$work/Tests/ARCoreTests"
ln -sfn "$here/Santiago/AR/Model" "$work/Sources/Santiago/Model"
ln -sfn "$here/Santiago/Kante" "$work/Sources/Santiago/Kante"
for f in KanteBoard JourneyContext; do ln -sfn "$here/Santiago/AR/$f.swift" "$work/Sources/Santiago/$f.swift"; done
for f in DisplayMatcherTests DisplayBenchTests VehicleTrackerTests GuidanceMathTests SignTextTests DisplayRegionsTests JourneyContextTests; do
  [ -f "$here/SantiagoTests/$f.swift" ] && ln -sfn "$here/SantiagoTests/$f.swift" "$work/Tests/ARCoreTests/$f.swift"
done
cat > "$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(
  name: "ARCoreCheck",
  platforms: [.macOS(.v15)],
  dependencies: [.package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.0")],
  targets: [
    .target(name: "Santiago", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")], path: "Sources/Santiago",
            swiftSettings: settings),
    .testTarget(name: "ARCoreTests", dependencies: ["Santiago"], path: "Tests/ARCoreTests", swiftSettings: settings),
  ]
)
PKG
cd "$work"
# Tests find the display bench through #filePath, which is the symlink's path here: point it at the repository.
ln -sfn "$here/../tools" "$work/tools"
swift test -c release -Xswiftc -enable-testing 2>&1 | grep -E "error:|warning:|failed|passed|skipped|Executed" | grep -v "^Test Case.*passed" || true
