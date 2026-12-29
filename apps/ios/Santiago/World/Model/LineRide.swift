import CoreLocation
import Foundation
import simd

/// How high the journey's line goes along a ride: on the surveyed tracks, the decks and the floors its vehicles go on, as one line without a step (`RideProfile`), through tunnels and out of them.
/// (The nearest deck that runs the same way is not always its own: beside a flyover the line hopped up to that one just before its tunnel.)
nonisolated struct LineRide: Sendable {
    let track: RideTrack
    /// The floor at its places that are in long tunnels of roads.
    private let inside: [SIMD2<Double>: Double]
    /// Metres of the way up to each of its points.
    private let cum: [Double]
    let square: MercatorRect

    /// Metres from the eye up to which it lies on what is drawn, and not on the survey alone; and how many places that goes on in steps by.
    static let near = 2500.0, step = 100
    /// Places over which it goes from what is drawn near by to the land far off, where nothing is surveyed.
    private static let edge = 40.0
    /// Metres of a tunnel over which the line turns into one that is under the ground; what is no tunnel but a bridge over it; and what is no way out of one.
    static let turns = 40.0, bridge = 30.0, gap = 40.0
    /// Metres outside of a level that is looked at over which it comes from its own height to the level's.
    static let ramp = 100.0

    /// nil: nothing says how high it is, and it goes on the land like any line.
    init?(_ way: [CLLocationCoordinate2D], _ mode: Kante_V1_Mode, _ files: WorldRides.Files) {
        let line = LiveLine(way), onRails = RideTrack.runsOnRails(mode)
        guard RideProfile.isOnGround(mode), files.tracks != nil || !onRails, let t = RideTrack(
            line,
            mode,
            files.tracks,
            files.tunnels
        ) else { return nil }
        // (a train of which most is not surveyed keeps to the land and its tunnels)
        guard !onRails || t.sea.count(where: { !$0.isNaN }) * 2 > t.sea.count else { return nil }
        track = t
        cum = line.cum.map { $0 * 1000 }
        inside = onRails ? [:] : TunnelIndex.app?.floors.through(t.places, t.toward, step: WayHeights.step) ?? [:]
        square = Self.square(t.places[...])
    }

    private static func square(_ p: ArraySlice<CLLocationCoordinate2D>) -> MercatorRect {
        var r = MercatorRect(west: 1, north: 1, east: 0, south: 0)
        for q in p { let x = LocalFrame.x(q.longitude), y = LocalFrame.y(q.latitude); r = MercatorRect(
            west: min(r.west, x),
            north: min(r.north, y),
            east: max(r.east, x),
            south: max(r.south, y)
        ) }
        return MercatorRect(west: r.west - 1e-6, north: r.north - 1e-6, east: r.east + 1e-6, south: r.south + 1e-6)
    }

    /// The places that are near the eye, and the square they are in; nil: it is far away.
    func window(_ eye: CLLocationCoordinate2D, up: Double) -> (places: Range<Int>, square: MercatorRect)? {
        guard up < Self.near else { return nil }
        let f = LocalFrame(eye), reach = (Self.near * Self.near - up * up).squareRoot()
        func isNear(_ k: Int) -> Bool {
            simd_length(f.metres(track.places[k])) < reach
        }
        guard let a = track.places.indices.first(where: isNear),
              let b = track.places.indices.last(where: isNear) else { return nil }
        // (so that it stays the same while the eye goes some metres)
        let r = (a / Self.step * Self.step ..< (b / Self.step + 1) * Self.step + 1)
            .clamped(to: 0 ..< track.places.count)
        return (r, Self.square(track.places[r]))
    }

    /// At each of its places: metres above the sea, not a number where only the land says it; and how much it is under the ground, 0…1.
    struct Heights: Sendable { var window: Range<Int>, under: RideUnder?, sea: [Float], deep: [Float] }

    func heights(_ ground: RideGround?, _ under: RideUnder?, in window: Range<Int>) -> Heights {
        let n = track.places.count, inside = inside
        var g = ground ?? RideGround(land: { _ in nil }, rails: { _ in nil }, decks: { _, _, _, _ in })
        if !inside.isEmpty {
            let decks = g.decks
            g.decks = { p, toward, mode, add in
                if let sea = inside[SIMD2(p.latitude, p.longitude)] { add(sea, 0) }
                decks(p, toward, mode, add)
            }
        }
        let window = ground == nil ? 0 ..< 0 : window, found = RideProfile.heights(track, g, in: window)
        var sea = found?.heights ?? [Float](repeating: .nan, count: n), isUnder = found?.under ?? [Bool](
            repeating: false,
            count: n
        )
        for k in 0 ..< n where track.sea[k].isNaN {
            let floor = inside.isEmpty ? nil : inside[SIMD2(track.places[k].latitude, track.places[k].longitude)]
            if floor != nil { isUnder[k] = true }
            if !window.contains(k) { sea[k] = floor.map(Float.init) ?? .nan }
        }
        return Heights(window: window, under: under, sea: sea, deep: Self.deep(isUnder))
    }

    /// How much each place counts as under the ground: more and more behind a portal.
    static func deep(_ under: [Bool]) -> [Float] {
        var under = under
        func runs(of value: Bool, shorter than: Double) -> [Range<Int>] {
            var out: [Range<Int>] = [], i = 0
            while i < under.count {
                guard under[i] == value else { i += 1; continue }
                var j = i
                while j < under.count, under[j] == value { j += 1 }
                // (one at an end goes on beyond it)
                if i > 0, j < under.count, Double(j - i) * WayHeights.step <= than { out.append(i ..< j) }
                i = j
            }
            return out
        }
        for r in runs(of: false, shorter: gap) { for k in r { under[k] = true } }
        for r in runs(of: true, shorter: bridge) { for k in r { under[k] = false } }
        var away = [Double](repeating: .infinity, count: under.count), last = Double.infinity
        for k in under.indices { last = under[k] ? last + WayHeights.step : 0; away[k] = last }
        last = .infinity
        for k in under.indices.reversed() { last = under[k] ? last + WayHeights.step : 0; away[k] = min(away[k], last) }
        return away.map { d in let t = Float(min(1, d / turns)); return t * t * (3 - 2 * t) }
    }

    /// Metres of its way up to each point of the same way with more points in it.
    func metres(of finer: [CLLocationCoordinate2D]) -> [Double] {
        let c = LiveLine(finer).cum, all = c.last ?? 0
        return all > 0 ? c.map { $0 / all * (cum.last ?? 0) } : c
    }

    /// Metres above the sea at a place of the way, and how much it is under the ground.
    /// - Parameters:
    ///   - i: the point of the way it comes after, and `part`: which share of the way to the next one it is on
    ///   - land: what the land says there
    ///   - cum: metres up to each point, of a line that has more of them than the way (`metres(of:)`)
    func at(_ i: Int, _ part: Double, _ h: Heights, cum: [Double]? = nil,
            land: Double?) -> (sea: Double, deep: Float)?
    {
        let cum = cum ?? self.cum
        let a = cum[min(i, cum.count - 1)], b = cum[min(i + 1, cum.count - 1)]
        return at(a + (b - a) * part, h, land: land)
    }
    /// - Parameter metres: how far along the way
    func at(_ metres: Double, _ h: Heights, land: Double?) -> (sea: Double, deep: Float)? {
        let x = min(Double(track.places.count - 1), max(0, metres) / WayHeights.step)
        let k = min(Int(x), max(0, track.places.count - 2)), t = x - Double(k),
            deep = h.deep[k] + (h.deep[k + 1] - h.deep[k]) * Float(t)
        let sea = Double(h.sea[k]) + (Double(h.sea[k + 1]) - Double(h.sea[k])) * t
        guard !sea.isNaN else { return land.map { ($0, deep) } }
        guard track.sea[k].isNaN, inside.isEmpty || deep == 0, let land else { return (sea, deep) }
        // (its own ends are no edges)
        let low = h.window.lowerBound == 0 ? .infinity : x - Double(h.window.lowerBound),
            high = h.window.upperBound == track.places.count ? .infinity : Double(h.window.upperBound - 1) - x
        let own = min(1, max(0, min(low, high) / Self.edge))
        return (land + (sea - land) * own, deep)
    }
}
