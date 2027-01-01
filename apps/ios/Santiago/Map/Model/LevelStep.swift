import CoreLocation
import Foundation

nonisolated extension JourneyTimeline {
    /// It leads up or down inside a station that has a model: there the phone's sensors know the level better than GPS. (A change whose way is not known yet does, too: the platforms' own way is on its way.)
    var changesLevel: Bool {
        steps.contains { st in
            guard st.isFoot,
                  [st.prevRide.map { rides[$0].to.uic }, st.nextRide.map { rides[$0].from.uic }]
                      .contains(where: { $0.flatMap { Station3DCatalog.modelKey(for: $0) } != nil })
            else { return false }
            guard let l = st.parts?.levels.compactMap({ $0 }), let low = l.min(),
                  let high = l.max() else { return st.kind == .change }
            return high - low > 0.5
        }
    }
}

/// What a journey's step does at a station, for the levels of the map's engine (`levels.play`, docs/map-engine.md): a walk by its levels, or the platform they wait at.
nonisolated struct LevelStep: Encodable, Equatable, Sendable {
    struct Line: Encodable, Equatable, Sendable {
        var line: [[Double]]
        var levels: [Double?]
    }

    struct Ride: Encodable, Equatable, Sendable {
        var mode: LineMode?
        var platform: String
        var at: [Double]
    }

    let step: String
    /// The traveller is on it; else it is only looked at.
    let followed: Bool
    /// The walk; of a ride, the one to it.
    private(set) var walk: [Line] = []
    /// How far along the walk they are, metres.
    var metres = 0.0
    private(set) var ride: Ride?

    /// nil: there is nothing to look at.
    /// - Parameter isAboard: they are on a ride already
    init?(_ i: Int, of t: JourneyTimeline, isFollowed: Bool, isAboard: Bool = false) {
        guard t.steps.indices.contains(i) else { return nil }
        let st = t.steps[i], isWalk = st.isFoot, foot = isWalk ? st : i > 0 ? t.steps[i - 1] : nil
        (step, followed) = ("\(i)", isFollowed)
        if let foot, foot.isFoot, let p = foot.parts {
            walk = [Line(line: p.coordinates.map(\.pair), levels: p.levels)]
        }
        guard !isWalk else { if walk.isEmpty { return nil } else { return } }
        // (on the platform, before it comes; on the train there is nothing to look at but the way, and a platform that is only looked at shows none)
        guard st.kind == .ride, isFollowed, !isAboard, let n = st.ride, case let r = t.rides[n] else { return nil }
        ride = Ride(mode: r.line.mode, platform: r.from.quay.label, at: r.from.quay.pos.coordinate.pair)
    }

    /// Where the phone's sensors begin (`LevelListener`).
    struct Start: Sendable {
        /// Which walk or wait it is: each is begun once.
        var key: String
        var level: Double, place: CLLocationCoordinate2D
        /// They wait at a platform: nobody counts their steps there.
        var isWaiting = false
        /// To so many metres the place is known; nil: only which platform it is.
        var within: Double?

        /// They got off a vehicle right here (as well as is known where along it they sat): their walk begins there, not somewhere along the platform.
        mutating func gotOff(at p: CLLocationCoordinate2D, within m: Double) {
            guard !isWaiting, m.isFinite, m < Self.vague else { return }
            (place, within, key) = (p, m, key + " off")
        }
        /// Known no better than this (m) a place says no more than the platform.
        static let vague = 60.0
    }

    /// On their walk as far as they are, or at the platform.
    /// - Parameter level: the one the map has them on
    func start(on level: Double) -> Start? {
        guard followed else { return nil }
        if let ride { return .init(key: "wait \(step)", level: level, place: .init(pair: ride.at), isWaiting: true) }
        guard let line = walk.first?.line.map(CLLocationCoordinate2D.init(pair:)), line.count > 1 else { return nil }
        return .init(
            key: "walk \(step)",
            level: level,
            place: LiveGeo.pointAt(line, LiveGeo.cumKm(line), km: metres / 1000)
        )
    }
}
