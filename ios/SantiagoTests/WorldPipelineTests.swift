// LOGIC_TEST
import Foundation
import Metal
import os
import Testing
@testable import Santiago

/// Verifies `WorldGPU` off-main compilation, process-wide library caching, and release in `allIsBuilt()`.
/// The cache is the whole process's: a world that another suite builds at the same time lets go of it for all (`allIsBuilt`). So these texts are
/// nobody else's, and what must be in the cache is asked for again when it was let go meanwhile.
@MainActor @Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldPipelineTests {
    @Test func compilesOffMainCachesLibrariesAndReleasesOnAllIsBuilt() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let source = GroundShader.source + LandShader.source + "\n// WorldPipelineTests"

        let gpu1 = try #require(WorldGPU(device))
        let lib1 = try await gpu1.library(source)
        let p1 = try await gpu1.pipeline(lib1, "landVertex", "landFragment")

        let gpu2 = try #require(WorldGPU(device))
        let lib2 = try await gpu2.library(source)
        let p2 = try await gpu2.pipeline(lib2, "landVertex", "landFragment")

        #expect(p1.label == p2.label && gpu1.made == (1, 1) && gpu2.made == (1, 1))
        var isShared = lib1 === lib2 && WorldGPU.isLibraryCached(device: device, source: source)
        for _ in 0..<5 where !isShared {
            let a = try await #require(WorldGPU(device)).library(source), b = try await #require(WorldGPU(device)).library(source)
            isShared = a === b && WorldGPU.isLibraryCached(device: device, source: source)
        }
        #expect(isShared, "two worlds share one library, and it stays in the cache")

        gpu1.allIsBuilt()
        #expect(!WorldGPU.isLibraryCached(device: device, source: source), "allIsBuilt() must release cached shader libraries")
    }

    @Test func prewarmLoadsFromShaderPackWithoutCompilingText() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        WorldGPU.dropPrewarmCache()
        defer { WorldGPU.dropPrewarmCache() }

        let dir = FileManager.default.temporaryDirectory.appending(path: "prewarm-pack-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let source = LineShader.source + "\n// WorldPipelineTests, prewarm"
        let key = WorldShaderPack.hash(common: WorldShaders.common, source: source)
        let stubURL = dir.appending(path: WorldShaderPack.fileName(hash: key))
        try Data("MTLB".utf8).write(to: stubURL)
        let stubLib = try await device.makeLibrary(source: WorldShaders.common + source, options: WorldShaderPack.compileOptions())

        let opened = OSAllocatedUnfairLock<Int>(initialState: 0)
        for _ in 0..<5 where !WorldGPU.isLibraryCached(device: device, source: source) {
            WorldGPU.dropPrewarmCache()
            WorldGPU.prewarm(
                device: device,
                from: .directory(dir),
                entries: [WorldShaderPack.Entry("line", source)],
                sparing: false,
                open: { url in
                    #expect(url == stubURL)
                    opened.withLock { $0 += 1 }
                    return stubLib
                }
            )
            await WorldGPU.awaitPrewarm()
        }
        #expect(opened.withLock { $0 } >= 1)
        try #require(WorldGPU.isLibraryCached(device: device, source: source))

        let gpu = try #require(WorldGPU(device))
        let lib = try await gpu.library(source)
        #expect(lib === stubLib && gpu.loaded.precompiled == 1 && gpu.loaded.compiled == 0)
    }
}
