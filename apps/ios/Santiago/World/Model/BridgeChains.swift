import Foundation
import simd

/// The last piece of a bridge is often only a metre or two long: there the survey cuts the way, or a ramp goes on from the bridge's end to where the land has come up to it (`BridgeFile.Structure.ramp`).
/// Alone it would come down or up to the land within half of that, as a kink in the road, and the land would lie over the corners of the deck before it. So that one takes its part of the way.
nonisolated struct BridgeChain: Sendable {
    /// The piece that comes to the land, and at which of its ends; and the one before it.
    var last: Int, end: Int, before: Int
    /// Metres from here to the land, where the piece this is asked of begins: the last one there itself, the one before it as long as that one is further away.
    var far: Double
    /// Metres of a deck that has as much room to come to the land as the two have: all of the last one and half of the one before; or half of both, where that one comes to the land at its other end.
    var length: Double

    /// Metres from which on a last piece has room enough of its own.
    static let long = 18.0

    /// Of all pieces, by twice their number, and one more for their last end: the last one's at the land, the one's before it where they meet. Only where no third one lies there: that would be left behind.
    static func all(_ index: BridgeIndex) -> [Int: BridgeChain] {
        let file = index.file
        func long(_ i: Int) -> Double {
            let r = file.pieces[i].points, wide = cos(BridgeFile.place(file.points[r.lowerBound]).latitude * .pi / 180)
            return r.dropLast()
                .reduce(0) { sum, k in let v = file.points[k + 1] &- file.points[k]; return sum + simd_length(SIMD2(
                    Double(v.x) * wide,
                    Double(v.y)
                )) * (111_320 / 4e6) }
        }
        // (what lies on a slab comes to the land with that)
        func isAlone(_ i: Int) -> Bool {
            file.pieces[i].body == nil && !file.pieces[i].isFunicular && file.pieces[i]
                .points.count > 1
        }
        var out: [Int: BridgeChain] = [:]
        for (i, p) in file.pieces.enumerated() where p.goesOn.first != p.goesOn.last && isAlone(i) {
            let own = long(i), at = file.points[p.goesOn.first ? p.points.lowerBound : p.points.upperBound - 1]
            guard own < Self.long else { continue }
            var others: [Int] = []
            index
                .each(at: BridgeFile.place(at)) { s in
                    if s.piece != i, abs(s.height - Double(at.z) / 100) < 1.2 { others.append(s.piece) }
                }
            guard others.count == 1, let o = others.first, isAlone(o) else { continue }
            let b = file.pieces[o], first = file.points[b.points.lowerBound],
                isFirst = first.x == at.x && first.y == at.y,
                there = isFirst ? first : file.points[b.points.upperBound - 1]
            guard there.x == at.x, there.y == at.y, isFirst ? b.goesOn.first : b.goesOn.last else { continue }
            let end = p.goesOn.first ? 1 : 0, whole = long(o) + (b.goesOn.first && b.goesOn.last ? 2 : 1) * own
            out[i * 2 + end] = BridgeChain(last: i, end: end, before: o, far: 0, length: whole)
            out[o * 2 + (isFirst ? 0 : 1)] = BridgeChain(last: i, end: end, before: o, far: own, length: whole)
        }
        return out
    }
}
