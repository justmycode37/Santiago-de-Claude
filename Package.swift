// swift-tools-version: 6.2
import PackageDescription
let s: [SwiftSetting] = [.defaultIsolation(MainActor.self), .swiftLanguageMode(.v5)]
let package = Package(name: "Santiago", targets: [
    .systemLibrary(name: "CZlib"),
    .target(name: "simd"), .target(name: "CoreLocation"),
    .target(name: "Santiago", dependencies: ["CZlib", "simd", "CoreLocation"], swiftSettings: s),
    .target(name: "Old", dependencies: ["CZlib", "simd", "CoreLocation"], swiftSettings: s),
    .executableTarget(name: "Look", dependencies: ["Santiago", "Old", "simd", "CoreLocation"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: [.swiftLanguageMode(.v5)]),
])
