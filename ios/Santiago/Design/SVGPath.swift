import CoreGraphics

/// A path as SVG writes it (`<path d="…">`), so that the web's own icons and signs are drawn here from the same words.
nonisolated enum SVGPath {
    static func path(_ d: String) -> CGPath {
        let p = CGMutablePath()
        var r = Reader(text: Array(d.utf8)), command: UInt8 = 0
        // (the point it is at, where this part of it began, and the last control point of a curve)
        var at = CGPoint.zero, began = CGPoint.zero, bend: (point: CGPoint, isCubic: Bool)?
        while !r.isAtEnd {
            if let c = r.letter() { command = c } else if command == Letter.M { command = Letter.L } else if command == Letter.m { command = Letter.l }
            let isRelative = command >= 97, from = at
            func next() -> CGPoint {
                let x = r.number(), y = r.number()
                return isRelative ? CGPoint(x: from.x + x, y: from.y + y) : CGPoint(x: x, y: y)
            }
            /// The last control point mirrored, for the curves that go on smoothly.
            func mirrored(cubic: Bool) -> CGPoint { bend.flatMap { $0.isCubic == cubic ? CGPoint(x: 2 * from.x - $0.point.x, y: 2 * from.y - $0.point.y) : nil } ?? from }
            var bends: (CGPoint, Bool)?
            switch command & ~32 {
            case Letter.M:
                at = next()
                began = at
                p.move(to: at)
            case Letter.L:
                at = next()
                p.addLine(to: at)
            case Letter.H:
                at.x = r.number() + (isRelative ? from.x : 0)
                p.addLine(to: at)
            case Letter.V:
                at.y = r.number() + (isRelative ? from.y : 0)
                p.addLine(to: at)
            case Letter.C, Letter.S:
                let a = command & ~32 == Letter.C ? next() : mirrored(cubic: true), b = next()
                at = next()
                p.addCurve(to: at, control1: a, control2: b)
                bends = (b, true)
            case Letter.Q, Letter.T:
                let a = command & ~32 == Letter.Q ? next() : mirrored(cubic: false)
                at = next()
                p.addQuadCurve(to: at, control: a)
                bends = (a, false)
            case Letter.A:
                let rx = r.number(), ry = r.number(), turn = r.number(), isLarge = r.flag(), isClockwise = r.flag()
                at = next()
                arc(p, from: from, to: at, rx, ry, turn * .pi / 180, isLarge: isLarge, isClockwise: isClockwise)
            case Letter.Z:
                p.closeSubpath()
                at = began
            default: return p
            }
            if r.isBroken { return p }
            bend = bends.map { ($0.0, $0.1) }
        }
        return p
    }

    private enum Letter {
        static let A = UInt8(ascii: "A"), C = UInt8(ascii: "C"), H = UInt8(ascii: "H"), L = UInt8(ascii: "L"), M = UInt8(ascii: "M"), Q = UInt8(ascii: "Q")
        static let S = UInt8(ascii: "S"), T = UInt8(ascii: "T"), V = UInt8(ascii: "V"), Z = UInt8(ascii: "Z"), l = UInt8(ascii: "l"), m = UInt8(ascii: "m")
    }

    /// An arc from its ends to its middle (SVG 2, appendix B.2.4).
    private static func arc(_ p: CGMutablePath, from a: CGPoint, to b: CGPoint, _ rx: CGFloat, _ ry: CGFloat, _ turn: CGFloat, isLarge: Bool, isClockwise: Bool) {
        var rx = abs(rx), ry = abs(ry)
        guard a != b, rx > 0, ry > 0 else { p.addLine(to: b); return }
        let c = cos(turn), s = sin(turn), dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x = c * dx + s * dy, y = -s * dx + c * dy
        let least = (x * x) / (rx * rx) + (y * y) / (ry * ry)
        if least > 1 { (rx, ry) = (rx * least.squareRoot(), ry * least.squareRoot()) }
        let below = rx * rx * y * y + ry * ry * x * x
        let k = (max(0, rx * rx * ry * ry - below) / below).squareRoot() * (isLarge == isClockwise ? -1 : 1)
        let mx = k * rx * y / ry, my = -k * ry * x / rx
        let start = atan2((y - my) / ry, (x - mx) / rx), end = atan2((-y - my) / ry, (-x - mx) / rx)
        let place = CGAffineTransform(translationX: c * mx - s * my + (a.x + b.x) / 2, y: s * mx + c * my + (a.y + b.y) / 2).rotated(by: turn).scaledBy(x: rx, y: ry)
        // (the way round as it looks with y going down is the other one for Core Graphics)
        p.addArc(center: .zero, radius: 1, startAngle: start, endAngle: end, clockwise: !isClockwise, transform: place)
    }

    private struct Reader {
        var text: [UInt8], k = 0
        /// Something was no number where one belongs.
        private(set) var isBroken = false

        init(text: [UInt8]) { self.text = text }

        private mutating func skip() { while k < text.count, text[k] <= 32 || text[k] == UInt8(ascii: ",") { k += 1 } }

        var isAtEnd: Bool { mutating get { skip(); return k >= text.count } }

        mutating func letter() -> UInt8? {
            skip()
            guard k < text.count, text[k] >= 65 else { return nil }
            k += 1
            return text[k - 1]
        }

        /// One figure, 0 or 1: others may follow it without a space.
        mutating func flag() -> Bool {
            skip()
            guard k < text.count, text[k] == 48 || text[k] == 49 else { isBroken = true; return false }
            k += 1
            return text[k - 1] == 49
        }

        mutating func number() -> CGFloat {
            skip()
            let from = k
            if k < text.count, text[k] == UInt8(ascii: "-") || text[k] == UInt8(ascii: "+") { k += 1 }
            var hasPoint = false
            while k < text.count, (48...57).contains(text[k]) || (text[k] == UInt8(ascii: ".") && !hasPoint) {
                if text[k] == UInt8(ascii: ".") { hasPoint = true }
                k += 1
            }
            guard let v = Double(String(decoding: text[from..<k], as: UTF8.self)) else { isBroken = true; return 0 }
            return v
        }
    }
}
