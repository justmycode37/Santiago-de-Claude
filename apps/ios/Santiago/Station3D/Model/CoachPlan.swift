import Foundation

/// Which coach to take on a train ride, chosen once for the whole ride, and together with the trains before and after it
/// (train-layout.ts, "planCoach"): among the coaches that suit you (your class, open, a wheelchair space when you need
/// one, in the part of a dividing train that goes where you get off), the one with the shortest walk to its door where
/// you get on plus from its door where you get off. Crowding does not take part: the open forecast is one figure per
/// class for the whole train, which cannot tell two coaches apart.
nonisolated struct CoachPlan: Sendable {
    typealias Door = TrainLayout.Door
    struct End: Hashable, Sendable { var idx: Int; var door: Door?; var seconds: Int? }
    enum Missing: String, Sendable { case portion, travelClass = "class", wheelchair, unreachable, unmatched }
    enum Weighed: String, Sendable { case walkIn = "in", walkOut = "out" }
    /// Not a coach of your class but the nearest door of the train: of its coaches, over the timetable's sectors, or of
    /// four coaches where the way reaches the platform.
    enum Nearest: String, Sendable { case formation, sectors, arrival }
    /// How the train was laid for the nearest door.
    struct Lay: Sendable { var sectors: [String]; var around: Station3D.XY?; var maxLen: Double? }

    var coachID: String?
    var board: End?
    var alight: End?
    var missing: Missing?
    /// The walks the choice weighed.
    var weighed: [Weighed] = []
    var nearest: Nearest?
    var lay: Lay?

    /// The candidate with the shortest walk in plus out. A side weighed for some candidates rules out those it has no
    /// way for; a side weighed for none does not count. Ties: the shorter walk in, then the order given.
    struct Candidate: Hashable, Sendable { var id: String; var inS: Double?; var outS: Double? }
    static func pick(_ cands: [Candidate]) -> String? {
        let weighIn = cands.contains { $0.inS != nil }, weighOut = cands.contains { $0.outS != nil }
        let ok = cands.filter { c in
            (!weighIn || (c.inS.map(\.isFinite) ?? false)) && (!weighOut || (c.outS.map(\.isFinite) ?? false))
        }
        guard var best = ok.first else { return nil }
        func tot(_ c: Candidate) -> Double {
            (weighIn ? c.inS! : 0) + (weighOut ? c.outS! : 0)
        }
        for c in ok.dropFirst()
            where tot(c) < tot(best) - 0.5 ||
            (abs(tot(c) - tot(best)) <= 0.5 && (c.inS ?? 0) < (best.inS ?? 0)) { best = c }
        return best.id
    }
}

