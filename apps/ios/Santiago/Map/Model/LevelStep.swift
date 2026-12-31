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
    /// The walk by levels, and its line.
    private(set) var walk: LevelGuide.Walk?
    private(set) var line: [CLLocationCoordinate2D] = []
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

    /// nil: it has nothing to do with this station.
    /// - Parameter isAboard: they are on a ride already
    init?(_ i: Int, of t: JourneyTimeline, in s: LevelScene, isFollowed: Bool, isAboard: Bool = false) {
        guard t.steps.indices.contains(i) else { return nil }
        let st = t.steps[i]
        (step, self.isFollowed, day) = (i, isFollowed, st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) })
        if st.isFoot {
            guard let w = Self.walk(st, in: s) else { return nil }
            (walk, line) = (w, st.parts?.coordinates ?? [])
            return
        }
        // (on the platform, before it comes; on the train there is nothing to look at but the way)
        guard st.kind == .ride, !isAboard, let n = st.ride, case let r = t.rides[n],
              case let at = r.from.quay.pos.coordinate, StationLevels.key(uic: r.from.uic) == s.key || s.holds(at),
              let l = s.level(
                  of: r.line.mode,
                  platform: r.from.quay.label,
                  at: at,
                  walk: t.steps.indices.contains(i - 1) ? Self.walk(t.steps[i - 1], in: s)?.end : nil
              ) else { return nil }
        (level, place) = (l, at.isZeroCoordinate ? nil : at)
    }

    /// nil: it is no walk, or has no part in this station.
    private static func walk(_ st: JourneyStep, in s: LevelScene) -> LevelGuide.Walk? {
        guard st.isFoot, let p = st.parts else { return nil }
        return s.walk(p.coordinates, levels: p.levels)
    }

    /// How far along its walk they are.
    /// - Parameter at: where they are on the journey
    private func metres(_ at: StepPlace?) -> Double {
        max(
            0,
            (at.flatMap { $0.i == step ? $0.kmIn * 1000 : nil } ?? 0) - before
        )
    }

    /// For the level that is shown. (A platform that is only looked at shows none.)
    func play(at: StepPlace?) -> LevelGuide.Play {
        .init(step: "\(step)", followed: isFollowed, walk: walk, metres: metres(at),
              level: isFollowed ? level : nil)
    }

    /// For the phone's sensors: on their walk as far as they are, or at the platform.
    func start(at: StepPlace?) -> Start? {
        guard isFollowed else { return nil }
        if let walk, line.count > 1 {
            let m = metres(at)
            return .init(
                key: "walk \(step)",
                level: walk.way.level(at: m),
                place: LiveGeo.pointAt(line, LiveGeo.cumKm(line), km: m / 1000)
            )
        }
        guard let level, let place else { return nil }
        return .init(key: "wait \(step)", level: level, place: place, isWaiting: true)
    }
}
