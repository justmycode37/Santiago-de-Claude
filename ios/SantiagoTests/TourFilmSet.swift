// LOGIC_TEST
import CoreLocation
import Metal
import simd
@testable import Santiago

/// What the film builds itself, as a film does: where the land's own drawing is not fine enough so close by (`scripts/tour-film.json`).
struct FilmSet: Decodable {
    /// A levelled bed with real sleepers and rails: metres along from and to, its edges to the left and right, and how far beside the first each of its tracks is.
    var bed: [Double]?, tracks: [Double]?
    /// A tunnel's mouth across the track, so many metres along it; it looks back along the track.
    var portal: Double?
    /// Snow beside the bed's right edge, so high over the rails: the land's own edge is cut there.
    var bank: Double?
}

/// Draws a `FilmSet`: real things with depth, so that light and shade come to them as to all else.
@MainActor final class FilmSetPart: WorldPart {
    private var program: (any MTLRenderPipelineState)?, corners: (any MTLBuffer)?, count = 0, device: (any MTLDevice)?
    private var frame = LocalFrame(CLLocationCoordinate2D()), foot = 0.0

    func build(_ gpu: WorldGPU) async throws {
        device = gpu.device
        program = try await gpu.pipeline(gpu.library(Self.source), "setVertex", "setFragment")
    }
    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool { false }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ f: WorldFrame, _ world: WorldContext) {
        guard pass == .solid, count > 0, let program, let corners else { return }
        var place = f.place(frame, height: foot)
        e.setRenderPipelineState(program)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(corners, offset: 0, index: 3)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
    }

    private enum Tone: Float { case ballast, sleeper, rail, stone, joint, dark, snow }

    func build(_ set: FilmSet?, on way: FilmTrack) {
        count = 0
        guard let set, let device else { return }
        var out: [SIMD4<Float>] = []
        (frame, foot) = (way.zero, way.sea(0))
        let foot = foot
        /// Metres along, to the right, and above the rails.
        func at(_ s: Double, _ right: Double, _ up: Double) -> SIMD3<Float> { SIMD3<Float>(way.rail(s, right: right, up: up) - SIMD3(0, 0, foot)) }
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ t: Tone) { for p in [a, b, c, a, c, d] { out.append(SIMD4(p, t.rawValue)) } }
        /// Something long: from one place along to another, between two sides, with its upper edge and its foot.
        func beam(_ s: Double, _ e: Double, _ l: Double, _ r: Double, _ top: Double, _ low: Double, _ t: Tone, ends: Bool = false) {
            quad(at(s, l, top), at(e, l, top), at(e, r, top), at(s, r, top), t)
            quad(at(s, l, low), at(e, l, low), at(e, l, top), at(s, l, top), t)
            quad(at(s, r, top), at(e, r, top), at(e, r, low), at(s, r, low), t)
            if ends { quad(at(s, l, low), at(s, l, top), at(s, r, top), at(s, r, low), t); quad(at(e, l, low), at(e, l, top), at(e, r, top), at(e, r, low), t) }
        }
        if let b = set.bed, b.count == 4 {
            let tracks = set.tracks ?? [0], top = -0.24
            for s in stride(from: b[0], to: b[1], by: 1) {
                quad(at(s, b[2], top), at(s + 1, b[2], top), at(s + 1, b[3], top), at(s, b[3], top), .ballast)
                quad(at(s, b[2] - 2.4, top - 1.6), at(s + 1, b[2] - 2.4, top - 1.6), at(s + 1, b[2], top), at(s, b[2], top), .ballast)
                quad(at(s, b[3], top), at(s + 1, b[3], top), at(s + 1, b[3] + 2.4, top - 1.6), at(s, b[3] + 2.4, top - 1.6), .ballast)
                if let h = set.bank {
                    let e = b[3]
                    for (p, q) in [((e - 0.3, top - 0.3), (e + 0.5, top + 0.25)), ((e + 0.5, top + 0.25), (e + 1.6, h * 0.75)), ((e + 1.6, h * 0.75), (e + 3.2, h)), ((e + 3.2, h), (e + 14, h + 0.3)), ((e + 14, h + 0.3), (e + 16, h - 2))] {
                        quad(at(s, p.0, p.1), at(s + 1, p.0, p.1), at(s + 1, q.0, q.1), at(s, q.0, q.1), .snow)
                    }
                }
                for t in tracks { for x in [-0.7525, 0.7525] { beam(s, s + 1, t + x - 0.036, t + x + 0.036, 0, top, .rail) } }
            }
            for s in stride(from: b[0], to: b[1], by: 0.6) { for t in tracks { beam(s, s + 0.26, t - 1.3, t + 1.3, -0.16, top - 0.1, .sleeper, ends: true) } }
        }
        if let s = set.portal {
            // An arch of cut stones, a little out of the rock, and the dark behind it.
            let wide = 2.35, high = 3.3, rim = 0.75, back = 14.0, parts = 11
            func inner(_ i: Int) -> (Double, Double) { (wide * cos(Double(i) / Double(parts) * .pi), high + wide * sin(Double(i) / Double(parts) * .pi)) }
            func outer(_ i: Int) -> (Double, Double) { ((wide + rim) * cos(Double(i) / Double(parts) * .pi), high + (wide + rim) * sin(Double(i) / Double(parts) * .pi)) }
            /// One stone: its four corners across the track, its face, and what goes into the rock.
            func stone(_ a: (Double, Double), _ b: (Double, Double), _ c: (Double, Double), _ d: (Double, Double), _ t: Tone) {
                quad(at(s, a.0, a.1), at(s, b.0, b.1), at(s, c.0, c.1), at(s, d.0, d.1), t)
                quad(at(s, b.0, b.1), at(s + back, b.0, b.1), at(s + back, c.0, c.1), at(s, c.0, c.1), .stone)
                quad(at(s, a.0, a.1), at(s + 0.6, a.0, a.1), at(s + 0.6, d.0, d.1), at(s, d.0, d.1), .joint)
            }
            for side in [-1.0, 1.0] {
                let courses = 5, low = -1.6
                for i in 0..<courses {
                    let y = low + (high - low) * Double(i) / Double(courses), z = low + (high - low) * Double(i + 1) / Double(courses)
                    stone((side * wide, y), (side * (wide + rim), y), (side * (wide + rim), z), (side * wide, z), i % 2 == 0 ? .stone : .joint)
                }
            }
            for i in 0..<parts { stone(inner(i), outer(i), outer(i + 1), inner(i + 1), i % 2 == 0 ? .stone : .joint) }
            // (what drives in is gone behind it)
            let middle = at(s + 0.6, 0, high)
            func dark(_ a: (Double, Double), _ b: (Double, Double)) { for p in [middle, at(s + 0.6, a.0, a.1), at(s + 0.6, b.0, b.1)] { out.append(SIMD4(p, Tone.dark.rawValue)) } }
            for i in 0..<parts { dark(inner(i), inner(i + 1)) }
            dark((-wide, high), (-wide, -1.6)); dark((-wide, -1.6), (wide, -1.6)); dark((wide, -1.6), (wide, high))
        }
        guard !out.isEmpty else { return }
        corners = device.makeBuffer(bytes: out, length: out.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        count = out.count
    }

    private static let source = """
    struct Out { float4 at [[position]]; float3 p; float tone [[flat]]; };
    vertex Out setVertex(uint i [[vertex_id]], constant World& w [[buffer(0)]], constant Place& place [[buffer(2)]], device const float4* corners [[buffer(3)]]) {
        Out o;
        o.p = place.at(corners[i].xyz);
        o.at = clipOf(w, o.p);
        o.tone = corners[i].w;
        return o;
    }
    fragment float4 setFragment(Out in [[stage_in]], constant World& w [[buffer(0)]]) {
        constexpr float day[] = {0.80, 0.735, 0.56, 0.88, 0.80, 0.10, 0.955}, night[] = {0.15, 0.20, 0.46, 0.30, 0.26, 0.012, 0.135};
        float c = w.dark > 0 ? night[int(in.tone + 0.5)] : day[int(in.tone + 0.5)];
        return softly(hazed(w, float3(c), in.p), 0);
    }
    """
}

