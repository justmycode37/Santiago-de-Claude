import CoreGraphics
import Foundation

/// How the page looks behind the open side menu (docs/layout.md): softly blurred all over, and strongly along the whole side the menu comes
/// from, from the top of the screen to its foot. Where words stand it reaches as far as they do, elsewhere much less far; its contour is so
/// calm that no single line is to be seen in it, and it ends in one long fade. Made of the words' own places: right in every language and at
/// every size of the text. The page keeps its colours.
nonisolated enum MenuVeil {
    /// The blur's radius all over, and of the two that lie over it, one after the other, the nearer the words are: so nothing sharp is seen
    /// through something blurred on the way. (The system's blurs lift the colours, and bring some light or dark with them, as much as the
    /// words need.)
    static let soft: CGFloat = 4
    static let steps: [CGFloat] = [8, 12]

    /// Where it is all there, and how far it takes from there to nothing, from where the words end.
    static let start: CGFloat = -75, fade: CGFloat = 250
    /// How far it reaches where there are no words, as a part of the width.
    static let least: CGFloat = 0.1
    /// The farthest word this far up and down counts; that is then evened out over the height.
    static let near: CGFloat = 35, calm: CGFloat = 110
    /// So far beyond the reach a word may end and still be read. Where one would end farther out, all of it reaches farther.
    static let slack: CGFloat = 22

    /// How strong it is so far from the side it comes from, where it reaches so far.
    static func share(at x: CGFloat, reach: CGFloat) -> CGFloat {
        let t = min(1, max(0, (x - reach - start) / fade))
        return 1 - t * t * t * (t * (6 * t - 15) + 10)
    }

    /// Of that, how much of each of the `steps`.
    static func parts(of share: CGFloat) -> [CGFloat] {
        [1 - (1 - share) * (1 - share), share * share]
    }

    /// Of one place in `step` each way: so coarse is enough for something so soft.
    static let step: CGFloat = 6

    /// How far it reaches in each row of `step` points from `top` on.
    /// - Parameter words: where the menu's lines stand, across from the side it comes from
    static func reaches(from top: CGFloat, rows: Int, width: CGFloat, words: [CGRect]) -> [CGFloat] {
        let far = Int((3 * calm / step).rounded(.up))
        var raw = [CGFloat](repeating: least * width, count: rows + 2 * far)
        for i in raw.indices {
            let y: CGFloat = top + (CGFloat(i - far) + 0.5) * step
            for w in words where abs(w.midY - y) <= w.height / 2 + near { raw[i] = max(raw[i], w.maxX) }
        }
        let weights: [CGFloat] = (-far ... far).map { i in
            let t: CGFloat = CGFloat(i) * step / calm
            return exp(-t * t / 2)
        }
        let sum: CGFloat = weights.reduce(0, +)
        var calmed = [CGFloat](repeating: 0, count: rows)
        for row in 0 ..< rows {
            var all: CGFloat = 0
            for (i, weight) in weights.enumerated() { all += weight * raw[row + i] }
            calmed[row] = all / sum
        }
        var lift: CGFloat = 0
        for w in words {
            let row = Int((w.midY - top) / step)
            if calmed.indices.contains(row) { lift = max(lift, w.maxX - slack - calmed[row]) }
        }
        return calmed.map { $0 + lift }
    }

    /// The masks of the `steps`, row after row.
    static func masks(in area: CGRect, words: [CGRect],
                      isMirrored: Bool) -> (width: Int, height: Int, bytes: [[UInt8]])
    {
        let w = max(1, Int((area.width / step).rounded(.up))), h = max(1, Int((area.height / step).rounded(.up)))
        var bytes = steps.map { _ in [UInt8](repeating: 0, count: w * h) }
        for (y, reach) in reaches(from: area.minY, rows: h, width: area.width, words: words).enumerated() {
            for x in 0 ..< w {
                for (i, part) in parts(of: share(at: (CGFloat(x) + 0.5) * step, reach: reach)).enumerated() {
                    bytes[i][y * w + (isMirrored ? w - 1 - x : x)] = UInt8((part * 255).rounded())
                }
            }
        }
        return (w, h, bytes)
    }

    /// The page is soft all over before the far end of the movement: how much is there of the soft blur, and of what is at the words.
    static func parts(_ progress: Double) -> (soft: Double, deep: Double) {
        (
            min(1, max(0, progress / 0.45)),
            min(1, max(0, (progress - 0.15) / 0.85))
        )
    }
}
