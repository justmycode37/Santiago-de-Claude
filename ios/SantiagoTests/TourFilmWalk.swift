// LOGIC_TEST
import CoreGraphics
import CoreLocation
import CoreText
import Foundation
import Metal
import simd
@testable import Santiago

/// A walk through a station: the way the app's own router finds in the station's model, drawn as the app draws it on its map (dots, arrows, the traveller's dot with where they look, the platform's sign).
/// Most of it is under the ground: the station is cut open along it, down to its real floors, with the stairs, shops and walls of the same model (`scripts/tour-film.json`, docs/tour.md).
struct FilmWalk: Decodable {
    var station: String, from: String, uic: String, platform: String
    /// Where the traveller is: `[second, metres along the way]`.
    var front: [[Double]]
    /// Metres above the sea of the street before the station and of its platforms.
    var street: Double, top: Double
    /// So far along the shot's axis it is cut open; and what stands over it there is left out: `[along from, to, right from, to]`.
    var until: Double, clear: [Double]
    /// Where the platform's sign stands: `[along, right, up]`.
    var sign: [Double]
    /// From so many metres along to so many all that stands there fades away.
    var fades: [Double]?
    /// Landmarks that are left out because they would stand between the camera and the way.
    var without: [String]?
    /// The router's way as one walks it, in the middle of hall and passage and not along their walls: `[along, right, level]`, softly bent from one to the next.
    var way: [[Double]]?

    /// `way`, a dozen places from one to the next: along, to the right, level.
    var bent: [SIMD3<Double>]? {
        guard let k = way?.map({ SIMD3($0[0], $0[1], $0[2]) }), k.count > 2 else { return nil }
        func flat(_ v: SIMD3<Double>) -> SIMD2<Double> { SIMD2(v.x, v.y) }
        return k.indices.dropLast().flatMap { i -> [SIMD3<Double>] in
            let a = flat(k[i]), b = flat(k[i + 1]), long = simd_length(b - a)
            func slope(_ v: SIMD2<Double>) -> SIMD2<Double> { let l = simd_length(v); return l > long ? v * (long / l) : v }
            let m = slope(i > 0 ? (b - flat(k[i - 1])) / 2 : b - a), n = slope(i + 2 < k.count ? (flat(k[i + 2]) - a) / 2 : b - a)
            return (0..<12).map { j in
                let u = Double(j) / 12, u2 = u * u, u3 = u2 * u
                let p = a * (2 * u3 - 3 * u2 + 1) + m * (u3 - 2 * u2 + u) + b * (3 * u2 - 2 * u3) + n * (u3 - u2)
                return SIMD3(p.x, p.y, k[i].z + (k[i + 1].z - k[i].z) * u)
            }
        } + [k[k.count - 1]]
    }
}

/// The axis of a shot over a station's model: metres along it and to its right, from metres east and north.
nonisolated struct FilmAxis: Sendable {
    let along: SIMD2<Double>, right: SIMD2<Double>
    init(toward: Double) { let h = toward * .pi / 180; (along, right) = (SIMD2(sin(h), cos(h)), SIMD2(cos(h), -sin(h))) }
    func callAsFunction(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p, along), simd_dot(p, right)) }
    func back(_ q: SIMD2<Double>) -> SIMD2<Double> { along * q.x + right * q.y }
}

@MainActor final class FilmCut {
    enum Tone: Float { case floor, wall, shop, slab, tread, riser, rim, hall, room }
    let frame: LocalFrame, walk: FilmWalk, route: StationRouter.Route, line: [SIMD3<Double>], lengths: [Double]
    private let corners: any MTLBuffer, count: Int, mask: any MTLBuffer, masked: Int
    private let axis: FilmAxis, device: any MTLDevice
    private let draws: any MTLRenderPipelineState, hides: any MTLRenderPipelineState, joins: any MTLRenderPipelineState, nearest: any MTLDepthStencilState, always: any MTLDepthStencilState
    /// The sign of the platform.
    let sign: any MTLTexture

    static func model(_ w: FilmWalk) throws -> Station3D.Model { try StationScriptPayload.decode(Station3D.Model.self, from: RepoFiles.data("stations3d/\(w.station).js")) }

    /// How high the street, or a platform, is.
    private static func top(_ w: FilmWalk, _ along: Double) -> Double { let t = min(1, max(0, (along + 25) / 20)); return w.street + (w.top - w.street) * t * t * (3 - 2 * t) }

