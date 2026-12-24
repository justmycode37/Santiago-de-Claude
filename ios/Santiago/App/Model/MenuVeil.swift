import Foundation

/// How the page looks behind the open side menu (docs/layout.md): softly blurred all over, and strongly where the menu's words are, as far as
/// each of them reaches. Its colours stay. One connected shape with wide soft ends, made of the words' own places: right in every language
/// and at every size of the text.
nonisolated enum MenuVeil {
    /// The blur's radius all over, and at the words, in points.
    static var soft: CGFloat { knob("soft", 4) }
    static var strong: CGFloat { knob("strong", 16) }
    /// How much of the page's own colour lies under the words besides, as much as they need to be read. (The system's blurs lift the colours
    /// and bring some light or dark with them, the dark one all that is needed.)
    static func tint(isDark: Bool) -> CGFloat { isDark ? knob("tint-d", 0) : knob("tint", 0.2) }

    /// All of it so far round the words, then softly less until there is nothing.
    static var room: CGFloat { knob("room", 8) }
    static var reach: CGFloat { knob("reach", 48) }

    static func knob(_ n: String, _ d: CGFloat) -> CGFloat { UserDefaults.standard.string(forKey: "santiago.m-" + n).flatMap { Double($0) }.map { CGFloat($0) } ?? d }

    /// How strong it is there.
    /// - Parameter words: where the menu's lines stand, each from the side the menu comes from to its last letter
    static func share(at p: CGPoint, words: [CGRect]) -> CGFloat {
        1 - words.reduce(1) { left, r in
            let x = max(r.minX - p.x, p.x - r.maxX, 0), y = max(r.minY - p.y, p.y - r.maxY, 0)
            return left * EdgeReach.part((x * x + y * y).squareRoot(), from: room, to: room + reach)
        }
    }

    /// Of one place in `step` each way, row after row: so coarse is enough for something so soft.
    static let step: CGFloat = 6
    static func shares(in area: CGRect, words: [CGRect]) -> (width: Int, height: Int, bytes: [UInt8]) {
        let w = max(1, Int((area.width / step).rounded(.up))), h = max(1, Int((area.height / step).rounded(.up)))
        var bytes = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let at = area.minY + (CGFloat(y) + 0.5) * step
            let near = words.filter { abs($0.midY - at) < $0.height / 2 + room + reach }
            guard !near.isEmpty else { continue }
            for x in 0..<w { bytes[y * w + x] = UInt8((share(at: CGPoint(x: area.minX + (CGFloat(x) + 0.5) * step, y: at), words: near) * 255).rounded()) }
        }
        return (w, h, bytes)
    }

    /// The page is soft all over before the far end of the movement: how much is there of the soft blur, and of what is at the words.
    static func parts(_ progress: Double) -> (soft: Double, deep: Double) { (min(1, max(0, progress / 0.45)), min(1, max(0, (progress - 0.15) / 0.85))) }
}
