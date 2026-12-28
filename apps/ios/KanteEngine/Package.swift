// swift-tools-version:6.2
// The team's engine as a library for the app (docs/engine.md). It is built on this Mac by scripts/build-engine.sh; without it the app is built too, and asks
// the server everything and shows no prices (`#if canImport(KanteEngine)`).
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
