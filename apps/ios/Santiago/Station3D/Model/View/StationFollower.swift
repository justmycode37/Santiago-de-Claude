import Foundation

/// The scene keeps only the last accepted fix and the pending step between Rust queries.
nonisolated struct StationFollower: Sendable {
    /// A position from the phone: on a floor when that is known.
    struct Fix: Hashable, Sendable {
        var xy: Station3D.XY
        var level: Double?
        /// The floor is certain.
        var sure = false
        var levelProb: Double?
        var levelProbs: [Double: Double]?
        var accuracy: Double?
        var heading: Double?
    }
    struct State: Hashable, Sendable {
        var visible = false
        /// Metres to the station when you are not in it.
        var away: Double?
        var xy: Station3D.XY?
        var level: Double?
        var levelProb: Double?
        var levelProbs: [Double: Double] = [:]
        var accuracy = 25.0
        var onWay = false
        var step: Int?
        /// The level your point is drawn on.
        var shownLevel = 0.0
        var heading: Double?
    }

    private(set) var state = State()
    /// Metres along the way; nil off it.
    private(set) var along: Double?
    private var last: StationRouter.Snap?
    private var candidate = -1, seen = 0
    var manualAt = -Double.infinity

    /// A new way: what was known of the old one is forgotten.
    mutating func reset() {
        last = nil; along = nil; candidate = -1; seen = 0
    }

    /// Takes a fix; gives the step to turn to, if you have reached another.
    mutating func take(
        _ fix: Fix?,
        model: Station3D.Model,
        route: StationRouter.Route?,
        step current: Int,
        playing: Bool,
        now: Double
    ) -> Int? {
        guard let fix else { state = State(); if !playing { along = nil }; return nil }
        let path = route.flatMap { $0.same ? nil : $0 }
        let request = StationRouter.FollowRequest(
            points: path?.points ?? [], dists: path?.dists ?? [],
            steps: path?.steps.map { .init(kind: $0.kind.rawValue, from: $0.from, to: $0.to) } ?? [],
            xy: fix.xy, bbox: model.bbox, hint: last,
            level: fix.sure ? fix.level : nil, accuracy: fix.accuracy.flatMap { $0.isFinite ? $0 : nil },
            current: current, candidate: candidate, seen: seen,
            manualAgo: manualAt.isFinite ? now - manualAt : nil, playing: playing
        )
        let result: StationRouter.FollowResult? = Rules.ask(.stationSteps, ["follow": request])
        guard let result, let acc = result.accuracy, let onWay = result.onWay else {
            state = State(away: result?.away)
            if !playing { along = nil }
            return nil
        }
        let snap = result.snap
        if onWay { last = snap }
        if !playing { along = onWay ? snap?.along : nil }
        candidate = result.candidate ?? -1
        seen = result.seen ?? 0
        let shown = fix.level ?? (onWay ? snap?.point.level : state.level)
            ?? (route.flatMap { $0.steps.indices.contains(current) ? $0.steps[current].level : nil } ?? 0)
        state = State(
            visible: true,
            xy: fix.xy,
            level: fix.level,
            levelProb: fix.levelProb,
            levelProbs: fix.levelProbs ?? [:],
            accuracy: acc,
            onWay: onWay,
            step: onWay ? snap?.step : nil,
            shownLevel: shown,
            heading: fix.heading
        )
        return result.turn
    }
}
