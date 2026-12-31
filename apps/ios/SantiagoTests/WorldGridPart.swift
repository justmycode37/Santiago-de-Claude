// LOGIC_TEST
import CoreLocation
import Metal
import simd
@testable import Santiago

/// A coloured grid of 100 metres on a plane, and a post of 100 metres at its middle: shows that the world is where the map is.
final class GridPart: WorldPart, WorldGround {
    private var plane: (any MTLRenderPipelineState)?, post: (any MTLRenderPipelineState)?
    private let middle: LocalFrame, level: Double
    /// The land's heights as they are told away from the main thread.
    let heights: WorldHeights
    var isThere: Bool { true }
    var pictures = GroundPictures.all, isAtWork = false, isLost = false
    var hasPost = true

    init(
        _ middle: CLLocationCoordinate2D,
        height: Double = 0,
        heights: (@Sendable (CLLocationCoordinate2D) -> Double?)? = nil
    ) {
        (self.middle, level, self.heights) = (LocalFrame(middle), height, WorldHeights(heights ?? { _ in height }))
    }

    func height(at p: CLLocationCoordinate2D) -> Double? {
        level
    }
    /// How far off it may be at a place; nil: nowhere.
    var isOff: ((CLLocationCoordinate2D) -> Double)?
    func off(at p: CLLocationCoordinate2D) -> Double? {
        isOff?(p) ?? 0
    }
    var version: Int { 0 }
    func bind(_ encoder: any MTLRenderCommandEncoder) {}

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(Self.source)
        plane = try await gpu.pipeline(l, "gridVertex", "gridFragment")
        post = try await gpu.pipeline(l, "postVertex", "postFragment")
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        false
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, let plane, let post else { return }
        var place = frame.place(middle, height: level)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setRenderPipelineState(plane)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        guard hasPost else { return }
        e.setRenderPipelineState(post)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36)
    }

    static let source = """
    struct Out { float4 at [[position]]; float3 p; float2 local; };
    vertex Out gridVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]]) {
        float2 local = (float2(i & 1, i >> 1) * 2 - 1) * 3000;
        float3 p = t.at(float3(local, 0));
        return { clipOf(w, p), p, local };
    }
    fragment float4 gridFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) {
        float2 g = in.local / 100, d = abs(fract(g + 0.5) - 0.5) / fwidth(g), cell = floor(g);
        float line = 1 - saturate(min(d.x, d.y) - 0.5);
        float3 c = 0.55 + 0.35 * cos(float3(0, 2, 4) + dot(cell, float2(1.7, 2.9)));
        return float4(hazed(w, mix(c, float3(0.1), line), in.p), 1);
    }
    vertex Out postVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& t [[buffer(2)]]) {
        const uchar corners[6] = {0, 1, 2, 2, 1, 3};
        uint face = i / 6, c = corners[i % 6], axis = face / 2;
        float3 v;
        v[axis] = face & 1; v[(axis + 1) % 3] = c & 1; v[(axis + 2) % 3] = c >> 1;
        float3 p = t.at((v - float3(0.5, 0.5, 0)) * float3(8, 8, 100));
        return { clipOf(w, p), p, v.xy };
    }
    fragment float4 postFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) {
        float3 n = normalize(cross(dfdx(in.p), dfdy(in.p)));
        return float4(float3(0.9, 0.2, 0.15) * (0.6 + 0.4 * abs(dot(n, w.sun.xyz))), 1);
    }
    """
}
