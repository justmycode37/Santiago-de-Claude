#!/bin/bash
# Runs the unit tests of the Settings, Add-ons, Events, Places and Fares logic on the Mac with SwiftPM, so they run
# without an iOS simulator runtime. It builds only the files those tests need (plus the generated engine messages) as a
# macOS package with a stand-in for the palette; the full run is `xcodebuild -scheme Santiago test` in ios/.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="${TMPDIR:-/tmp}/santiago-settings-logic-$(echo "$here" | shasum | cut -c1-8)"
rm -rf "$work/Sources" "$work/Tests"
mkdir -p "$work/Sources/Santiago" "$work/Tests/SantiagoTests"
S="$here/Santiago"
for f in Core/SettingsStore.swift Core/AppPlace.swift Kante/KanteHelpers.swift Kante/Generated Map/Model/MapZoom.swift \
         Addons/Addon.swift Addons/Addons.swift Addons/Places Addons/Events Addons/Fares Settings/WalkPace.swift Settings/AppLanguage.swift Onboarding/DemoRoute.swift; do
  [ -e "$S/$f" ] || continue
  mkdir -p "$work/Sources/Santiago/$(dirname "$f")"
  cp -R "$S/$f" "$work/Sources/Santiago/$(dirname "$f")/"
done
# the views of these folders need iOS: leave them out
find "$work/Sources/Santiago/Addons" -name '*Screen.swift' -o -name '*View.swift' -o -name '*MapLayer.swift' -o -name 'AddonStores.swift' | xargs rm -f
cat > "$work/Sources/Santiago/PaletteStandIn.swift" <<'SW'
import SwiftUI
enum Palette {
    static let navy = Color(hex: 0x344D77), rose = Color(hex: 0xC55A82), sun = Color(hex: 0xFFD34B), tang = Color(hex: 0xFF7241)
    static let accent = navy, accentInk = navy, alert = rose, warn = tang, walk = sun, pin = tang
}
extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
}
SW
mkdir -p "$work/Tests/Santiago/Resources/Data" && cp -R "$S/Resources/Data/Events" "$work/Tests/Santiago/Resources/Data/" # (the data test finds it next to the sources)
for t in SettingsTests PlacesTests EventsTests FaresTests WalkPaceTests OnboardingTests; do
  [ -e "$here/SantiagoTests/$t.swift" ] && cp "$here/SantiagoTests/$t.swift" "$work/Tests/SantiagoTests/"
done
cat > "$work/Package.swift" <<'PKG'
// swift-tools-version:6.2
import PackageDescription
let package = Package(
  name: "SantiagoSettingsLogic",
  platforms: [.macOS(.v15)],
  dependencies: [.package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.0")],
  targets: [
    .target(name: "Santiago", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")], path: "Sources/Santiago",
      swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
                      .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], path: "Tests/SantiagoTests",
      swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self)]),
  ]
)
PKG
cd "$work"
swift test 2>&1 | grep -v "^\[" | grep -E "error|warning: unre|Test Case.*(failed|passed)|Executed|XCTAssert|fatal" | grep -v "/Generated/" | tail -${TAIL:-60}
