// LOGIC_TEST
import Foundation
import Metal
import QuartzCore
import Testing
@testable import Santiago

/// (Side branch only.) What the land's build waits for, one after the other, with nothing in Metal's caches.
@MainActor struct BuildTimesTests {
    @Test func whatTheLandsBuildTakes() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), let gpu = WorldGPU(device) else { return }
        var out: [String] = [], encoder: GroundASTC?
        func took(_ name: String, _ work: () async throws -> Void) async throws {
            let t = CACurrentMediaTime()
            try await work()
            out.append("\(name) \(Int((CACurrentMediaTime() - t) * 1000))")
        }
        let land = GroundShader.source + LandShader.source, p = GroundPicture(memory: 48 << 20)
        try await took("land library") { _ = try await gpu.library(land) }
        try await took("land pipeline") { _ = try await gpu.pipeline(try await gpu.library(land), "landVertex", "landFragment") }
        try await took("encoder library") { _ = try await gpu.library(GroundASTC.shaderSource) }
        try await took("encoder pipeline") { encoder = await GroundASTC.build(gpu) }
        try await took("pages and buffers") { try p.build(gpu, astc: encoder) }
        try await took("trial pass") { await p.warmASTC(gpu) }
        try await took("ground overview") { await GroundOverview.warm() }
        try await took("land overview") { await LandOverview.warm() }
        try await took("index") { await WorldIndex.app?.warm() }
        print("BUILD ms: " + out.joined(separator: ", ") + (encoder == nil ? " (no encoder)" : ""))
    }
}
