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

/// What a journey's step does at the station whose levels are shown (docs/world-levels.md, "Which level is shown"): a walk by its levels, or the platform they wait at.
nonisolated struct LevelStep: Sendable {
    let step: Int
    /// The traveller is on it; else it is only looked at.
    let isFollowed: Bool
    let day: String?
    /// The walk by levels, its line, and from where to where of it is here, metres.
    private(set) var way: LevelWay?
    private(set) var line: [CLLocationCoordinate2D] = []
    private var span: ClosedRange<Double>?
    /// Without a walk: the level they wait on, and where.
    private(set) var level: Double?
    private var place: CLLocationCoordinate2D?
    /// So much of the step they had gone before the walk began where they left another way, metres.
    var before = 0.0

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

    /// Metres before the station from which a walk is the station's, and after it until which it still is.
    private static let ahead = 25.0, after = 12.0

    /// nil: it has nothing to do with this station.
    /// - Parameter isAboard: they are on a ride already
    init?(_ i: Int, of t: JourneyTimeline, in s: LevelScene, isFollowed: Bool, isAboard: Bool = false) {
        guard t.steps.indices.contains(i) else { return nil }
        let st = t.steps[i]
        (step, self.isFollowed, day) = (i, isFollowed, st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) })
        if st.isFoot {
            guard let p = st.parts, let span = Self.span(of: p.coordinates, in: s) else { return nil }
            (line, self.span) = (p.coordinates, span)
            way = LevelWay(
                line,
                levels: line.indices.map { n in (p.levels.indices.contains(n) ? p.levels[n] : nil).map { s.level(
                    numbered: $0,
                    at: p.coordinates[n]
                ) } }
            )
            return
        }
        // (on the platform, before it comes; on the train there is nothing to look at but the way)
        guard st.kind == .ride, !isAboard, let n = st.ride, case let r = t.rides[n],
              case let at = r.from.quay.pos.coordinate, StationLevels.key(uic: r.from.uic) == s.key || s.holds(at),
              let l = s.level(
                  of: r.line.mode,
                  platform: r.from.quay.label,
                  at: at,
                  walk: Self.end(ofWalk: i - 1, t, in: s)
              ) else { return nil }
        (level, place) = (l, at.isZeroCoordinate ? nil : at)
    }

    /// From where to where a walk is in the station.
    private static func span(of line: [CLLocationCoordinate2D], in s: LevelScene) -> ClosedRange<Double>? {
        var m = 0.0, span: ClosedRange<Double>?
        for i in line.indices {
            if i > 0 { m += GuidanceMath.distance(line[i - 1], line[i]) }
            if s.holds(line[i]) { span = (span?.lowerBound ?? m) ... m }
        }
        return span
    }
    /// The level a walk ends on, if that is at this station.
    private static func end(ofWalk i: Int, _ t: JourneyTimeline, in s: LevelScene) -> Double? {
        guard t.steps.indices.contains(i), t.steps[i].isFoot, let p = t.steps[i].parts, let at = p.coordinates.last,
              s.holds(at), let l = p.levels.last ?? nil else { return nil }
        return s.level(numbered: l, at: at)
    }

    /// How far along its walk they are.
    /// - Parameter at: where they are on the journey
    private func metres(_ at: StepPlace?) -> Double {
        max(
            0,
            (at.flatMap { $0.i == step ? $0.kmIn * 1000 : nil } ?? 0) - before
        )
    }

    /// For the level that is shown. nil: they are not at the station yet, or have left it.
    func play(at: StepPlace?) -> LevelGuide.Play? {
        guard isFollowed else { return .init(step: -1 - step, way: way) }
        guard let way, let span else { return .init(step: step, level: level) }
        let m = metres(at)
        guard m > span.lowerBound - Self.ahead,
              m < span.upperBound + Self.after || span.upperBound - span.lowerBound < 1 else { return nil }
        return .init(step: step, way: way, metres: m)
    }

    /// For the phone's sensors: on their walk as far as they are, or at the platform.
    func start(at: StepPlace?) -> Start? {
        guard isFollowed else { return nil }
        if let way, line.count > 1 {
            let m = metres(at)
            return .init(
                key: "walk \(step)",
                level: way.level(at: m),
                place: LiveGeo.pointAt(line, LiveGeo.cumKm(line), km: m / 1000)
            )
        }
        guard let level, let place else { return nil }
        return .init(key: "wait \(step)", level: level, place: place, isWaiting: true)
    }
}
