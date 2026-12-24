import CoreGraphics
import CoreLocation
import Foundation
import simd

/// The sign at a name's place: swisstopo's spots for towns (discs on each other), or the line up from a summit.
nonisolated enum NameSign {
    /// From the largest to the smallest: how wide each disc is, points, and whether it has the colour of the letters or of the ground.
    /// - Parameter spot: swisstopo's name for it ("circle_dark_grey_8"); nil: it is a sign of another kind.
    static func discs(_ spot: String) -> [(size: Double, isLine: Bool)]? {
        guard spot.hasPrefix("dot_") || spot.hasPrefix("circle_"), let n = spot.split(separator: "_").last.flatMap({ Double($0) }) else { return nil }
        guard spot.contains("circle") else { return [(n, true)] }
        if spot.hasPrefix("circle_circle") { return [(n, true), (n - 2.5, false), (n - 5, true), (n - 7.5, false)] }
        return [(n, true), (n - 2.5, false)] + (spot.hasPrefix("dot_circle") ? [(n - 5.5, true)] : [])
    }

    /// How far a summit's name stands above it.
    static let line = 14.0
}

/// A name with the sign at its place, in one picture: how large it is and where it can stand. Its pixels are made only for one that is shown.
nonisolated struct NamePicture: Sendable {
    /// What makes two pictures the same.
    struct Key: Hashable, Sendable { var text: String, look: NameLook, stand: NameStand, kind: NameStyle.Kind, isDark: Bool }

    let key: Key
    private let writing: NameWriting
    /// Points from the place, to the right and down: the picture's upper left corner, and that of the letters in it.
    let corner: SIMD2<Double>
    private let text: SIMD2<Int>
    let width: Int, height: Int
    /// The sign, points from the place.
    let sign: CGRect
    /// How much lower than its place it can stand, the best first, and what the name covers there.
    let lower: [Double], places: [CGRect]

    /// Pixels a point: as sharp as the sharpest phone.
    static let scale = 3.0
    var size: SIMD2<Double> { SIMD2(Double(width), Double(height)) / Self.scale }

    /// nil: nothing of it can be written.
    init?(_ key: Key, glyph: (UInt32) -> NameGlyphs.Glyph?) {
        let w = NameWriting(key.text, key.look, glyph: glyph), edge = w.edge, stand = key.stand
        guard w.width > 2 * edge, w.height > 2 * edge else { return nil }
        // (the anchor is one of the text's box, the halo is round it)
        var at = stand.moved - stand.anchor * SIMD2(w.width - 2 * edge, w.height - 2 * edge) - edge, sign = CGRect(x: -0.5, y: -0.5, width: 1, height: 1), hasSign = false
        if key.kind == .peak {
            (sign, hasSign) = (CGRect(x: -1.5, y: -NameSign.line, width: 3, height: NameSign.line), true)
            at = SIMD2(-w.width / 2, -NameSign.line - w.height + edge)
        } else if let n = stand.spot.flatMap(NameSign.discs)?.first?.size {
            (sign, hasSign) = (CGRect(x: -n / 2, y: -n / 2, width: n, height: n), true)
        }
        // (a pixel of nothing all round: what is drawn a little off reads no neighbour)
        let k = Self.scale, wide = Int((w.width * k).rounded(.up)), high = Int((w.height * k).rounded(.up))
        func before(_ a: Double, _ b: Double) -> Int { 1 + (hasSign ? max(0, Int(((a - b) * k).rounded(.up))) : 0) }
        func after(_ n: Int, _ a: Double, _ b: Double) -> Int { 1 + (hasSign ? max(n, Int(((b - a) * k).rounded(.up))) : n) }
        text = SIMD2(before(at.x, sign.minX), before(at.y, sign.minY))
        width = text.x + after(wide, at.x, sign.maxX)
        height = text.y + after(high, at.y, sign.maxY)
        corner = at - SIMD2(Double(text.x), Double(text.y)) / k
        // (a quarter's name stands somewhere in its middle: a little higher or lower it still does, and a stop's dot has room)
        lower = stand.spot == nil && [.place, .area, .water, .street].contains(key.kind) ? [0, -13, 13] : [0]
        // (the halo may lie over another's, as on the flat map)
        places = lower.map { CGRect(x: at.x + edge, y: at.y + edge + $0, width: w.width - 2 * edge, height: w.height - 2 * edge) }
        (self.key, writing, self.sign) = (key, w, sign)
    }

    /// Red, green, blue, alpha, multiplied by it.
    func pixels() -> [UInt8] {
        let p = writing.pixels(scale: Self.scale), k = Self.scale, ink = SIMD4(key.look.ink.x, key.look.ink.y, key.look.ink.z, 1)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<p.height {
            let to = ((y + text.y) * width + text.x) * 4, from = y * p.width * 4
            out.replaceSubrange(to..<to + p.width * 4, with: p.bytes[from..<from + p.width * 4])
        }
        /// Lays a colour over what is there, as much of it as a pixel is covered.
        func paint(_ r: CGRect, _ colour: SIMD4<Float>, _ covered: (SIMD2<Double>) -> Double) {
            let low = (SIMD2(r.minX, r.minY) - corner) * k, high = (SIMD2(r.maxX, r.maxY) - corner) * k
            for y in max(0, Int(low.y) - 1)..<min(height, Int(high.y) + 2) {
                for x in max(0, Int(low.x) - 1)..<min(width, Int(high.x) + 2) {
                    let a = Float(min(1, max(0, covered(SIMD2(Double(x) + 0.5, Double(y) + 0.5) + corner * k)))), i = (y * width + x) * 4
                    guard a > 0 else { continue }
                    let under = SIMD4<Float>(Float(out[i]), Float(out[i + 1]), Float(out[i + 2]), Float(out[i + 3])), c = colour * 255 * a + under * (1 - a) + 0.5
                    for j in 0..<4 { out[i + j] = UInt8(min(255, c[j])) }
                }
            }
        }
        func disc(_ c: SIMD2<Double>, _ size: Double, _ colour: SIMD4<Float>) {
            paint(CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size), colour) { size / 2 * k - simd_length($0 - c * k) + 0.5 }
        }
        if key.kind == .peak {
            // (a point wide, whatever pixels it lies on)
            paint(CGRect(x: -0.5, y: sign.minY, width: 1, height: sign.height), ink) { p in
                func share(_ v: Double, _ low: Double, _ high: Double) -> Double { max(0, min(v + 0.5, high * k) - max(v - 0.5, low * k)) }
                return share(p.x, -0.5, 0.5) * share(p.y, -NameSign.line, 0)
            }
            disc(SIMD2(0, -1.5), 3, ink)
        } else if let discs = key.stand.spot.flatMap(NameSign.discs) {
            let ground: SIMD4<Float> = key.isDark ? SIMD4(21, 21, 21, 255) / 255 : SIMD4(1, 1, 1, 1)
            // (on the pictures from above the letters are white, the rings black on white)
            let line: SIMD4<Float> = key.stand.spot?.contains("black") == true ? SIMD4(48, 48, 48, 255) / 255 : ink
            for d in discs { disc(.zero, d.size, d.isLine ? line : ground) }
        }
        return out
    }
}

