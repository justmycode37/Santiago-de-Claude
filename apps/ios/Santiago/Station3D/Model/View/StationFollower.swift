import Foundation

/// Where you are in the station view: on the way or off it, which step you are at, and how far you have come
/// (station3d-solid.ts `setUser`). The step follows you once two fixes agree on it or you are 3 m into the next one,
/// unless you turned to a step yourself within the last 20 s.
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

    static let nearM = 150.0, onWayM = 25.0, maxAccuracy = 40.0, manualS = 20.0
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
        let b = model.bbox, p = fix.xy, acc = max(1, fix.accuracy.flatMap { $0.isFinite ? $0 : nil } ?? 25)
        if hypot(max(b.x - p.x, 0, p.x - b.z), max(b.y - p.y, 0, p.y - b.w)) > Self.nearM {
            state = State(away: hypot(p.x - (b.x + b.z) / 2, p.y - (b.y + b.w) / 2))
            if !playing { along = nil }
            return nil
        }
        let sureLevel = fix.sure ? fix.level : nil
        let snap = route
            .flatMap { $0.same ? nil : StationRouter.snap($0, p, hint: .init(last: last, level: sureLevel)) }
        let sameFloor = snap
            .map { s in
                sureLevel
                    .map { abs(s.point.level - $0) < 0.6 || !StationPlan.isWalk(route!.steps[s.step].kind) } ?? true
            } ??
            true
        let onWay = snap
            .map { sameFloor && acc <= Self.maxAccuracy && $0.dist <= max(10, min(acc, Self.onWayM)) } ?? false
        var turn: Int?
        if let snap, let route, onWay {
            last = snap
            if !playing {
                along = snap.along
                if now - manualAt > Self.manualS {
                    if snap.step != current {
                        seen = snap.step == candidate ? seen + 1 : 1
                        candidate = snap.step
                        if seen >= 2 ||
                            (snap.step > current && snap.along - route.dists[route.steps[snap.step].from] > 3)
                        {
                            turn = snap.step; candidate = -1; seen = 0
                        }
                    } else { seen = 0 }
                }
            }
        } else if !playing { along = nil }
        let shown = fix.level ?? (onWay ? snap!.point.level : state.level ?? (current >= 0 ? route.map { $0.steps[min(
            current,
            $0.steps.count - 1
        )].level } : nil) ?? 0)
        state = State(
            visible: true,
            xy: p,
            level: fix.level,
            levelProb: fix.levelProb,
            levelProbs: fix.levelProbs ?? [:],
            accuracy: acc,
            onWay: onWay,
            step: onWay ? snap?.step : nil,
            shownLevel: shown,
            heading: fix.heading
        )
        return turn
    }
}
