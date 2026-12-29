// LOGIC_TEST
import CoreLocation
import Foundation
import Metal
import simd
@testable import Santiago

/// 150 m of swisstopo's land round one tower, a height every 2.5 m (`Fixtures/tower-….bin`: the tower's place in 2 millionths of a degree, then decimetres above the sea, row by row to the north and each to the east).
final class CablewayLandPart: WorldPart, WorldGround {
    static let side = 61, step = 2.5
    let middle: CLLocationCoordinate2D
    private let level: [Double], frame: LocalFrame
    private var land: (any MTLRenderPipelineState)?, points: (any MTLBuffer)?
    let heights: WorldHeights
    var isThere: Bool { true }
    var pictures = GroundPictures.all, isAtWork = false
    var version: Int { 0 }

    init(_ name: String) throws {
        let data = try RepoFiles.data("apps/ios/SantiagoTests/Fixtures/tower-\(name).bin")
        func place(_ at: Int) -> Double {
            Double(data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(
                fromByteOffset: at,
                as: Int32.self
            )) }) / 5e5
        }
        let level = (0 ..< Self.side * Self.side)
            .map { i in Double(data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(
                fromByteOffset: 8 + 2 * i,
                as: UInt16.self
            )) }) / 10 }
        middle = CLLocationCoordinate2D(latitude: place(4), longitude: place(0))
        let frame = LocalFrame(middle)
        (self.level, self.frame, heights) = (level, frame, WorldHeights { Self.height(level, frame.metres($0)) })
    }

    nonisolated private static func height(_ level: [Double], _ p: SIMD2<Double>) -> Double {
        let n = 61, q = simd_clamp(p / 2.5 + 30, .zero, SIMD2(repeating: Double(n - 1) - 0.001)), x = Int(q.x),
            y = Int(q.y), u = q.x - Double(x), v = q.y - Double(y)
        func at(_ i: Int, _ j: Int) -> Double {
            level[(y + j) * n + x + i]
        }
        return (at(0, 0) * (1 - u) + at(1, 0) * u) * (1 - v) + (at(0, 1) * (1 - u) + at(1, 1) * u) * v
    }
    func height(at p: CLLocationCoordinate2D) -> Double? {
        Self.height(level, frame.metres(p))
    }
    func off(at p: CLLocationCoordinate2D) -> Double? {
        0
    }
    func bind(_ encoder: any MTLRenderCommandEncoder) {}

    func build(_ gpu: WorldGPU) async throws {
        land = try await gpu.pipeline(try await gpu.library(Self.source), "patchVertex", "patchFragment")
        let z = level.map { Float($0 - level[level.count / 2]) }
        points = gpu.device.makeBuffer(bytes: z, length: z.count * 4)
    }
    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        false
    }
    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let land, let points else { return }
        var place = frame.place(self.frame, height: level[level.count / 2])
        e.setRenderPipelineState(land)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(points, offset: 0, index: 3)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: (Self.side - 1) * (Self.side - 1) * 6)
    }

    private static let source = """
    struct Out { float4 at [[position]]; float3 p; };
    vertex Out patchVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]], constant float* z [[buffer(3)]]) {
        const uint2 corner[6] = {uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(0, 1), uint2(1, 0), uint2(1, 1)};
        uint n = i / 6;
        uint2 q = uint2(n % 60, n / 60) + corner[i % 6];
        float3 p = t.at(float3((float2(q) - 30) * 2.5, z[q.y * 61 + q.x]));
        return { clipOf(w, p), p };
    }
    fragment float4 patchFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) {
        float3 n = normalize(cross(dfdx(in.p), dfdy(in.p)));
        n = n.z < 0 ? -n : n;
        return float4(hazed(w, (w.dark > 0.5 ? float3(0.17) : float3(0.95)) * (0.75 + 0.25 * dot(n, w.sun.xyz)), in.p), 1);
    }
    """
}