/// Where the pictures lie in the one all names are drawn from: rows of about equal height, filled from the left.
nonisolated struct NameAtlas: Sendable {
    struct Spot: Sendable, Equatable { var x: Int, y: Int, width: Int, height: Int }
    private struct Row { var span: Range<Int>, places: RangeAllocator }
    let width: Int, height: Int
    private var free: RangeAllocator, rows: [Row] = []

    init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
        free = RangeAllocator(size: height, alignment: 8)
    }

    /// nil: there is no room for it.
    mutating func take(_ w: Int, _ h: Int) -> Spot? {
        func into(_ limit: Int) -> Spot? {
            for i in rows.indices.filter({ rows[$0].span.count >= h && rows[$0].span.count <= limit }).sorted(by: { rows[$0].span.count < rows[$1].span.count }) {
                if let r = rows[i].places.take(w) { return Spot(x: r.lowerBound, y: rows[i].span.lowerBound, width: w, height: h) }
            }
            return nil
        }
        if let s = into(h + h / 4 + 8) { return s }
        if w <= width, let span = free.take(h) {
            rows.append(Row(span: span, places: RangeAllocator(size: width, alignment: 4)))
            return into(span.count)
        }
        return into(height)
    }

    mutating func give(_ s: Spot) {
        guard let i = rows.firstIndex(where: { $0.span.lowerBound == s.y }) else { return }
        rows[i].places.give(s.x..<s.x + rows[i].places.rounded(s.width))
        if rows[i].places.used == 0 { free.give(rows.remove(at: i).span) }
    }
}

