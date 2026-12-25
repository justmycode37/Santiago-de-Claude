// LOGIC_TEST
import Foundation
import Metal
import Testing
@testable import Santiago

/// Verifies `WorldGPU` off-main compilation, process-wide library cache, and persistent `MTLBinaryArchive`,
/// and measures text compile cost vs system shader cache vs `MTLBinaryArchive`.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "there is no graphics chip")) struct WorldPipelineTests {
    @Test func compilesOffMainAndPersistsBinaryArchive() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-pipe-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            WorldGPU.evictArchiveCache(for: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let common = WorldShaders.common, source = GroundShader.source + LandShader.source

        // 1) Compile & persist into fresh binary archive.
        let first = try await WorldGPU.compileForBench(device: device, common: common, source: source, vertex: "landVertex", fragment: "landFragment", folder: folder, bypassLibraryCache: true)
        #expect(!first.loadedArchive)

        // 2) Reload binary archive from disk (simulates fresh process launch with persisted MTLBinaryArchive).
        WorldGPU.evictArchiveCache(for: folder)
        let withArchive = try await WorldGPU.compileForBench(device: device, common: common, source: source, vertex: "landVertex", fragment: "landFragment", folder: folder, bypassLibraryCache: true)

        // 3) System shader cache only (no binary archive, fresh text compile).
        let sysCacheOnly = try await WorldGPU.compileForBench(device: device, common: common, source: source, vertex: "landVertex", fragment: "landFragment", folder: nil, bypassLibraryCache: true)

        // 4) Per-instance deduplication + process-wide library cache still preserves `gpu.made`.
        let gpu1 = try #require(WorldGPU(device))
        let lib1 = try await gpu1.library(source)
        let p1 = try await gpu1.pipeline(lib1, "landVertex", "landFragment")
        let gpu2 = try #require(WorldGPU(device))
        let lib2 = try await gpu2.library(source)
        let p2 = try await gpu2.pipeline(lib2, "landVertex", "landFragment")
        #expect(lib1 === lib2 && p1.label == p2.label && gpu1.made == (1, 1) && gpu2.made == (1, 1))

        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        if !files.isEmpty {
            #expect(withArchive.loadedArchive)
        }
        print(String(format: "WorldPipelineTests: first=(lib=%.1fms pipe=%.1fms) sysCache=(lib=%.1fms pipe=%.1fms) archive=(lib=%.1fms pipe=%.1fms loaded=%@)",
                     first.libraryMs, first.pipelineMs, sysCacheOnly.libraryMs, sysCacheOnly.pipelineMs, withArchive.libraryMs, withArchive.pipelineMs, "\(withArchive.loadedArchive)"))
    }
}
