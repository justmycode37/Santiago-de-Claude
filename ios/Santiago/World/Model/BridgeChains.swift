import Foundation
import simd

/// The last piece of a bridge is often only a metre or two long: there the survey cuts the way, or a ramp goes on from the bridge's end to where the land has come up to it (`BridgeFile.Structure.ramp`).
/// Alone it would come down or up to the land within half of that, as a kink in the road, and the land would lie over the corners of the deck before it. So that one takes its part of the way.
nonisolated struct BridgeChain: Sendable {
    /// The piece that comes to the land, and at which of its ends; and the one before it.
    var last: Int, end: Int, before: Int
    /// Metres from here to the land, where the piece this is asked of begins: the last one there itself, the one before it as long as that one is further away.
    var far: Double
    /// Metres of a deck that has as much room to come to the land as the two have: all of the last one, and half of the one before.
    var length: Double

    /// Metres from which on a last piece has room enough of its own.
    static let long = 18.0

    /// Of all pieces, by twice their number, and one more for their last end: the last one's at the land, the one's before it where they meet.
    /// - Parameter isFree: whether none but these two lies at a place where they meet
    static func all(_ file: BridgeFile, isFree: (_ last: Int, _ before: Int, _ at: BridgeFile.Point) -> Bool) -> [Int: BridgeChain] {
        func long(_ i: Int) -> Double {
            let r = file.pieces[i].points, wide = cos(BridgeFile.place(file.points[r.lowerBound]).latitude * .pi / 180)
            return r.dropLast().reduce(0) { sum, k in let v = file.points[k + 1] &- file.points[k]; return sum + simd_length(SIMD2(Double(v.x) * wide, Double(v.y))) * (111_320 / 4e6) }
        }
        func isAlone(_ i: Int) -> Bool { file.pieces[i].body == nil && !file.pieces[i].isFunicular && file.pieces[i].points.count > 1 }
        var short: [SIMD2<Int32>: (piece: Int, long: Double)] = [:], forks: Set<SIMD2<Int32>> = []
        for (i, p) in file.pieces.enumerated() where p.goesOn.first != p.goesOn.last && isAlone(i) {
            let l = long(i), at = file.points[p.goesOn.first ? p.points.lowerBound : p.points.upperBound - 1]
            guard l < Self.long else { continue }
            // (two that come to the land from one place: a fork, which has no one before it)
            if short[SIMD2(at.x, at.y)] == nil { short[SIMD2(at.x, at.y)] = (i, l) } else { forks.insert(SIMD2(at.x, at.y)) }
        }
        var out: [Int: BridgeChain] = [:]
        for (i, p) in file.pieces.enumerated() where isAlone(i) {
            for e in 0..<2 where e == 0 ? p.goesOn.first : p.goesOn.last {
                let at = file.points[e == 0 ? p.points.lowerBound : p.points.upperBound - 1]
                guard let s = short[SIMD2(at.x, at.y)], !forks.contains(SIMD2(at.x, at.y)), s.piece != i, abs(file.points[file.pieces[s.piece].points.lowerBound].z - at.z) < 400, isFree(s.piece, i, at) else { continue }
                let end = file.pieces[s.piece].goesOn.first ? 1 : 0, whole = 2 * s.long + long(i)
                out[s.piece * 2 + end] = BridgeChain(last: s.piece, end: end, before: i, far: 0, length: whole)
                out[i * 2 + e] = BridgeChain(last: s.piece, end: end, before: i, far: s.long, length: whole)
            }
        }
        return out
    }
}
