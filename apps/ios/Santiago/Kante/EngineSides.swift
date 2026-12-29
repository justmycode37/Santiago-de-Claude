import Foundation
import Synchronization

/// Runs the calls and timers chosen by the shared rules (engine/rust/crates/rules/src/sides.rs).
nonisolated final class EngineSides: Sendable {
    let local: LocalEngine
    private struct State { var downAt: Double?, isAlone = false }
    private let state = Mutex(State())
    private let clock: @Sendable () -> Double
    /// The app answers without the server from now on.
    let aloneBegan: AsyncStream<Void>
    private let tellAlone: AsyncStream<Void>.Continuation

    /// How long a plan waits until the engine is there (`comesS`), and until the kept timetable is open again.
    private let comesS: Double, opensS: Double

    init(
        _ local: LocalEngine,
        clock: @escaping @Sendable () -> Double = { AppClock.shared.steadyNow },
        comesS: Double = EngineSides.comesS,
        opensS: Double = 60
    ) {
        (self.local, self.clock) = (local, clock)
        (self.comesS, self.opensS) = (comesS, opensS)
        (aloneBegan, tellAlone) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    private var awayForMs: Int64? {
        state.withLock { $0.downAt }.flatMap { Int64(exactly: ((clock() - $0) * 1000).rounded(.towardZero)) }
    }
    /// The last answer was made in the app without the server: by the timetable, without delays.
    var isAlone: Bool { local.isReady && state.withLock { $0.isAlone } }
    /// The device is online again.
    func wake() {
        state.withLock { $0.downAt = nil }
        Task { await local.again(atOnce: true) }
    }

    /// So long a plan waits for the timetable to come and to be opened (seconds), and so often the server is asked for it again meanwhile.
    static let comesS = 240.0, tries = 3

    /// Private requests never enter the server race. A miss, including a missing map file, ends the request.
    /// Before the timetable is there a plan waits for it, anything else only as long as its answer may take.
    /// - Parameter waits: false: not at all, for who asks again by itself
    func cached<T: Sendable>(_ method: String, _ request: Data, liveOnly: Bool, within seconds: Double,
                             waits: Bool = true,
                             read: @Sendable (Data) throws -> T) async throws -> T
    {
        try Task.checkCancellation()
        // (a held ride may ask while the phone is locked: the session knows about that)
        if !local.isReady, method != "CachedRefresh" {
            let isPlan = method == "CachedPlan"
            let stand = !waits ? local.stand : await local.comes(
                within: isPlan ? comesS : seconds,
                tries: isPlan ? Self.tries : 1
            )
            try Task.checkCancellation()
            guard stand == .ready else {
                throw KanteError(reason: stand.mayCome ? .notYet : .private, stand: stand)
            }
        }
        let event = await here(method, request, isAlone: true, within: seconds, read)
        try Task.checkCancellation()
        switch event {
        case .here(let value, let timetable) where !liveOnly || !timetable: return value
        case .refused(let why): throw why
        case .notYet: throw KanteError(reason: .notYet, stand: local.isReady ? .loading(nil) : local.stand)
        case .noWays(let ways):
            throw KanteError(reason: .notYet, stand: local.ways ?? (ways == .held ? .waysFailed : .waysComing))
        default: throw KanteError(reason: .private)
        }
    }

    /// Passed from one decision to the next, for this question alone.
    private struct Race: Codable { var server: String, local: String, late: Bool }
    private struct Question: Encodable {
        var method: String, vias: Int, liveOnly: Bool, ready: Bool, awayForMs: Int64?, event: String, state: Race?
    }
    private struct Decision: Decodable {
        var state: Race, server: Bool, withinMs: Double?, timetable: Bool, afterMs: Double?
        var online: Bool?, finish: String?, alone: Bool
    }

    /// - Parameter isLiveOnly: by the timetable alone is no answer
    /// - Parameter read: the answer out of the message the app has made
    /// - Parameter there: asks the server
    /// - Returns: the answer, and whether it is by the timetable alone, without live data
    func answer<T: Sendable>(
        _ method: String,
        _ request: Data,
        vias: Int = 0,
        isLiveOnly: Bool = false,
        read: @escaping @Sendable (Data) throws -> T,
        there: @escaping @Sendable () async throws -> T
    ) async throws -> (T, isTimetable: Bool) {
        try Task.checkCancellation()
        var race: Race?
        func next(_ event: String) -> Decision? {
            let question = Question(method: method, vias: vias, liveOnly: isLiveOnly, ready: local.isReady,
                                    awayForMs: awayForMs, event: event, state: race)
            return Rules.ask("sides", question)
        }
        guard let start = next("start"), start.finish != "direct" else {
            let answer = try await there()
            state.withLock { $0.downAt = nil }
            return (answer, false)
        }
        if !local.isReady { Task { await local.again() } }
        let (events, tell) = AsyncStream.makeStream(of: Event<T>.self)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        func run(_ d: Decision) {
            race = d.state
            if d.server {
                tasks.append(Task {
                    do { tell.yield(.there(try await there())) } catch { tell.yield(.notThere(error)) }
                })
            }
            if let ms = d.withinMs {
                tasks.append(Task {
                    tell.yield(await here(method, request, isAlone: d.timetable, within: ms / 1000, read))
                })
            }
            if let ms = d.afterMs {
                tasks.append(Task { if (try? await Within.sleep(ms / 1000)) != nil { tell.yield(.timer) } })
            }
        }
        run(start)
        var failure: (any Error)?, refusal: KanteError?
        for await event in events {
            try Task.checkCancellation()
            let name: String
            var answer: (T, Bool)?
            switch event {
            case .timer: name = "timer"
            case .there(let value):
                name = "server"
                answer = (value, false)
            case .notThere(let why):
                failure = why is CancellationError ? KanteError(reason: .down) : why
                if let e = why as? KanteError, e.code == KanteError.resourceExhausted { name = "busy" }
                else if let e = why as? KanteError, e.reason != .down { name = "rejected" }
                else { name = "down" }
            case .here(let value, let isTimetable):
                name = isTimetable ? "timetable" : "live"
                answer = (value, isTimetable)
            case .miss, .notYet, .noWays: name = "miss"
            case .unavailable: name = "unavailable"
            case .refused(let why):
                name = "refused"
                refusal = why
            }
            guard let d = next(name) else { throw KanteError(reason: .down) }
            if let online = d.online { state.withLock { $0.downAt = online ? nil : clock() } }
            switch d.finish {
            case nil: run(d)
            case "server", "local":
                guard let answer else { throw KanteError(reason: .down) }
                note(isAlone: d.alone)
                return answer
            case "refusal": throw refusal ?? KanteError(reason: .down)
            case "failure": throw failure ?? KanteError(reason: .down)
            default: throw KanteError(reason: .down)
            }
        }
        throw CancellationError()
    }

    private enum Event<T: Sendable>: Sendable {
        case here(T, isTimetable: Bool), miss, notYet, noWays(LocalEngine.Ways), unavailable, refused(KanteError)
        case there(T), notThere(any Error), timer
    }

    private func here<T: Sendable>(
        _ method: String,
        _ request: Data,
        isAlone: Bool,
        within s: Double,
        _ read: @Sendable (Data) throws -> T
    ) async -> Event<T> {
        // A plan can wake the kept timetable. Give opening its own limit before timing the plan.
        let opening = method == "CachedPlan" ? AsyncStream<Void>.makeStream() : nil
        let work = Task { [local] in
            await local.ask(method, request, alone: isAlone, opened: opening?.continuation)
        }
        if let opening {
            let ready: Bool? = await Within.seconds(opensS) {
                var events = opening.stream.makeAsyncIterator()
                _ = await events.next()
                return true
            }
            guard ready == true else { work.cancel(); return .miss }
        }
        let answer = await Within.seconds(s) { await work.value }
        if answer == nil { work.cancel() }
        switch answer {
        case nil, .some(.none): return .miss
        case .notYet: return .notYet
        case .noWays(let ways): return .noWays(ways)
        case .servers: return .unavailable
        case .refused(let code, let said): return .refused(.status(code, message: said))
        case .done(let data, let isLive):
            guard let a = try? read(data) else { return .unavailable }
            return .here(a, isTimetable: !isLive)
        }
    }

    private func note(isAlone: Bool) {
        let began = state.withLock { s in
            defer { s.isAlone = isAlone }
            return isAlone && !s.isAlone
        }
        if began { tellAlone.yield() }
    }
}
