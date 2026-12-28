import Foundation

/// The letters of one typeface, 256 of them, as swisstopo's map has them: each a small picture that says how far every point is from the letter's edge.
nonisolated struct NameGlyphs: Sendable {
    enum Failure: Error { case damaged }
    struct Glyph: Sendable { var width = 0, height = 0, left = 0, top = 0, advance = 0, bits: [UInt8] = [] }

    private(set) var glyphs: [UInt32: Glyph] = [:]
    /// The size the pictures are made for, and the margin round each.
    static let em = 24.0, margin = 3
    /// No letter is larger, or further from its place, than this.
    private static let most = 128

    init(_ data: Data) throws {
        var all = Reader(Array(data))
        while let (field, kind) = try all.tag() {
            guard field == 1, kind == 2 else { try all.skip(kind); continue }
            var stack = Reader(try all.bytes())
            while let (field, kind) = try stack.tag() {
                guard field == 3, kind == 2 else { try stack.skip(kind); continue }
                var r = Reader(try stack.bytes()), g = Glyph(), id: UInt32 = 0
                func signed(_ v: UInt64)
                    -> Int
                {
                    Int(Int32(truncatingIfNeeded: v >> 1) ^ -Int32(truncatingIfNeeded: v & 1))
                }
                while let (field, kind) = try r.tag() {
                    switch (field, kind) {
                    case (1, 0): id = UInt32(truncatingIfNeeded: try r.number())
                    case (2, 2): g.bits = Array(try r.bytes())
                    case (3, 0): g.width = Int(truncatingIfNeeded: try r.number() & 0xffff)
                    case (4, 0): g.height = Int(truncatingIfNeeded: try r.number() & 0xffff)
                    case (5, 0): g.left = signed(try r.number())
                    case (6, 0): g.top = signed(try r.number())
                    case (7, 0): g.advance = Int(truncatingIfNeeded: try r.number() & 0xffff)
                    default: try r.skip(kind)
                    }
                }
                guard g.bits.isEmpty || g.bits.count == (g.width + 2 * Self.margin) * (g.height + 2 * Self.margin),
                      max(g.width, g.height, abs(g.left), abs(g.top), g.advance) <= Self.most
                else { throw Failure.damaged }
                glyphs[id] = g
            }
        }
    }

    private struct Reader {
        private let b: ArraySlice<UInt8>
        private var at: Int
        init(_ b: [UInt8]) {
            self.init(b[...])
        }
        init(_ b: ArraySlice<UInt8>) {
            (self.b, at) = (b, b.startIndex)
        }
        mutating func number() throws -> UInt64 {
            var out: UInt64 = 0, shift: UInt64 = 0
            while at < b.endIndex, shift < 64 {
                let v = b[at]
                at += 1
                out |= UInt64(v & 0x7f) << shift
                if v < 0x80 { return out }
                shift += 7
            }
            throw Failure.damaged
        }
        mutating func tag() throws -> (field: UInt64, kind: UInt64)? {
            if at >= b.endIndex { return nil }
            let v = try number()
            return (v >> 3, v & 7)
        }
        mutating func bytes() throws -> ArraySlice<UInt8> {
            let n = try number()
            guard n <= UInt64(b.endIndex - at) else { throw Failure.damaged }
            defer { at += Int(n) }
            return b[at ..< at + Int(n)]
        }
        mutating func skip(_ kind: UInt64) throws {
            switch kind {
            case 0: _ = try number()
            case 1, 5:
                let n = kind == 1 ? 8 : 4
                guard n <= b.endIndex - at else { throw Failure.damaged }
                at += n
            case 2: _ = try bytes()
            default: throw Failure.damaged
            }
        }
    }
}