    init?(_ w: FilmWalk, toward: Double, _ device: any MTLDevice) throws {
        let m = try Self.model(w), axis = FilmAxis(toward: toward)
        frame = LocalFrame(CLLocationCoordinate2D(latitude: m.origin.y, longitude: m.origin.x))
        guard let r = StationRouter.route(m, from: .entrance(w.from), to: .stop(.init(uic: w.uic, ref: w.platform)), prefs: .init(day: "2027-01-12")) else { print("TROUBLE no way to platform \(w.platform)"); return nil }
        (walk, route, self.axis, self.device) = (w, r, axis, device)
        print("FILM the way: \(r.length) m, \(r.seconds) s: \(r.steps.map(\.text).joined(separator: "; "))")
        let deep = (m.levels.first { $0.id == -1 }?.z ?? -5), low = w.top + deep
        func top(_ p: SIMD2<Double>) -> Double { Self.top(w, axis(p).x) }
        let bent = w.bent?.map { p -> SIMD3<Double> in let q = axis.back(SIMD2(p.x, p.y)); return SIMD3(q.x, q.y, p.z) }
        // (it is the router's: nowhere further from its line than the passage is wide)
        for p in bent ?? [] where !r.points.contains(where: { simd_distance($0.xy, SIMD2(p.x, p.y)) < 9 }) { print("TROUBLE the way leaves the router's at \(axis(SIMD2(p.x, p.y)))") }
        line = (bent ?? r.points.map { SIMD3($0.x, $0.y, $0.level) }).map { SIMD3($0.x, $0.y, low + (top(SIMD2($0.x, $0.y)) - low) * min(1, max(0, $0.z + 1))) }
        lengths = zip(line.dropFirst(), line).reduce(into: [0]) { $0.append($0.last! + simd_distance($1.0, $1.1)) }

        // What is open, and all floors down there: they go on under what is not.
        typealias Ring = [SIMD2<Double>]
        func isIn(_ p: SIMD2<Double>, _ r: Ring) -> Bool {
            var odd = false, b = r[r.count - 1]
            for a in r { if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { odd.toggle() }; b = a }
            return odd
        }
        func cut(_ r: Ring) -> Ring { clip(r) { axis($0).x - w.until } }
        func clip(_ r: Ring, _ side: (SIMD2<Double>) -> Double) -> Ring {
            var out: Ring = []
            for (a, b) in zip(r, r.dropFirst() + r.prefix(1)) {
                let s = side(a), t = side(b)
                if s <= 0 { out.append(a) }
                if (s < 0) != (t < 0), s != t { out.append(a + (b - a) * (s / (s - t))) }
            }
            return out
        }
        func isNear(_ r: Ring) -> Bool { r.contains { let q = axis($0); return q.x > -90 && q.x < 130 && q.y > -80 && q.y < 110 } }
        let floors = m.areas.filter { $0.level == -1 && ($0.kind == .floor || $0.kind == .platform) && $0.ring.count > 2 && isNear($0.ring) }
        let shops = m.areas.filter { $0.level == -1 && $0.kind == .room && $0.ring.count > 2 && isNear($0.ring) }.map(\.ring)
        // (those the way goes through)
        let walked = floors.filter { f in r.points.contains { $0.level == -1 && isIn($0.xy, f.ring) } || (axis(f.ring[0]).x > -40 && f.ring.count < 8) }
        func leads(_ c: Station3D.Connector) -> Bool {
            guard c.line.count > 1, c.line.contains(where: { $0.level == 0 }), c.line.allSatisfy({ axis($0.xy).x < w.until }), let i = c.line.firstIndex(where: { $0.level == -1 }) else { return false }
            // (a step on from its foot one is in what is open)
            let foot = c.line[i].xy, before = c.line[i == 0 ? 1 : i - 1].xy, on = foot + simd_normalize(foot - before) * 0.5
            return walked.contains { isIn(on, $0.ring) }
        }
        let stairs = m.connectors.filter(leads)
        func sides(_ c: Station3D.Connector) -> (left: Ring, right: Ring) {
            let p = c.line.map(\.xy), half = max(1, c.width) / 2 + 0.15
            var l: Ring = [], q: Ring = []
            for i in p.indices {
                let next: SIMD2<Double> = p[min(p.count - 1, i + 1)], last: SIMD2<Double> = p[max(0, i - 1)], d = simd_normalize(next - last), n = SIMD2<Double>(-d.y, d.x) * half
                l.append(p[i] + n); q.append(p[i] - n)
            }
            return (l, q)
        }
        let wells: [Ring] = stairs.map { let s = sides($0); return s.left + s.right.reversed() }
        // (a passage begins ten metres before the way comes into it: the dead corner behind, under a shop, would be a high wall across the picture)
        let below = zip(line, bent ?? []).filter { $0.1.z == -1 }.map { SIMD2($0.0.x, $0.0.y) }
        func begun(_ r: Ring) -> Ring {
            guard let first = below.filter({ isIn($0, r) }).map({ axis($0).x }).min() else { return r }
            return clip(r) { first - 10.6 - axis($0).x }
        }
        let open: [Ring] = walked.map { cut(begun($0.ring)) }.filter { $0.count > 2 } + wells, under: [Ring] = floors.map { begun($0.ring) }.filter { $0.count > 2 }

        var out: [SIMD4<Float>] = [], hole: [SIMD4<Float>] = []
        func at(_ p: SIMD2<Double>, _ z: Double) -> SIMD3<Double> { SIMD3(p.x, p.y, z) }
        func put(_ p: SIMD3<Double>, _ t: Tone) { out.append(SIMD4(Float(p.x), Float(p.y), Float(p.z - w.top), t.rawValue)) }
        func quad(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>, _ t: Tone) { for p in [a, b, c, a, c, d] { put(p, t) } }
        func ears(_ given: Ring) -> [Ring] {
            var r = given.indices.filter { simd_distance(given[$0], given[($0 + 1) % given.count]) > 1e-4 }.map { given[$0] }, out: [Ring] = []
            func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
            var area = 0.0
            for (a, b) in zip(r, r.dropFirst() + r.prefix(1)) { area += a.x * b.y - b.x * a.y }
            if area < 0 { r.reverse() }
            while r.count > 3 {
                var found = false
                for i in r.indices {
                    let a = r[(i + r.count - 1) % r.count], b = r[i], c = r[(i + 1) % r.count]
                    guard cross(a, b, c) > -1e-9 else { continue }
                    if r.contains(where: { p in p != a && p != b && p != c && cross(a, b, p) > 1e-9 && cross(b, c, p) > 1e-9 && cross(c, a, p) > 1e-9 }) { continue }
                    out.append([a, b, c]); r.remove(at: i); found = true
                    break
                }
                if !found { break }
            }
            return r.count > 2 ? out + [Array(r.prefix(3))] : out
        }
        for o in open { for t in ears(o) { for p in t { hole.append(SIMD4(Float(p.x), Float(p.y), Float(top(p) + 0.12 - w.top), 0)) } } }
        for f in under { for t in ears(f) { for p in t { put(at(p, low), .floor) } } }
        /// Along an outline, piece by piece: what is on its outer side.
        func round(_ ring: Ring, _ all: [Ring], step: Double = 1, _ piece: (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>, Int) -> Void) {
            var k = 0
            for (a, b) in zip(ring, ring.dropFirst() + [ring[0]]) {
                let long = simd_distance(a, b)
                guard long > 1e-3 else { continue }
                let n = max(1, Int((long / step).rounded())), d = (b - a) / long
                for i in 0..<n {
                    let p = a + (b - a) * (Double(i) / Double(n)), q = a + (b - a) * (Double(i + 1) / Double(n)), mid = (p + q) / 2, side = SIMD2(-d.y, d.x) * 0.2
                    let l = all.contains { isIn(mid + side, $0) }, r = all.contains { isIn(mid - side, $0) }
                    guard l != r else { continue }
                    piece(p, q, l ? -side / 0.2 : side / 0.2, k)
                    k += 1
                }
            }
        }
        let slab = 0.9, glass = 3.0
        for f in under {
            round(f, under) { p, q, outward, k in
                let isShop = shops.contains { isIn((p + q) / 2 + outward * 1.2, $0) }
                if isShop, k % 4 != 0 {
                    quad(at(p, low), at(q, low), at(q, low + 0.25), at(p, low + 0.25), .wall)
                    quad(at(p, low + 0.25), at(q, low + 0.25), at(q, low + glass), at(p, low + glass), .shop)
                    quad(at(p, low + glass), at(q, low + glass), at(q, top(q)), at(p, top(p)), .wall)
                } else { quad(at(p, low), at(q, low), at(q, top(q)), at(p, top(p)), .wall) }
            }
        }
        for o in open {
            round(o, open) { p, q, outward, _ in
                // (a little before the wall below it, or the two would show in turns)
                let near = outward * -0.05
                quad(at(p + near, top(p) - slab), at(q + near, top(q) - slab), at(q + near, top(q) + 0.14), at(p + near, top(p) + 0.14), .slab)
                // (what was cut through, seen from above)
                let wide = 0.28
                quad(at(p, top(p) + 0.14), at(q, top(q) + 0.14), at(q + outward * wide, top(q) + 0.14), at(p + outward * wide, top(p) + 0.14), .rim)
            }
        }
        for c in stairs {
            let s = sides(c), z = c.line.map { low + (top($0.xy) - low) * ($0.level + 1) }
            for ring in [s.left, s.right] { for i in 0..<ring.count - 1 { quad(at(ring[i], min(z[i], z[i + 1])  - 0.3), at(ring[i + 1], min(z[i], z[i + 1]) - 0.3), at(ring[i + 1], z[i + 1] + 0.95), at(ring[i], z[i] + 0.95), .wall) } }
            for i in 0..<c.line.count - 1 {
                let a = (s.left[i], s.right[i], z[i]), b = (s.left[i + 1], s.right[i + 1], z[i + 1]), n = c.kind == "ramp" ? 1 : max(1, Int((abs(b.2 - a.2) / 0.17).rounded()))
                func p(_ k: Double) -> (SIMD2<Double>, SIMD2<Double>) { (a.0 + (b.0 - a.0) * k, a.1 + (b.1 - a.1) * k) }
                if n == 1 { quad(at(a.0, a.2), at(a.1, a.2), at(b.1, b.2), at(b.0, b.2), .tread); continue }
                for k in 0..<n {
                    let f = p(Double(k) / Double(n)), g = p(Double(k + 1) / Double(n)), up = a.2 + (b.2 - a.2) * (Double(k) + (b.2 > a.2 ? 1 : 0)) / Double(n), before = up - abs(b.2 - a.2) / Double(n)
                    quad(at(f.0, up), at(f.1, up), at(g.1, up), at(g.0, up), .tread)
                    let e = b.2 > a.2 ? f : g
                    quad(at(e.0, before), at(e.1, before), at(e.1, up), at(e.0, up), .riser)
                }
            }
        }
        // The hall and its rooms, cut a little over the height of a table, open where the way goes through.
        let steps = zip(line, line.dropFirst()).flatMap { a, b in stride(from: 0, to: 1, by: 0.7 / max(0.7, simd_distance(a, b))).map { SIMD2(a.x, a.y) + SIMD2(b.x - a.x, b.y - a.y) * $0 } }
        func fence(_ ring: Ring, _ high: Double) {
            for (a, b) in zip(ring, ring.dropFirst() + [ring[0]]) {
                let long = simd_distance(a, b), n = max(1, Int((long / 0.5).rounded())), side = long > 0 ? SIMD2(-(b - a).y, (b - a).x) / long * 0.17 : .zero
                for i in 0..<n {
                    let p = a + (b - a) * (Double(i) / Double(n)), q = a + (b - a) * (Double(i + 1) / Double(n)), mid = (p + q) / 2
                    if steps.contains(where: { simd_distance($0, mid) < 2.6 }) || open.contains(where: { isIn(mid, $0) }) { continue }
                    let z = top(mid), h = z + high
                    for s in [side, -side] { quad(at(p + s, z - 0.4), at(q + s, z - 0.4), at(q + s, h), at(p + s, h), .wall) }
                    quad(at(p + side, h), at(q + side, h), at(q - side, h), at(p - side, h), .rim)
                }
            }
        }
        for a in m.areas where a.level == 0 && a.kind == .floor && a.ring.count > 2 && isNear(a.ring) {
            for t in ears(a.ring) { for p in t { put(at(p, top(p) + 0.1), .hall) } }
            fence(a.ring, 1.2)
        }
        for a in m.areas where a.level == 0 && a.kind == .room && a.ring.count > 2 && isNear(a.ring) {
            let mid = a.ring.reduce(SIMD2<Double>(), +) / Double(a.ring.count)
            guard axis(mid).x < 0, !open.contains(where: { o in isIn(mid, o) || a.ring.contains { isIn($0, o) } }) else { continue }
            for t in ears(a.ring) { for p in t { put(at(p, top(p) + 0.16), .room) } }
            fence(a.ring, 1.2)
        }
        (count, masked) = (out.count, hole.count)
        guard let c = device.makeBuffer(bytes: out, length: out.count * 16, options: .storageModeShared), let h = device.makeBuffer(bytes: hole, length: hole.count * 16, options: .storageModeShared), let s = Self.sign(w.platform, device) else { return nil }
        (corners, mask, sign) = (c, h, s)

        let l = try device.makeLibrary(source: Self.source, options: nil)
        func pipeline(_ v: String, _ f: String?, _ colour: MTLPixelFormat) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            (d.vertexFunction, d.fragmentFunction) = (l.makeFunction(name: v), f.flatMap { l.makeFunction(name: $0) })
            (d.colorAttachments[0].pixelFormat, d.depthAttachmentPixelFormat) = (colour, .depth32Float)
            return try device.makeRenderPipelineState(descriptor: d)
        }
        (draws, hides, joins) = (try pipeline("cutVertex", "cutFragment", .rgba16Float), try pipeline("cutVertex", nil, .invalid), try pipeline("joinVertex", "joinFragment", .rgba16Float))
        func depth(_ f: MTLCompareFunction) -> (any MTLDepthStencilState)? { let d = MTLDepthStencilDescriptor(); (d.depthCompareFunction, d.isDepthWriteEnabled) = (f, true); return device.makeDepthStencilState(descriptor: d) }
        guard let n = depth(.greater), let a = depth(.always) else { return nil }
        (nearest, always) = (n, a)
    }

    /// The sign as `MapIcon.board` draws it, three pixels a point.
    private static func sign(_ label: String, _ device: any MTLDevice) -> (any MTLTexture)? {
        let n = 144, k = 3.0, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: false)
        guard let t = device.makeTexture(descriptor: d), let g = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let font = CTFontCreateUIFontForLanguage(.system, 17 * k, nil).flatMap { CTFontCreateCopyWithSymbolicTraits($0, 0, nil, .traitBold, .traitBold) } ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 17 * k, nil)
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [kCTFontAttributeName as NSAttributedString.Key: font, kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 1, green: 1, blue: 1, alpha: 1)]))
        let box = CTLineGetBoundsWithOptions(text, .useGlyphPathBounds), wide = max(28 * k, Double(box.width) + 18 * k), c = Double(n) / 2, r = CGRect(x: c - wide / 2, y: c - 14 * k, width: wide, height: 28 * k)
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -k), blur: 3 * k, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        g.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); g.addPath(CGPath(roundedRect: r, cornerWidth: 6 * k, cornerHeight: 6 * k, transform: nil)); g.fillPath()
        g.restoreGState()
        g.setFillColor(CGColor(red: 0x15 / 255, green: 0x15 / 255, blue: 0x15 / 255, alpha: 1)); g.addPath(CGPath(roundedRect: r.insetBy(dx: k, dy: k), cornerWidth: 5 * k, cornerHeight: 5 * k, transform: nil)); g.fillPath()
        g.textPosition = CGPoint(x: c - Double(box.midX), y: c - Double(box.midY))
        CTLineDraw(text, g)
        guard let data = g.data else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: data, bytesPerRow: n * 4)
        return t
    }

    // MARK: The way

    /// The place so many metres along the way.
    func place(_ s: Double) -> SIMD3<Double> {
        let s = min(max(0, s), lengths.last!), i = min(line.count - 2, max(0, (lengths.lastIndex { $0 <= s } ?? 0))), d = lengths[i + 1] - lengths[i]
        return d > 0 ? line[i] + (line[i + 1] - line[i]) * ((s - lengths[i]) / d) : line[i]
    }

    /// `Sign` in the shader of `TourFilmFinish`: where it is in the finished picture (pixels), its size there, what it is (0 a dot of the line, 1 an arrow, half more: one already walked past, 2 the cone, 3 the traveller, 4 the sign); which way it points, 1 / metres away, how strong.
    struct Sign { var at: SIMD4<Float>, more: SIMD4<Float> }

    /// - Parameters:
    ///   - pixels: of the picture the world is drawn into, `down` times as large as the film's, which has nothing of `aside` at its sides
    func signs(_ t: Double, _ f: WorldFrame, pixels: SIMD2<Double>, aside: Double, down: Double) -> [Sign] {
        // (the film is twice as many points wide as a phone: three of its pixels are one point of the phone's)
        let point = 3.0
        func see(_ p: SIMD3<Double>) -> (at: SIMD2<Double>, away: Double)? {
            let q = SIMD3<Float>(f.metres(frame.place(SIMD2(p.x, p.y)), height: p.z) - f.eye), c = f.clip * SIMD4(q, 1)
            guard c.w > 1.5 else { return nil }
            let uv = SIMD2(Double(c.x / c.w), Double(-c.y / c.w)) * 0.5 + 0.5
            return ((uv * pixels - SIMD2(aside, 0)) / down, Double(c.w))
        }
        let whole = lengths.last!, here = min(whole, max(0, FilmTrack.key(walk.front, t, isEven: true)[0]))
        let middle = see(place(here))?.away ?? 60
        func toward(_ s: Double, _ reach: Double) -> SIMD2<Double> {
            let a = place(max(0, s - reach)), b = place(min(whole, s + reach)), m = (a + b) / 2
            var d = b - a; d /= max(simd_length(d), 1e-6)
            guard let p = see(m - d * 0.5), let q = see(m + d * 0.5) else { return SIMD2(0, -1) }
            return simd_normalize(q.at - p.at + SIMD2(1e-9, 0))
        }
        var out: [Sign] = []
        func add(_ s: Double, _ kind: Float, _ size: Double, _ way: SIMD2<Double> = SIMD2(0, -1), up: Double = 0.18, strong: Double = 1) {
            guard let p = see(place(s) + SIMD3(0, 0, up)), p.at.x > -200, p.at.x < pixels.x / down + 200, p.at.y > -200, p.at.y < pixels.y / down + 200 else { return }
            out.append(Sign(at: SIMD4(Float(p.at.x), Float(p.at.y), Float(size * point * (kind == 0 ? min(1.25, max(0.55, middle / p.away)) : 1)), kind + (kind < 2 && s < here ? 0.5 : 0)), more: SIMD4(Float(way.x), Float(way.y), Float(1 / p.away), Float((kind < 2 && s < here ? 0.35 : 1) * strong))))
        }
        // (as far from each other as in the app, but the same all along the shot: they do not wander)
        let period = Self.period, each = Self.period * 8
        func soft(_ x: Double, _ from: Double, _ to: Double) -> Double { let u = min(1, max(0, (x - from) / (to - from))); return u * u * (3 - 2 * u) }
        /// Points between two places that are so many metres from each other there.
        func apart(_ s: Double, _ metres: Double) -> Double {
            guard let p = see(place(s)), let a = see(place(s - 2)), let b = see(place(s + 2)) else { return 0 }
            return (simd_distance(a.at, p.at) + simd_distance(p.at, b.at)) / 4 * metres / point
        }
        // (an arrow at each eighth dot, further off at each sixteenth or thirty-second: in the picture they are about as far from each other everywhere, and none wanders)
        let mine = see(place(here))?.at
        var arrows: [(s: Double, at: SIMD2<Double>, strong: Double)] = []
        for (i, s) in stride(from: each * 0.75, through: whole - 1, by: each).enumerated() {
            guard let p = see(place(s)) else { continue }
            let strong = soft(apart(s, each) * (i % 2 == 1 ? 1 : i % 4 == 2 ? 2 : 4), 34, 44) * soft(mine.map { simd_distance($0, p.at) / point } ?? 99, 20, 28)
            if strong > 0.02 { arrows.append((s, p.at, strong)) }
        }
        // (dots stay dots: far off only each second, fourth or eighth is left, before they run together into a line)
        for (i, s) in stride(from: 0, through: whole, by: period).enumerated() {
            let many = i % 2 == 1 ? 1.0 : i % 4 == 2 ? 2 : i % 8 == 4 ? 4 : 8, wide = 2 * 4.2 * min(1.25, max(0.55, middle / (see(place(s))?.away ?? middle)))
            var strong = soft(apart(s, period) * many / wide, 1.25, 1.5)
            // (none looks out from under an arrow)
            if let p = see(place(s)) { for a in arrows { strong *= 1 - a.strong * (1 - soft(simd_distance(a.at, p.at) / point, 9, 12.5)) } }
            if strong > 0.02 { add(s, 0, 4.2, strong: strong) }
        }
        for a in arrows { add(a.s, 1, 8, toward(a.s, 0.6), strong: a.strong) }
        add(here, 2, 48, toward(here, 2.5))
        if let p = see(SIMD3(axis.back(SIMD2(walk.sign[0], walk.sign[1])), walk.top + walk.sign[2])) { out.append(Sign(at: SIMD4(Float(p.at.x), Float(p.at.y), 72, 4), more: SIMD4(0, -1, Float(1 / p.away), 1))) }
        add(here, 3, 11)
        return out
    }
    private static let period = 1.3

    // MARK: Drawn

    private var targets: [ObjectIdentifier: (colour: any MTLTexture, depth: any MTLTexture, mask: any MTLTexture, whole: any MTLTexture, away: any MTLTexture)] = [:]
    private struct View { var clip: simd_float4x4, at: SIMD4<Float>, sun: SIMD4<Float>, back: simd_float4x4, far: SIMD4<Float> }

    /// The world of one picture with the station cut open in it.
    func open(_ p: WorldPicture, _ c: any MTLCommandBuffer) -> (picture: any MTLTexture, away: any MTLTexture)? {
        guard let f = p.renderer.frame, let (_, away) = p.renderer.drawing else { return nil }
        let id = ObjectIdentifier(p), w = p.picture.width, h = p.picture.height
        if targets[id] == nil {
            func texture(_ f: MTLPixelFormat) -> (any MTLTexture)? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
                (d.usage, d.storageMode) = ([.renderTarget, .shaderRead], .private)
                return device.makeTexture(descriptor: d)
            }
            guard let a = texture(.rgba16Float), let b = texture(.depth32Float), let k = texture(.depth32Float), let d = texture(.rgba16Float), let e = texture(.depth32Float) else { return nil }
            targets[id] = (a, b, k, d, e)
        }
        guard let t = targets[id] else { return nil }
        // (its own metres to those round the eye)
        let zero = f.metres(frame.place(.zero), height: walk.top) - f.eye, k = f.metres(frame.place(SIMD2(1000, 0)), height: walk.top).x - f.metres(frame.place(.zero), height: walk.top).x
        var v = View(clip: f.clip, at: SIMD4(SIMD3<Float>(zero), Float(k / 1000)), sun: SIMD4(p.renderer.context.look.sun, p.renderer.context.look.isDark ? 1 : 0), back: f.clip.inverse, far: SIMD4(Float(axis.along.x), Float(axis.along.y), Float(walk.fades?[0] ?? 1e6), Float(walk.fades?[1] ?? 2e6)))
        func pass(_ colour: (any MTLTexture)?, _ depth: any MTLTexture, _ body: (any MTLRenderCommandEncoder) -> Void) {
            let d = MTLRenderPassDescriptor()
            if let colour { d.colorAttachments[0].texture = colour; d.colorAttachments[0].loadAction = .clear; d.colorAttachments[0].storeAction = .store }
            (d.depthAttachment.texture, d.depthAttachment.loadAction, d.depthAttachment.storeAction, d.depthAttachment.clearDepth) = (depth, .clear, .store, 0)
            guard let e = c.makeRenderCommandEncoder(descriptor: d) else { return }
            e.setVertexBytes(&v, length: MemoryLayout<View>.stride, index: 0)
            e.setFragmentBytes(&v, length: MemoryLayout<View>.stride, index: 0)
            body(e)
            e.endEncoding()
        }
        pass(nil, t.mask) { e in
            e.setRenderPipelineState(hides); e.setDepthStencilState(nearest); e.setVertexBuffer(mask, offset: 0, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: masked)
        }
        pass(t.colour, t.depth) { e in
            e.setRenderPipelineState(draws); e.setDepthStencilState(nearest); e.setVertexBuffer(corners, offset: 0, index: 1); e.setFragmentTexture(t.mask, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
        }
        pass(t.whole, t.away) { e in
            e.setRenderPipelineState(joins); e.setDepthStencilState(always)
            for (i, x) in [p.picture, away, t.colour, t.depth, t.mask].enumerated() { e.setFragmentTexture(x, index: i) }
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        return (t.whole, t.away)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct View { float4x4 clip; float4 at, sun; float4x4 back; float4 far; };
    struct Out { float4 at [[position]]; float3 p; int tone [[flat]]; };
    vertex Out cutVertex(uint i [[vertex_id]], constant View& v [[buffer(0)]], device const float4* corners [[buffer(1)]]) {
        Out o;
        float4 c = corners[i];
        o.p = float3(c.xy * v.at.w, c.z) + v.at.xyz;
        o.at = v.clip * float4(o.p, 1);
        o.tone = int(c.w + 0.5);
        return o;
    }
    fragment float4 cutFragment(Out in [[stage_in]], constant View& v [[buffer(0)]], depth2d<float> mask [[texture(0)]]) {
        // (the floor of the street has a hole where one looks down)
        if (in.tone >= 7 && mask.read(uint2(in.at.xy)) > 0) discard_fragment();
        // floor, wall, shop, slab, tread, riser, rim, hall, room
        const float3 day[] = {float3(0.93, 0.925, 0.91), float3(0.965), float3(0.76, 0.81, 0.84), float3(0.74, 0.75, 0.76), float3(0.95), float3(0.80), float3(0.42, 0.46, 0.49), float3(0.885, 0.915, 0.925), float3(0.80, 0.84, 0.86)};
        const float3 night[] = {float3(0.375, 0.365, 0.345), float3(0.33, 0.325, 0.31), float3(0.42, 0.37, 0.31), float3(0.17, 0.175, 0.18), float3(0.42, 0.41, 0.39), float3(0.27, 0.265, 0.26), float3(0.52, 0.55, 0.57), float3(0.215, 0.235, 0.245), float3(0.27, 0.285, 0.295)};
        float3 n = normalize(cross(dfdx(in.p), dfdy(in.p)));
        if (dot(n, in.p) > 0) n = -n;
        float3 c = v.sun.w > 0 ? night[in.tone] : day[in.tone];
        float light = 0.90 + 0.10 * saturate(dot(n, v.sun.xyz)) + 0.02 * n.z;
        return float4(c * light, 1);
    }
    vertex float4 joinVertex(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0.5, 1); }
    struct Join { float4 c [[color(0)]]; float z [[depth(any)]]; };
    fragment Join joinFragment(float4 at [[position]], constant View& v [[buffer(0)]], texture2d<float> picture [[texture(0)]], depth2d<float> away [[texture(1)]], texture2d<float> own [[texture(2)]], depth2d<float> deep [[texture(3)]], depth2d<float> mask [[texture(4)]]) {
        uint2 g = uint2(at.xy);
        Join o;
        o.c = float4(picture.read(g).rgb, 1);
        o.z = away.read(g);
        float d = deep.read(g), k = mask.read(g);
        // (rails and platforms count as a little nearer than they are; what stands up to 8 m nearer on the open part is gone, too)
        bool isOpen = k > 0 && (o.z <= 0 || 1 / o.z > 1 / k - 8);
        if (isOpen || d > o.z) { if (d > 0) { o.c = float4(own.read(g).rgb, 1); o.z = d; } }
        // (behind the platforms nothing is left of the town: the picture is calm where the words stand)
        float2 xy = at.xy / float2(picture.get_width(), picture.get_height()) * 2 - 1;
        float4 p = v.back * float4(xy.x, -xy.y, max(o.z, 1e-6), 1);
        float f = o.z > 0 ? smoothstep(v.far.z, v.far.w, dot(p.xy / p.w - v.at.xy, v.far.xy)) : 1;
        if (v.far.z < 1e5) { o.c.rgb = mix(o.c.rgb, v.sun.w > 0 ? float3(0.155, 0.16, 0.168) : float3(0.93, 0.94, 0.945), f); if (f > 0.97) o.z = 0; }
        return o;
    }
    """
}

extension FilmWalk {
    /// What stands over the cut is not there: roofs, decks, masts. And nothing stands on the opening itself.
    nonisolated static func clears(_ clear: [Double], axis: FilmAxis, origin: LocalFrame) -> @Sendable (inout WorldStationPlan, LocalFrame) -> Void {
        { plan, frame in
            func isIn(_ p: SIMD3<Float>) -> Bool {
                let q = axis(origin.metres(frame.place(SIMD2(Double(p.x), Double(p.y)))))
                return q.x > clear[0] && q.x < clear[1] && q.y > clear[2] && q.y < clear[3]
            }
            func middle(_ p: [SIMD3<Float>]) -> SIMD3<Float> { p.reduce(SIMD3<Float>(), +) / Float(max(1, p.count)) }
            plan.bodies.removeAll { isIn(middle($0.points)) }
            plan.decks.removeAll { $0.line.contains(where: isIn) }
            plan.masts.removeAll { isIn($0.at) }
            plan.piers.removeAll { isIn($0.at) }
            plan.things.removeAll { isIn($0.at) }
            plan.lifts.removeAll { isIn($0.at) }
            plan.flights.removeAll { isIn(middle($0.line)) }
            plan.platforms.removeAll { p in p.rings.first.map { middle($0).z > 2.5 && isIn(middle($0)) } ?? false }
        }
    }
}
