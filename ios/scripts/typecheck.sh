#!/bin/bash
# Compiles the app's sources for the iOS Simulator with SwiftPM, without Xcode's simulator runtime installed:
# a quick check while `xcodebuild` cannot build (it needs the iOS platform from Xcode › Settings › Components).
# The full build and the tests are `xcodebuild -scheme Santiago test` in ios/.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="${TMPDIR:-/tmp}/santiago-typecheck-$(echo "$here" | shasum | cut -c1-8)"
mkdir -p "$work/Sources"
ln -sfn "$here/Santiago" "$work/Sources/Santiago"
cat > "$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let package = Package(
  name: "SantiagoCheck",
  platforms: [.iOS(.v18)],
  dependencies: [.package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.0")],
  targets: [.target(name: "Santiago", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
    path: "Sources/Santiago", exclude: ["Info.plist", "Resources"],
    swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
                    .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")])]
)
PKG
cd "$work"
swift build --triple arm64-apple-ios18.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" 2>&1 \
  | grep -E "error:|warning:|Build complete" | grep -v "/Generated/" || true
swift build --triple arm64-apple-ios18.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" >/dev/null 2>&1
