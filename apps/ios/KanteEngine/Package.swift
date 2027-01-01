// swift-tools-version:6.2
// Build the framework with scripts/build-engine.sh before resolving this package.
import PackageDescription

let package = Package(
    name: "KanteEngine",
    platforms: [.iOS(.v26), .macCatalyst(.v26)],
    products: [.library(name: "KanteEngine", targets: ["KanteEngine"])],
    targets: [.binaryTarget(name: "KanteEngine", path: "KanteEngine.xcframework")]
)
