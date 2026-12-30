import Foundation
import Synchronization

/// Local session calls wait separately for the timetable and the answer. A failed
/// query never changes transport. Cached methods also restrict file downloads.
nonisolated final class LocalQueries: Sendable {
    let local: LocalEngine
    private let timetableOnly = Mutex(false)
    /// Tell the UI when a journey or board first has timetable data only.
    let aloneBegan: AsyncStream<Void>
    private let tellAlone: AsyncStream<Void>.Continuation

    /// How long a plan waits until the engine is there (`comesS`), and until the kept timetable is open again.
    private let comesS: Double, opensS: Double

    init(
        _ local: LocalEngine,
        comesS: Double = LocalQueries.comesS,
        opensS: Double = EnginePolicy.reopenPlanS
    ) {
        self.local = local
        (self.comesS, self.opensS) = (comesS, opensS)
        (aloneBegan, tellAlone) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// So long a plan waits for the timetable to come and to be opened (seconds), and so often the server is asked for it again meanwhile.
    static let comesS = 240.0, tries = 3

    /// Before the timetable is there a plan waits for it, anything else only as long as its answer may take.
    /// - Parameter waits: false: not at all, for who asks again by itself
    func call<T: Sendable>(_ method: String, _ request: Data, liveOnly: Bool, within seconds: Double,
                           waits: Bool = true,
                           read: @Sendable (Data) throws -> T) async throws -> T
    {
        try Task.checkCancellation()
        let isPlan = method == EnginePolicy.cachedPlan || method == "Plan"
        // (a held ride may ask while the phone is locked: the session knows about that)
        if !local.isReady, method != EnginePolicy.cachedRefresh {
            let stand = !waits ? local.stand : await local.comes(
                within: isPlan ? comesS : seconds,
                tries: isPlan ? Self.tries : 1
            )
            try Task.checkCancellation()
            guard stand == .ready else {
                throw KanteError(reason: stand.mayCome ? .notYet : .private, stand: stand)
            }
        }
        // A plan can wake the kept timetable. Give opening its own limit before timing the plan.
        let opening = isPlan ? AsyncStream<Void>.makeStream() : nil
        let work = Task { [local] in
            await local.ask(method, request, alone: true, opened: opening?.continuation)
        }
        if let opening {
            let ready: Bool? = await Within.seconds(opensS) {
                var events = opening.stream.makeAsyncIterator()
                _ = await events.next()
                return true
            }
            guard ready == true else {
                work.cancel()
                try Task.checkCancellation()
                throw KanteError(reason: .notYet, stand: local.stand)
            }
        }
        let answer = await Within.seconds(seconds) { await work.value }
        if answer == nil { work.cancel() }
        try Task.checkCancellation()
        switch answer {
        case nil, .some(.none): throw KanteError(reason: .private)
        case .notYet: throw KanteError(reason: .notYet, stand: local.isReady ? .loading(nil) : local.stand)
        case .noWays(let ways):
            throw KanteError(reason: .notYet, stand: local.ways ?? (ways == .held ? .waysFailed : .waysComing))
        case .refused(let code, let said): throw KanteError.status(code, message: said)
        case .done(let data, let isLive):
            guard !liveOnly || isLive, let value = try? read(data) else { throw KanteError(reason: .private) }
            if isPlan || method == "Departures" { note(isAlone: !isLive) }
            return value
        }
    }

    private func note(isAlone: Bool) {
        let began = timetableOnly.withLock { s in
            defer { s = isAlone }
            return isAlone && !s
        }
        if began { tellAlone.yield() }
    }
}