/// A sign of the map's own that names keep clear of: a stop's dot, or its name.
nonisolated struct WorldSign: Sendable, Equatable {
    var at: CLLocationCoordinate2D
    /// Points from its place.
    var area: CGRect
    static func == (a: Self, b: Self) -> Bool { a.at.latitude == b.at.latitude && a.at.longitude == b.at.longitude && a.area == b.area }
}

/// Which names of the ground have room, seen from where the camera is.
nonisolated enum NameBoard {
    struct Name {
        var at: CLLocationCoordinate2D, sign: CGRect, places: [CGRect]
        /// Which way it lies on the ground (`WorldName.along`): it has only its first place then.
        var along: Double?
        /// Which place it is at now.
        var stays: Int?
    }
    /// Metres above the ground at which a name has to be seen to be there.
    static let stands = 12.0
    /// Points beyond the screen's edge names are laid out in.
    private static let beyond = 60.0

    /// - Parameters:
    ///   - names: the most important first
    ///   - labels: the vehicles', points of the screen: names give way to them
    ///   - reserved: points of the screen that no name gets
    /// - Returns: for each the place it goes to, nil: it has no room, land is in front of it, or there are enough
    static func place(_ names: [Name], beside signs: [WorldSign], labels: [CGRect], reserved: [CGRect] = [], _ f: WorldFrame, land: (CLLocationCoordinate2D) -> Double?) -> [Int?] {
        let seen = CGRect(origin: .zero, size: f.size).insetBy(dx: -beyond, dy: -beyond)
        func point(_ c: CLLocationCoordinate2D) -> CGPoint? { f.point(f.metres(c, height: land(c) ?? f.shift)).flatMap { seen.contains($0) ? $0 : nil } }
        var layout = MapLabelLayout(from: seen.origin, taken: labels), out = [Int?](repeating: nil, count: names.count)
        for r in reserved { layout.stands(r, -1) }
        for s in signs { if let p = point(s.at) { layout.stands(s.area.offsetBy(dx: p.x, dy: p.y), -1) } }
        for (i, n) in names.enumerated() {
            if layout.isFull { break }
            guard let p = point(n.at), !f.hides(n.at, above: stands, land: land) else { continue }
            if let along = n.along {
                let pieces = lying(n.places[0], along, at: f.metres(n.at, height: land(n.at) ?? f.shift), f)
                if !pieces.isEmpty, layout.fit(pieces: pieces, isShown: n.stays != nil, i) { out[i] = 0 }
                continue
            }
            func here(_ r: CGRect) -> CGRect { r.offsetBy(dx: p.x, dy: p.y) }
            out[i] = layout.fit(.init(priority: 0, icon: here(n.sign), places: n.places.map(here), isShown: n.stays != nil, isOne: true, stays: n.stays), i)
        }
        return out
    }

    /// What a name that lies on the ground covers of the screen, in pieces about as long as they are high (as `nameVertex` draws it).
    private static func lying(_ r: CGRect, _ along: Double, at p: SIMD3<Double>, _ f: WorldFrame) -> [CGRect] {
        let metre = 1 / f.points(at: p), way = SIMD3(cos(along), sin(along), 0) * metre
        guard let here = f.point(p), let next = f.point(p + way) else { return [] }
        let d = next.x < here.x ? -way : way, down = SIMD3(d.y, -d.x, 0), n = max(1, Int((r.width / r.height).rounded())), long = r.width / Double(n)
        return (0..<n).compactMap { k in
            let x = r.minX + Double(k) * long
            let corners = [(x, r.minY), (x + long, r.minY), (x, r.maxY), (x + long, r.maxY)].compactMap { f.point(p + d * $0.0 + down * $0.1) }
            guard corners.count == 4 else { return nil }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }
}
