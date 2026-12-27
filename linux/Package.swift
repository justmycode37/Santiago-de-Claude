// swift-tools-version: 6.2
import PackageDescription
let s: [SwiftSetting] = [.defaultIsolation(MainActor.self), .swiftLanguageMode(.v5)], plain: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let package = Package(name: "Santiago", targets: [
    .systemLibrary(name: "CZlib"),
    .target(name: "simd"), .target(name: "CoreLocation"),
    .target(name: "Santiago", dependencies: ["CZlib", "simd", "CoreLocation"], swiftSettings: s),
    .target(name: "Tiles", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain + [.unsafeFlags(["-enable-testing"])]),
    .executableTarget(name: "Ends", dependencies: ["Santiago", "Tiles", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Covered", dependencies: ["Santiago", "Tiles", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Scene", dependencies: ["Santiago", "Tiles", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Holes", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Walls", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Joints", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Steep", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain),
    .executableTarget(name: "Teeth", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain),
    .testTarget(name: "SantiagoTests", dependencies: ["Santiago", "simd", "CoreLocation"], swiftSettings: plain),
])
