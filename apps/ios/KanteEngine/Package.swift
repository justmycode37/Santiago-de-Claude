// swift-tools-version:6.2
// scripts/build-engine.sh builds the library (docs/engine.md). Keep the package resolvable without it
// so the app can diagnose a missing module for the configuration and destination being built.
import Foundation
import PackageDescription

let library = "KanteEngine.xcframework"
let isHere = FileManager.default
    .fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(library)
        .path)
let target: Target = isHere ? .binaryTarget(name: "KanteEngine", path: library) : .target(
    name: "NoKanteEngine",
    path: "none"
)

let package = Package(
    name: "KanteEngine",
    platforms: [.iOS(.v26)],
    products: [.library(name: "KanteEngine", targets: [target.name])],
    targets: [target]
)
