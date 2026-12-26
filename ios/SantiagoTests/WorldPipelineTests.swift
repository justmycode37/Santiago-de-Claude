// LOGIC_TEST
import Foundation
import Metal
import Testing
@testable import Santiago

/// Verifies `WorldGPU` off-main compilation, process-wide library caching, and release in `allIsBuilt()`.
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

        #expect(lib1 === lib2 && p1.label == p2.label && gpu1.made == (1, 1) && gpu2.made == (1, 1))
        #expect(WorldGPU.isLibraryCached(device: device, source: source))

        gpu1.allIsBuilt()
        #expect(!WorldGPU.isLibraryCached(device: device, source: source), "allIsBuilt() must release cached shader libraries")
    }
}