/// Chooses coaches; an answer is worked out once per ride and settings.
nonisolated final class CoachPlanner: Sendable {
    typealias Endpoint = StationRouter.Endpoint
    typealias Door = TrainLayout.Door

    struct Settings: Sendable {
        var travelClass = 2
        var prefs = StationRouter.Prefs()
        var key: String {
            "\(travelClass)\(prefs.wheelchair ? "w" : "")\(prefs.stepFree ? "s" : "")\(prefs.fewerStairs ? "f" : "")\(prefs.noEscalators ? "e" : "")|\(prefs.walkKmh)|\(prefs.day ?? "")"
        }
    }

    private let formation: @Sendable (StationTrain) async -> TrainFormationStore.Got
    private let loadModel: @Sendable (String) async -> Station3D.Model?
    private let route: @Sendable (Station3D.Model, Endpoint, Endpoint, StationRouter.Prefs) -> StationRouter.Route?
    private struct Planned: Sendable { var plan: CoachPlan?; var again = false }
    private let plans: AnswerCache<Planned>
    private let chains: AnswerCache<[String: CoachPlan]?>
    /// Seconds after which a question that could not be answered may be asked again.
    private static let retryS = 3.0
    /// A walk that keeps your access settings ranks before any that had to break them, then the shortest.
    private static let relaxedS = 1e5

    init(now: @escaping @Sendable () -> Date = { Date() },
         formation: @escaping @Sendable (StationTrain) async -> TrainFormationStore
             .Got = { await TrainFormationStore.shared.formation(of: $0) },
         loadModel: @escaping @Sendable (String) async -> Station3D.Model?,
         route: @escaping @Sendable (Station3D.Model, Endpoint, Endpoint, StationRouter.Prefs) -> StationRouter
             .Route? = { StationRouter.route(
                 $0,
                 from: $1,
                 to: $2,
                 prefs: $3,
                 isDrawn: false
             ) })
    {
        self.formation = formation; self.loadModel = loadModel; self.route = route
        plans = .init(now: now); chains = .init(now: now)
    }

    /// The coach for a ride; nil when its formation is not known.
    func plan(_ t: StationTrain, _ settings: Settings) async -> CoachPlan? {
        await plans
            .value("\(t.id)|\(settings.key)",
                   keep: { $0.again ? Self.retryS : $0.plan != nil ? .infinity : 0 })
            { [self] in
                guard t.chain.count > 1 else { return Planned(plan: await single(t, settings)) }
                let ch = t.chain
                let all = await chains.value(
                    "\(ch.map(\.id).joined(separator: ">"))|\(settings.key)",
                    keep: { $0 == nil ? Self.retryS : .infinity }
                ) { [self] in
                    await chainPlan(ch, settings)
                }
                if let p = all?[t.id] { return Planned(plan: p) }
                return Planned(plan: await single(t, settings), again: all == nil)
            }.plan
    }

    // MARK: - One stop of the way

    private struct Pick: Sendable { var i: Int; var ia: Int; var id: String }
    private struct Stage: Sendable {
        var t: StationTrain; var atB: [TrainCoach]; var atA: [TrainCoach]?; var picks: [Pick]
    }
    private enum Staged: Sendable { case ready(Stage), missing(CoachPlan.Missing), later, unknown }

    private func stage(_ ride: StationTrain, _ s: Settings) async -> Staged {
        let t = ride.with(role: .board), f = await formation(t), at = TrainFormationStore.coaches(f, at: t)
        guard let atB = at.coaches else { return at.missing == .failed || at.missing == .pending ? .later : .unknown }
        let atA = t.through ? TrainFormationStore.coaches(f, at: t.with(role: .alight)).coaches : nil
        let fit = TrainFormation.coachesFor(atB, travelClass: s.travelClass, wheelchair: s.prefs.wheelchair)
        switch fit.missing {
        case .portion: return .missing(.portion)
        case .travelClass: return .missing(.travelClass)
        case .wheelchair: return .missing(.wheelchair)
        case nil: break
        }
        let picks = fit.picks.map { i in Pick(i: i, ia: atA?.firstIndex { $0.id == atB[i].id } ?? -1, id: atB[i].id) }
            .filter { atA == nil || $0.ia >= 0 }
        return picks.isEmpty ? .missing(.unmatched) : .ready(Stage(t: ride, atB: atB, atA: atA, picks: picks))
    }

    private struct Walk<Item> { var item: Item; var seconds: Int; var rank: Double }

    private static func best<T>(_ items: [T], _ run: (T) -> StationRouter.Route?) -> Walk<T>? {
        var best: Walk<T>?
        for item in items {
            guard let r = run(item) else { continue }
            let rank = Double(r.seconds) + (r.relaxed.isEmpty ? 0 : relaxedS)
            if best == nil || rank < best!.rank { best = Walk(item: item, seconds: r.seconds, rank: rank) }
        }
        return best
    }

    private static func stop(_ end: StationTrain.End, _ d: Door) -> Endpoint {
        .stop(StationRouter.StopRef(uic: end.uic, ref: end.ref, sector: d.sector, at: d.xy))
    }

    private func laid(_ end: StationTrain.End,
                      _ coaches: [TrainCoach]) async -> (model: Station3D.Model, layout: TrainLayout)?
    {
        guard let key = end.key, let model = await loadModel(key), let layout = TrainLayout.layout(
            model,
            ref: end.ref,
            coaches: coaches
        ), !layout.guessed
        else { return nil }
        return (model, layout)
    }

    /// One end of the ride in its station's model: the best door of each coach for the walk to it or from it.
    private struct Side { var layout: TrainLayout; var best: [Int: Walk<Door>] }

    private func side(
        _ end: StationTrain.End,
        _ coaches: [TrainCoach],
        _ indices: [Int],
        into: Bool,
        anchor: Anchor?,
        _ s: Settings
    ) async -> Side? {
        guard let anchor, let (model, layout) = await laid(end, coaches) else { return nil }
        let from = anchor.endpoint(in: model)
        var out: [Int: Walk<Door>] = [:]
        for idx in Set(indices).sorted() {
            out[idx] = Self.best(layout.doors(of: idx)) { door in
                let at = Self.stop(end, door)
                guard let r = into ? route(model, from, at, s.prefs) : route(model, at, from, s.prefs), !r.incomplete,
                      into ? r.toAt || r.toSectors?.isEmpty == false : r.fromAt || r.fromSectors?.isEmpty == false
                else { return nil }
                return r
            }
        }
        return Side(layout: layout, best: out)
    }

    private enum Anchor: Sendable {
        case point(Station3DPoint), endpoint(Endpoint)
        func endpoint(in model: Station3D.Model) -> Endpoint {
            switch self { case .point(let p): p.endpoint(in: model); case .endpoint(let e): e }
        }
    }

    /// Where the walk to the train starts: at the door of the train you come from, when its coach is known.
    private func anchorIn(_ t: StationTrain, _ s: Settings) async -> Anchor? {
        if var via = t.board.via, via.alight.key == t.board.key {
            let chain = !via.chain.isEmpty ? via.chain : t.chain.contains { $0.id == via.id } ? t.chain : []
            via.chain = chain; via.role = .alight
            if let door = await plan(via, s)?.alight?.door { return .endpoint(Self.stop(via.alight, door)) }
        }
        return t.board.walk.map(Anchor.point)
    }

    private func end(
        _ e: StationTrain.End,
        _ coaches: [TrainCoach],
        _ layout: TrainLayout?,
        _ idx: Int,
        _ door: Door?,
        _ seconds: Int?
    ) async -> CoachPlan.End {
        if let door { return .init(idx: idx, door: door, seconds: seconds) }
        let L = if let layout { layout as TrainLayout? } else { await laid(e, coaches)?.layout }
        return .init(idx: idx, door: L?.doors(of: idx).first, seconds: seconds)
    }

    private static func weighed(_ i: Bool,
                                _ o: Bool) -> [CoachPlan.Weighed]
    {
        (i ? [.walkIn] : []) + (o ? [.walkOut] : [])
    }

    // MARK: - One train

    private func single(_ t: StationTrain, _ s: Settings) async -> CoachPlan? {
        guard t.isTrain, t.through || t.role != .alight else { return nil }
        let st: Stage
        switch await stage(t, s) {
        case .ready(let x): st = x
        case .missing(let m): return CoachPlan(missing: m)
        case .later, .unknown: return nil
        }
        let sideB = await side(t.board, st.atB, st.picks.map(\.i), into: true, anchor: anchorIn(t, s), s)
        var sideA: Side?
        if t.through, let atA = st.atA { sideA = await side(
            t.alight,
            atA,
            st.picks.map(\.ia),
            into: false,
            anchor: t.alight.walk.map(Anchor.point),
            s
        ) }
        let cands = st.picks.map { p in
            CoachPlan.Candidate(
                id: p.id,
                inS: sideB.map { $0.best[p.i]?.rank ?? .infinity },
                outS: sideA.map { $0.best[p.ia]?.rank ?? .infinity }
            )
        }
        let weighed = Self.weighed(sideB != nil, sideA != nil)
        guard let id = CoachPlan.pick(cands), let p = st.picks.first(where: { $0.id == id }) else { return CoachPlan(
            missing: .unreachable,
            weighed: weighed
        ) }
        let b = sideB?.best[p.i], a = sideA?.best[p.ia]
        var out = CoachPlan(
            coachID: id,
            board: await end(t.board, st.atB, sideB?.layout, p.i, b?.item, b?.seconds),
            weighed: weighed
        )
        if let atA = st.atA,
           p.ia >= 0 { out.alight = await end(t.alight, atA, sideA?.layout, p.ia, a?.item, a?.seconds) }
        return out
    }

    // MARK: - Trains in a row

    private struct Hop: Sendable { var from: Door; var to: Door }
    private struct Change { var LA: TrainLayout; var LB: TrainLayout; var walks: [Int: [Int: Walk<Hop>]] }

    /// The walks of a change from each coach that may be got off to each that may be got on.
    private func change(_ a: Stage, _ b: Stage, _ s: Settings) async -> Change? {
        guard let key = a.t.alight.key, key == b.t.board.key, let model = await loadModel(key),
              let LA = TrainLayout.layout(model, ref: a.t.alight.ref, coaches: a.atA), let LB = TrainLayout.layout(
                  model,
                  ref: b.t.board.ref,
                  coaches: b.atB
              ),
              !LA.guessed, !LB.guessed else { return nil }
        var walks: [Int: [Int: Walk<Hop>]] = [:]
        for pa in a.picks {
            for pb in b.picks {
                let hops = LA.doors(of: pa.ia).flatMap { from in LB.doors(of: pb.i).map { Hop(from: from, to: $0) } }
                walks[pa.ia, default: [:]][pb.i] = Self.best(hops) { h in
                    route(model, Self.stop(a.t.alight, h.from), Self.stop(b.t.board, h.to), s.prefs)
                        .flatMap { $0.incomplete ? nil : $0 }
                }
            }
        }
        return Change(LA: LA, LB: LB, walks: walks)
    }

    /// The coaches of trains that follow each other with a change between, all walks added up; empty: to be planned one
    /// by one; nil: a formation could not be read now.
    private func chainPlan(_ chain: [StationTrain], _ s: Settings) async -> [String: CoachPlan]? {
        var ready: [Stage] = [], later = false
        for t in chain {
            switch await stage(t, s) {
            case .ready(let x) where x.atA != nil: ready.append(x)
            case .later: later = true
            default: return [:]
            }
        }
        if later { return nil }
        let S = ready, n = S.count
        async let firstSide = side(
            S[0].t.board,
            S[0].atB,
            S[0].picks.map(\.i),
            into: true,
            anchor: S[0].t.board.walk.map(Anchor.point),
            s
        )
        async let lastSide = side(
            S[n - 1].t.alight,
            S[n - 1].atA!,
            S[n - 1].picks.map(\.ia),
            into: false,
            anchor: S[n - 1].t.alight.walk.map(Anchor.point),
            s
        )
        var changes: [Change?] = []
        for k in 0 ..< (n - 1) { changes.append(await change(S[k], S[k + 1], s)) }
        let first = await firstSide, last = await lastSide
        if first == nil, last == nil, changes.allSatisfy({ $0 == nil }) { return [:] }

        var dp: [(cost: Double, path: [Pick])] = S[0].picks.map { p in (
            first.map { $0.best[p.i]?.rank ?? .infinity } ?? 0,
            [p]
        ) }
        for k in 1 ..< n {
            dp = S[k].picks.map { pb in
                var best: (cost: Double, path: [Pick]) = (.infinity, [])
                for prev in dp where prev.cost.isFinite {
                    let c = prev
                        .cost + (changes[k - 1].map { $0.walks[prev.path[k - 1].ia]?[pb.i]?.rank ?? .infinity } ?? 0)
                    if c < best.cost { best = (c, prev.path + [pb]) }
                }
                return best
            }
        }
        var win: (cost: Double, path: [Pick]) = (.infinity, [])
        for x in dp where x.cost.isFinite {
            let c = x.cost + (last.map { $0.best[x.path[n - 1].ia]?.rank ?? .infinity } ?? 0)
            if c < win.cost { win = (c, x.path) }
        }
        guard win.cost.isFinite else { return [:] }
        var out: [String: CoachPlan] = [:]
        for k in 0 ..< n {
            let st = S[k], p = win.path[k]
            let before = k > 0 ? changes[k - 1] : nil, after = k < n - 1 ? changes[k] : nil
            let inW = k == 0 ? first?.best[p.i] : nil, outW = k == n - 1 ? last?.best[p.ia] : nil
            let chIn = k > 0 ? before?.walks[win.path[k - 1].ia]?[p.i] : nil,
                chOut = k < n - 1 ? after?.walks[p.ia]?[win.path[k + 1].i] : nil
            out[st.t.id] = CoachPlan(
                coachID: p.id,
                board: await end(
                    st.t.board,
                    st.atB,
                    k > 0 ? before?.LB : first?.layout,
                    p.i,
                    inW?.item ?? chIn?.item.to,
                    inW?.seconds ?? chIn?.seconds
                ),
                alight: await end(
                    st.t.alight,
                    st.atA!,
                    k < n - 1 ? after?.LA : last?.layout,
                    p.ia,
                    outW?.item ?? chOut?.item.from,
                    outW?.seconds ?? chOut?.seconds
                ),
                weighed: Self.weighed(k > 0 ? before != nil : first != nil, k < n - 1 ? after != nil : last != nil)
            )
        }
        return out
    }

    // MARK: - The nearest door

    /// No coach of your class can be chosen: the door of the train nearest the way. With the formation, the nearest
    /// open coach with seats; without it, the train laid over the timetable's sectors, or four coaches round where the
    /// way reaches the platform (`around`).
    func nearestDoor(
        _ t: StationTrain,
        _ s: Settings,
        sectors: [String],
        around: Station3D.XY?,
        coaches: [TrainCoach]? = nil,
        missing: CoachPlan.Missing? = nil
    ) async -> CoachPlan? {
        if !t.isTrain || t
            .role != .board || (coaches != nil && (missing == .portion || missing == .unmatched)) { return nil }
        if t.section != nil && !(coaches?.contains { $0.reaches == true } ?? false) { return nil }
        guard let key = t.board.key, let model = await loadModel(key),
              let anchor = await anchorIn(t, s)?.endpoint(in: model) else { return nil }
        let known = !sectors.isEmpty, pk = StationRouter.platformKey(t.board.ref)
        var all: [String] = []
        for x in model.sectors
            where StationRouter.platformKey(x.ref) == pk && !all.contains(x.name) { all.append(x.name) }
        let lay: CoachPlan.Lay? = coaches != nil ? nil : known ? .init(sectors: sectors) : .init(
            sectors: all,
            around: around,
            maxLen: 4 * TrainLayout.coachM
        )
        guard let layout = TrainLayout.layout(
                  model,
                  ref: t.board.ref,
                  coaches: coaches,
                  sectors: lay?.sectors ?? [],
                  around: lay?.around,
                  maxLen: lay?.maxLen
              ),
              !layout.guessed, !layout.cars.isEmpty else { return nil }
        let reach = coaches?.contains { $0.reaches == true } ?? false
        let doors = layout.cars.filter { car in
            guard coaches != nil else { return true }
            guard let c = car.coach else { return false }
            return !c.closed && c.hasSeats && c.reaches != false && (!reach || c.reaches == true)
        }.flatMap { car in layout.doors(of: car.idx).map { (idx: car.idx, door: $0) } }
        let best = Self.best(doors) { x in
            guard let r = route(model, anchor, Self.stop(t.board, x.door), s.prefs), !r.incomplete, r.toAt,
                  let e = r.points.last, hypot(e.x - x.door.xy.x, e.y - x.door.xy.y) < 9 else { return nil }
            return r
        }
        guard let best else { return nil }
        return CoachPlan(
            coachID: coaches.map { $0[best.item.idx].id },
            board: .init(idx: best.item.idx, door: best.item.door, seconds: best.seconds),
            weighed: [.walkIn],
            nearest: coaches != nil ? .formation : known ? .sectors : .arrival,
            lay: lay
        )
    }
}
