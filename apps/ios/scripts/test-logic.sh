#!/bin/bash
# Compiles and runs pure Swift logic tests (Kante/ + Model/ + // LOGIC_TEST files) via SwiftPM
# without requiring an iOS Simulator or Rust build. Works on macOS and Linux.
# Usage: apps/ios/scripts/test-logic.sh [--asan] [swift test args...]
set -euo pipefail

asan=0
if [ "${1:-}" = "--asan" ]; then
  asan=1
  shift
fi

here="$(cd "$(dirname "$0")/.." && pwd)"
node "$here/scripts/check-strings.mjs"

if command -v shasum >/dev/null 2>&1; then
  tag="$(printf '%s' "$here" | shasum | cut -c1-8)"
else
  tag="$(printf '%s' "$here" | sha256sum | cut -c1-8)"
fi

work="${TMPDIR:-/tmp}/santiago-logic-$tag"
rm -rf "$work/Sources" "$work/Tests"
mkdir -p "$work/Sources/Santiago" "$work/Tests/SantiagoTests"

ln -s "$here/Santiago/Kante" "$work/Sources/Santiago/Kante"
ln -s "$here/Santiago/Model" "$work/Sources/Santiago/Model"

for t in "$here"/SantiagoTests/*.swift; do
  [ -f "$t" ] || continue
  if grep -q "LOGIC_TEST" "$t"; then
    ln -s "$t" "$work/Tests/SantiagoTests/$(basename "$t")"
  fi
done

cat >"$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription

let settings: [SwiftSetting] = [
  .swiftLanguageMode(.v5),
  .defaultIsolation(MainActor.self),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
  name: "SantiagoLogic",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.42.1"),
  ],
  targets: [
    .target(
      name: "Santiago",
      dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
      path: "Sources/Santiago",
      swiftSettings: settings
    ),
    .testTarget(
      name: "SantiagoTests",
      dependencies: ["Santiago"],
      path: "Tests/SantiagoTests",
      swiftSettings: settings
    ),
  ]
)
PKG

extra=()
if [ "$asan" = 1 ]; then
  export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}"
  extra=(--sanitize=address --scratch-path "$work/.build-asan")
fi

cd "$work"
swift test ${extra[@]+"${extra[@]}"} "$@"
