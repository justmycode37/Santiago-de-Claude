// swift-tools-version: 6.2
import PackageDescription
let s: [SwiftSetting] = [.defaultIsolation(MainActor.self), .swiftLanguageMode(.v5)]
let package = Package(name: "Santiago", targets: [
    .systemLibrary(name: "CZlib"),
    .target(name: "simd"), .target(name: "os"), .target(name: "CoreLocation"),
    .target(name: "Santiago", dependencies: ["CZlib", "simd", "os", "CoreLocation"], swiftSettings: s),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago", "simd", "os", "CoreLocation"], swiftSettings: [.swiftLanguageMode(.v5)]),
])
