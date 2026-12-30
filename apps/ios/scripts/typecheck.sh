#!/bin/bash
# Compiles the app's sources for the iOS Simulator with SwiftPM, without Xcode's simulator runtime installed:
# a quick check while `xcodebuild` cannot build (it needs the iOS platform from Xcode › Settings › Components).
# The full build and the tests are `xcodebuild -scheme Santiago test` in apps/ios/. What belongs to the app is as project.yml has it.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
node "$here/scripts/generate-proto.mjs"
work="${TMPDIR:-/tmp}/santiago-typecheck-$(echo "$here" | shasum | cut -c1-8)"
rm -rf "$work/Sources"
mkdir -p "$work/Sources/App"
ln -s "$here/Santiago" "$work/Sources/App/Santiago"
ln -s "$here/SantiagoShared" "$work/Sources/App/SantiagoShared"
ln -s "$here/SantiagoShare/ShareScreen.swift" "$work/Sources/App/ShareScreen.swift"
ln -sfn "$here/KanteEngine" "$work/KanteEngine"
cat >"$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let package = Package(
  name: "SantiagoCheck",
  platforms: [.iOS(.v26)],
  dependencies: [.package(path: "KanteEngine"), .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.0"),
                 .package(url: "https://github.com/maplibre/maplibre-gl-native-distribution.git", exact: "7.1.0")],
  targets: [.target(name: "Santiago", dependencies: [.product(name: "KanteEngine", package: "KanteEngine"), .product(name: "SwiftProtobuf", package: "swift-protobuf"), .product(name: "MapLibre", package: "maplibre-gl-native-distribution")],
    path: "Sources/App", exclude: ["Info.plist", "InfoPlist.xcstrings", "PrivacyInfo.xcprivacy", "AppIcon.icon", "Resources"].map { "Santiago/" + $0 },
    // (the five of SWIFT_APPROACHABLE_CONCURRENCY: without all of them the compiler of Xcode 26 crashes at a default argument)
    swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self)]
      + ["NonisolatedNonsendingByDefault", "InferIsolatedConformances", "DisableOutwardActorInference", "GlobalActorIsolatedTypesUsability", "InferSendableFromCaptures"].map { .enableUpcomingFeature($0) })]
)
PKG
cd "$work"
# (one build at a time on this Mac: scripts/dev.sh)
locks="${TMPDIR:-/tmp}/santiago-ios-locks"
mkdir -p "$locks"
ok=0
lockf -k "$locks/build" swift build --triple arm64-apple-ios26.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" >"$work/build.log" 2>&1 || ok=$?
grep -E "error:|warning:|Build complete" "$work/build.log" | grep -v "/Generated/" | sort -u || true
[ $ok = 0 ] || echo "It did not build: $work/build.log" >&2
exit $ok
