import CoreLocation
import Foundation
import simd

/// The hill a bridge's way comes to behind its end: where a tunnel takes it in, and what of the land it goes up. For how the plain bridges end (`BridgeEnds`) and the landmarks' (`BridgeModelEnds`): both ask with the way's own middle, `place`, so many metres behind the end, or before it.
nonisolated extension BridgeMesh {
    /// Metres the land may be off for a bank to be told from a wall. On coarser land the wall round a tunnel's mouth is spread over ten metres, and no steeper than a bank.
    static let telling = 1.0

    /// Metres behind the end at which a tunnel's front takes the way in, on land of any level: the tunnels' own file knows it. Below zero: it does so before the end already, and the way is not out again by then. nil: none does.
    /// - Parameters:
    ///   - way: what kind it is: a track goes into no road's tube beside its own, nor a road into a track's. nil, or a tram, which has a tube of either kind: any
    ///   - z: how high the way is, above the sea
    ///   - far: metres behind the end up to which it matters
    func mouth(_ way: BridgeFile.Way?, z: Double, upTo far: Double, _ place: (Double) -> SIMD2<Double>) -> Double? {
        guard let tunnels else { return nil }
        let file = tunnels.file, end = place(0), x = frame.x + end.x * frame.metre, y = frame.y - end.y * frame.metre
        var last: (at: Double, isIn: Bool)?, next: Double?
        let isRail = way.flatMap { $0 == .tram ? nil : $0 == .rail || $0 == .narrow }
        for i in tunnels.fronts(in: MercatorRect(west: x, north: y, east: x, south: y), room: 45) {
            let front = file.fronts[i], middle = frame.metres(front.place), inward = front.inward
            for hole in file.holes[front.holes] where isRail == nil || hole.way.isRail == isRail {
                let floor = file.points[hole.line.lowerBound], tip = middle + SIMD2(floor.x, floor.y)
                // (not one on another storey)
                guard abs(front.sea + floor.z - z) < 3 else { continue }
                // (the way may come to it askew, and in a bend)
                var s = 0.0, go = 0.0
                for _ in 0 ..< 3 {
                    go = simd_dot(place(s + 0.5) - place(s - 0.5), inward)
                    guard abs(go) > 0.5 else { break }
                    s = max(-30, min(30, s + simd_dot(tip - place(s), inward) / go))
                }
                guard abs(go) > 0.5, simd_distance(place(s), tip) < hole.wide / 2 else { continue }
                if s <= 0, s > last?.at ?? -25 { last = (s, go > 0) } else if s > 0, s < far, go > 0 { next = min(
                    next ?? s,
                    s
                ) }
            }
        }
        return last.flatMap { $0.isIn ? $0.at : nil } ?? next
    }

    /// Whether the way ends so many metres behind the end because of the land: that is higher than the deck there, and no bank, or too coarse to tell. A bank is less steep than 1.2 m in a metre, over any 3 m between the row before and here.
    /// - Parameter before: metres behind the end of the row before
    func isStopped(at s: Double, after before: Double, z: Double, _ place: (Double) -> SIMD2<Double>) -> Bool {
        let p = place(s), step = 1.4
        guard let land = ground(p), land > z + 1 + s * 0.15 else { return false }
        guard s > 0, off(p) < Self.telling else { return true }
        var at = s
        repeat {
            // (one of the two may lie on a coarser tile beside this one)
            let a = place(at - step), b = place(at + step)
            guard max(off(a), off(b)) < Self.telling, let low = ground(a), let high = ground(b),
                  high - low < 1.2 * 2 * step else { return true }
            at -= step
        } while at > before
        return false
    }

    /// Of the rows across a way those before a tunnel's mouth, and one right in that; none where there is none before it.
    static func rows(_ all: [Double], to mouth: Double?) -> [Double] {
        guard let mouth, mouth < all.last ?? mouth else { return all }
        let some = all.filter { $0 < mouth - 0.3 }
        return some.isEmpty ? [] : some + [mouth]
    }
}

nonisolated extension BridgeLand {
    /// Metres the land may be off at a place of Mercator's square; nil where there is none.
    func off(_ x: Double, _ y: Double) -> Double? {
        spot(CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi,
            longitude: x * 360 - 180
        ))?.off
    }
}