/// The houses' own shader with windows in their walls: by day a shade darker, at night some of them lit. For the film alone, the app's stays as it is.
enum FilmHouses {
    static let source: String = {
        var s = BuildingShader.source
        func put(_ new: String, after old: String) { precondition(s.components(separatedBy: old).count == 2, "the houses' shader has changed: \(old)"); s = s.replacingOccurrences(of: old, with: old + new) }
        func put(_ new: String, before old: String) { precondition(s.components(separatedBy: old).count == 2, "the houses' shader has changed: \(old)"); s = s.replacingOccurrences(of: old, with: new + old) }
        put("\n        float along, top [[flat]], key [[flat]];", after: "float tint [[flat]], isStation [[flat]];")
        put("\n        o.along = dot(float2(c.x, c.y) * 0.1, normalize(float2(-o.n.y, o.n.x) + 1e-5)); o.top = info.top - info.foot; o.key = float(info.key & 1023);",
            after: "o.tint = float((info.key * 2654435761u) >> 24) / 255 - 0.5;")
        put("""
        if (abs(n.z) < 0.2 && in.top > 4) {
            float2 at = float2(in.along / 2.7 + in.key * 0.137, (in.height - 1.0) / 3.0), cell = floor(at), f = at - cell, px = max(fwidth(at), 1e-4);
            float2 a = float2(0.29, 0.0), b = float2(0.71, 0.47), on = saturate((min(f + px / 2, b) - max(f - px / 2, a)) / px);
            float cover = on.x * on.y * (cell.y >= 0 && in.height < max(in.top * 0.74, 3.0) ? 1 : 0);
            float chance = fract(sin(dot(float3(cell, in.key), float3(12.9898, 78.233, 37.719))) * 43758.5453), other = fract(chance * 57.31);
            if (w.dark > 0) c = mix(c, chance < 0.16 + 0.22 * fract(in.key * 0.317) ? float3(0.92, 0.87, 0.68) * (0.62 + 0.38 * other) : c * 0.72, cover);
            else c *= 1 - cover * (0.13 + 0.07 * other);
        }

        """, before: "return softly(hazed(w, c, in.p), 1 - 0.8 * w.satellite * isRoof);")
        return s
    }()
}
