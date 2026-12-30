import Foundation

/// Where a formation comes from: the engine (`KanteClient`), or a stand-in in tests.
nonisolated protocol TrainEngine: Sendable {
    /// No engine is configured.
    var isOff: Bool { get }
    func formation(evu: String, day: String, train: String) async throws -> Kante_V1_Formation
}

nonisolated extension KanteClient: TrainEngine {
    var isOff: Bool { baseURL == nil }
    func formation(evu: String, day: String, train: String) async throws -> Kante_V1_Formation {
        var req = Kante_V1_FormationRequest()
        req.evu = evu; req.date = day; req.train = train
        return try await formation(req)
    }
}

/// Answers kept for a while: the same question asked twice is one request; an answer not worth keeping is asked again.
/// With every new answer those whose time is over go, and of more than `limit` the ones not asked for the longest.
actor AnswerCache<Value: Sendable> {
    /// `until`: nil while it is waited for.
    private struct Item { let id: UUID; let task: Task<Value, Never>; var until: Date?; var used: Int }
    private var items: [String: Item] = [:]
    private var uses = 0
    private let limit: Int
    private let now: @Sendable () -> Date
    init(limit: Int = 64, now: @escaping @Sendable () -> Date = { Date() }) {
        self.limit = max(1, limit); self.now = now
    }

    /// How many answers there are, with those waited for.
    var count: Int { items.count }

    /// `keep`: how many seconds the answer holds (0: not at all, infinity: as long as the app runs).
    func value(
        _ id: String,
        fresh: Bool = false,
        keep: @escaping @Sendable (Value) -> TimeInterval,
        make: @escaping @Sendable () async -> Value
    ) async -> Value {
        uses += 1
        if !fresh, let hit = items[id], hit.until.map({ $0 > now() }) ?? true {
            items[id]?.used = uses
            return await hit.task.value
        }
        let mine = UUID(), task = Task { await make() }
        items[id] = Item(id: mine, task: task, until: nil, used: uses)
        let v = await task.value
        if items[id]?.id == mine {
            let s = keep(v)
            // (it counts as used now, not when it was asked for: it may have taken long)
            uses += 1
            items[id]?.used = uses
            if s <= 0 { items[id] = nil }
            else { items[id]?.until = s.isFinite ? now().addingTimeInterval(s) : .distantFuture }
            tidy()
        }
        return v
    }

    private func tidy() {
        let t = now()
        items = items.filter { $0.value.until.map { $0 > t } ?? true }
        let answered = items.filter { $0.value.until != nil }
        guard answered.count > limit else { return }
        for old in answered.sorted(by: { $0.value.used < $1.value.used })
            .prefix(answered.count - limit) { items[old.key] = nil }
    }

    /// Lets go of every answer; what is waited for stays.
    func letGo() {
        items = items.filter { $0.value.until == nil }
    }
}

/// The formation at one platform and the local forecast at the boarding stop.
nonisolated struct TrainShown: Sendable {
    enum Missing: Sendable { case nokey, noFormation, failed, operatorUnknown, unplaced }
    var train: StationTrain
    var coaches: [TrainCoach]?
    /// The coaches in order, where the formation has no sectors at this stop.
    var unplaced: [TrainCoach]?
    var sectors: [String]
    var crowd: TrainCrowd?
    var missing: Missing?
    var retry: Bool { missing == .failed }
}

/// Journey and station views share a single GetFormation request for each operator, train and day.
nonisolated final class TrainFormationStore: Sendable {
    static let shared = TrainFormationStore()

    struct Got: Sendable {
        var formation: Kante_V1_Formation?
        var missing: TrainShown.Missing?
    }

    private let engine: any TrainEngine
    private let formations: AnswerCache<Got>

    init(engine: any TrainEngine = KanteClient.shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.engine = engine
        formations = .init(now: now)
    }

    func letGo() async {
        await formations.letGo()
    }

    private func fromEngine(_ evu: String, _ day: String, _ number: String) async -> Got {
        if engine.isOff { return Got(missing: .nokey) }
        do { return Got(formation: try await engine.formation(evu: evu, day: day, train: number)) }
        catch let e as KanteError {
            switch e.code {
            case KanteError.failedPrecondition, 12: return Got(missing: .nokey) // 12: UNIMPLEMENTED
            case KanteError.notFound: return Got(missing: .noFormation)
            default: return Got(missing: e.reason == .off ? .nokey : .failed)
            }
        } catch { return Got(missing: .failed) }
    }

    func formation(of t: StationTrain, fresh: Bool = false) async -> Got {
        await formation(operatorName: t.operatorName, number: t.number, day: t.day,
                        fromPublicPlan: t.fromPublicPlan, fresh: fresh)
    }

    func formation(operatorName: String, number: String, day: String,
                   fromPublicPlan: Bool, fresh: Bool = false) async -> Got
    {
        // Reject private rides before joining any public cache entry or starting a retry.
        guard fromPublicPlan else { return Got(missing: .nokey) }
        let train = Int(number).map(String.init) ?? number
        guard let evu = TrainFormation.evu(of: operatorName), !train.isEmpty, train != "0" else {
            return Got(missing: .operatorUnknown)
        }
        return await formations.value(
            "\(evu)|\(day)|\(train)",
            fresh: fresh,
            keep: { $0.missing == .failed ? 0 : 180 }
        ) {
            [self] in await fromEngine(evu, day, train)
        }
    }

    /// The coaches a formation has at the end of the ride the train is shown at.
    static func coaches(_ f: Got,
                        at t: StationTrain) -> (
        coaches: [TrainCoach]?,
        unplaced: [TrainCoach]?,
        sectors: [String],
        missing: TrainShown.Missing?
    ) {
        let toUic = t.role == .board && !t.alight.uic.isEmpty ? t.alight.uic : nil
        guard let at = TrainFormation.atStop(f.formation, uic: t.uic, toUic: toUic,
                                             arriving: t.role == .alight, section: t.role == .board ? t.section : nil)
        else {
            return (nil, nil, [], f.formation != nil ? .noFormation : f.missing ?? .noFormation)
        }
        return at.sectors.isEmpty ? (nil, at.coaches, [], .unplaced) : (at.coaches, nil, at.sectors, nil)
    }

    func load(_ t: StationTrain, fresh: Bool = false) async -> TrainShown {
        let f = t.isTrain ? await formation(of: t, fresh: fresh) : Got(missing: .operatorUnknown)
        let at = Self.coaches(f, at: t)
        return TrainShown(
            train: t,
            coaches: at.coaches,
            unplaced: at.unplaced,
            sectors: at.sectors.isEmpty ? TrainFormation.sectorList(t.sectors) : at.sectors,
            crowd: t.isTrain ? t.occupancy : nil,
            missing: at.missing
        )
    }
}
