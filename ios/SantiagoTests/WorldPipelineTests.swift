// LOGIC_TEST
import Foundation
import Metal
import Testing
@testable import Santiago

/// Verifies `WorldGPU` off-main compilation, process-wide library caching and release in `allIsBuilt()`,
/// and measures MSL text compile cost vs Metal's system shader cache vs an `MTLBinaryArchive`.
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

    /// Measures whether an `MTLBinaryArchive` saves meaningful time over Metal's built-in system shader cache.
    @Test func measuresSystemShaderCacheVsBinaryArchive() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let folder = FileManager.default.temporaryDirectory.appending(path: "world-pipe-bench-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let common = WorldShaders.common
        let programs: [(source: String, v: String, f: String, into: WorldGPU.Picture)] = [
            (GroundShader.source + LandShader.source, "landVertex", "landFragment", .world),
            (LineShader.source, "lineVertex", "lineFragment", .world),
            (WorldShaders.compose, "composeVertex", "composeFragment", .map),
        ]

        func compileAll(archive: (any MTLBinaryArchive)?) async throws -> (libMs: Double, pipeMs: Double, descriptors: [MTLRenderPipelineDescriptor]) {
            let options = MTLCompileOptions()
            options.mathMode = .fast
            var libMs = 0.0, pipeMs = 0.0
            var descs: [MTLRenderPipelineDescriptor] = []
            for p in programs {
                let t0 = ContinuousClock.now
                let lib = try await device.makeLibrary(source: common + p.source, options: options)
                libMs += t0.duration(to: .now) / .milliseconds(1)

                let t1 = ContinuousClock.now
                let d = MTLRenderPipelineDescriptor()
                d.label = p.f
                d.vertexFunction = lib.makeFunction(name: p.v)
                d.fragmentFunction = lib.makeFunction(name: p.f)
                d.colorAttachments[0].pixelFormat = WorldGPU.colour
                if p.into == .map {
                    (d.depthAttachmentPixelFormat, d.stencilAttachmentPixelFormat, d.rasterSampleCount) = (.depth32Float_stencil8, .depth32Float_stencil8, 1)
                } else {
                    (d.depthAttachmentPixelFormat, d.rasterSampleCount) = (WorldGPU.depth, WorldGPU.samples)
                }
                if let archive { d.binaryArchives = [archive] }
                _ = try await device.makeRenderPipelineState(descriptor: d)
                pipeMs += t1.duration(to: .now) / .milliseconds(1)
                descs.append(d)
            }
            return (libMs, pipeMs, descs)
        }

        // 1) First pass (populates Metal's system cache) and builds an MTLBinaryArchive on disk.
        let first = try await compileAll(archive: nil)
        let archiveDesc = MTLBinaryArchiveDescriptor()
        let writer = try device.makeBinaryArchive(descriptor: archiveDesc)
        for d in first.descriptors { try writer.addRenderPipelineFunctions(descriptor: d) }
        let archiveURL = folder.appending(path: "world.metallib")
        try writer.serialize(to: archiveURL)
        #expect(FileManager.default.fileExists(atPath: archiveURL.path), "binary archive file must be written")

        // 2) System shader cache only (no binary archive).
        let sysCache = try await compileAll(archive: nil)

        // 3) Reloaded MTLBinaryArchive from disk.
        let readDesc = MTLBinaryArchiveDescriptor()
        readDesc.url = archiveURL
        let loaded = try device.makeBinaryArchive(descriptor: readDesc)
        let withArchive = try await compileAll(archive: loaded)

        print(String(format: "WorldPipelineTests (3 shaders): first=(lib=%.1fms pipe=%.1fms) sysCache=(lib=%.1fms pipe=%.1fms) archive=(lib=%.1fms pipe=%.1fms) pipeDelta=%.1fms",
                     first.libMs, first.pipeMs, sysCache.libMs, sysCache.pipeMs, withArchive.libMs, withArchive.pipeMs, sysCache.pipeMs - withArchive.pipeMs))
    }
}