/// A name written with those letters: its lines, and its picture. As MapLibre writes it, so that both are the same.
nonisolated struct NameWriting: Sendable {
    private struct Placed { var glyph: NameGlyphs.Glyph, x: Double, y: Double, scale: Double }
    private let look: NameLook
    private var placed: [Placed] = []
    /// Points, with the halo.
    let width: Double, height: Double
    /// The halo's part of it, on each side.
    let edge: Double

    /// The pictures of letters a text needs, by their number: 256 letters each.
    static func ranges(_ text: String) -> Set<Int> {
        Set(text.precomposedStringWithCanonicalMapping.unicodeScalars.lazy.filter { $0 != "\n" }.flatMap { [
            $0.value,
            plain($0)
        ].compactMap { $0.map { Int($0 >> 8) } } })
    }

    /// What stands for a letter the typefaces do not have. (They have all of Latin-1 and Latin Extended-A.) nil: nothing does.
    private static func plain(_ c: Unicode.Scalar) -> UInt32? {
        switch c.value {
        case ..<0x180: nil
        case 0x2010, 0x2011: 0x2d // (hyphens)
        case 0x2002 ... 0x200a, 0x202f: 0x20 // (narrow spaces)
        case 0x2032: 0x27
        case 0x2033: 0x22
        // (without its accents)
        default: String(c).decomposedStringWithCanonicalMapping.unicodeScalars.first
            .flatMap { $0 == c ? nil : $0.value }
        }
    }

    /// - Parameter glyph: nil: the typeface has no such letter
    init(_ text: String, _ look: NameLook, glyph known: (UInt32) -> NameGlyphs.Glyph?) {
        self.look = look
        // (an accent may come as a letter of its own: the typefaces have only both in one)
        let text = text.precomposedStringWithCanonicalMapping
        func glyph(_ c: Unicode.Scalar) -> NameGlyphs.Glyph? {
            known(c.value) ?? Self.plain(c).flatMap(known)
        }
        let em = NameGlyphs.em, gap = look.spacing * em
        func wide(_ s: Substring) -> Double {
            s.unicodeScalars.reduce(0) { $0 + Double(glyph($1)?.advance ?? 0) + gap }
        }
        var lines: [(text: Substring, scale: Double)] = []
        for (i, part) in text.split(separator: "\n")
            .enumerated()
        { lines += Self.broken(part, look.width * em, wide).map { (
            $0,
            i == 0 ? 1 : look.after
        ) } }
        let widths = lines.map { max(0, wide($0.text) - gap) * $0.scale }, most = widths.max() ?? 0, k = look.size / em
        edge = (look.haloWidth + look.haloBlur / 2 + 1).rounded(.up)
        var y = 0.0
        for (l, w) in zip(lines, widths) {
            var x = (most - w) / 2
            let high = look.line * em * l.scale
            for s in l.text.unicodeScalars {
                guard let g = glyph(s) else { continue }
                // (17 of 24: how far above the middle of the line its pictures are measured from)
                if !g.bits.isEmpty { placed.append(Placed(
                    glyph: g,
                    x: x + Double(g.left) * l.scale,
                    y: y + high / 2 - (17 + Double(g.top)) * l.scale,
                    scale: l.scale
                )) }
                x += (Double(g.advance) + gap) * l.scale
            }
            y += high
        }
        width = (most * k).rounded(.up) + 2 * edge
        height = (y * k).rounded(.up) + 2 * edge
    }

    /// Lines about as long as each other, none longer than `most` where the words allow it.
    private static func broken(_ text: Substring, _ most: Double, _ wide: (Substring) -> Double) -> [Substring] {
        let all = wide(text)
        guard all > most else { return [text] }
        let goal = all / (all / most).rounded(.up)
        var out: [Substring] = [], start = text.startIndex, last: Substring.Index?
        for i in text.indices where text[i] == " " || i == text.index(before: text.endIndex) {
            let end = i == text.index(before: text.endIndex) ? text.endIndex : i, now = wide(text[start ..< end])
            if let l = last, now > most || abs(now - goal) > abs(wide(text[start ..< l]) - goal) {
                out.append(text[start ..< l])
                start = text.index(after: l)
            }
            last = i
        }
        out.append(text[start...])
        return out
    }

    /// Its picture, `scale` pixels a point: red, green, blue, alpha, multiplied by it.
    func pixels(scale: Double) -> (bytes: [UInt8], width: Int, height: Int) {
        let w = Int((width * scale).rounded(.up)), h = Int((height * scale).rounded(.up)),
            k = look.size / NameGlyphs.em * scale, m = Double(NameGlyphs.margin)
        var ink = [Float](repeating: 0, count: w * h), halo = ink
        for p in placed {
            let g = p.glyph, one = k * p.scale, gw = g.width + 2 * NameGlyphs.margin,
                gh = g.height + 2 * NameGlyphs.margin
            let left = edge * scale + p.x * k - m * one, top = edge * scale + p.y * k - m * one
            let soft = 1 + look.haloBlur * scale, grown = look.haloWidth * scale
            // (one that stands beyond the picture has no pixels in it)
            func within(_ low: Double, _ n: Int, _ all: Int) -> Range<Int> {
                let from = min(
                    all,
                    max(0, Int(low))
                ); return from ..< max(from, min(all, Int((low + Double(n) * one).rounded(.up))))
            }
            for y in within(top, gh, h) {
                for x in within(left, gw, w) {
                    let u = min(max((Double(x) + 0.5 - left) / one - 0.5, 0), Double(gw - 1)), v = min(
                        max((Double(y) + 0.5 - top) / one - 0.5, 0),
                        Double(gh - 1)
                    )
                    let a = Int(u), b = Int(v), a1 = min(a + 1, gw - 1), b1 = min(b + 1, gh - 1), fu = u - Double(a),
                        fv = v - Double(b)
                    func at(_ x: Int, _ y: Int) -> Double {
                        Double(g.bits[y * gw + x])
                    }
                    let value = (at(a, b) * (1 - fu) + at(a1, b) * fu) * (1 - fv) +
                        (at(a, b1) * (1 - fu) + at(a1, b1) * fu) * fv
                    // Pixels from the edge, outwards: the letter ends at 192, and 8 of its own pixels are 255.
                    let away = (192 - value) / 31.875 * one, i = y * w + x
                    ink[i] = max(ink[i], Float(min(max(0.5 - away, 0), 1)))
                    // (the margin's own edge is as far as is known)
                    if value > 8 { halo[i] = max(halo[i], Float(min(max(0.5 - (away - grown) / soft, 0), 1))) }
                }
            }
        }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0 ..< w * h where halo[i] > 0 || ink[i] > 0 {
            let a = ink[i] * look.ink.w, b = halo[i] * look.halo.w * (1 - a),
                c = (look.ink * a + look.halo * b) * 255 + 0.5
            (out[i * 4], out[i * 4 + 1], out[i * 4 + 2], out[i * 4 + 3]) = (
                UInt8(c.x),
                UInt8(c.y),
                UInt8(c.z),
                UInt8(min(255, (a + b) * 255 + 0.5))
            )
        }
        return (out, w, h)
    }
}
