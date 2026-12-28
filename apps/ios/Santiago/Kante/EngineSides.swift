import Foundation
import Synchronization

/// Who answers a question where the engine also runs in the app: the app first, the server beside it when that takes long, and each of them where the
/// other cannot (apps/web/src/engine-rpc.ts in the web app).
nonisolated final class EngineSides: Sendable {
    let local: LocalEngine
    private struct State { var downAt = -Double.infinity, slow = 0, restsTill = -Double.infinity, isAlone = false }
    private let state = Mutex(State())
    private let clock: @Sendable () -> Double
    /// The app answers without the server from now on.
    let aloneBegan: AsyncStream<Void>
    private let tellAlone: AsyncStream<Void>.Continuation

    /// How long the app on its own, and the server while the app could answer instead, are waited for (seconds).
    private static let waits: [String: (here: Double, server: Double)] = [
        "Plan": (6, 7), "PlanWalk": (3.5, 3.5), "Reach": (3.5, 3.5), "Departures": (3.5, 3.5), "GetTrip": (3.5, 3.5),
        "Reverse": (
            1.4,
            1.2
        ), "Search": (0, 1.8),
    ]
    /// After this the server is asked as well, and the first answer counts.
    private static func soon(_ method: String) -> Double {
        ["Plan": 0.9, "Search": 0.7, "Reverse": 0.3][method] ?? 0.5
    }
    static let downS = 30.0, tooSlow = 3, restS = 5 * 60.0

    init(_ local: LocalEngine, clock: @escaping @Sendable () -> Double = { AppClock.shared.steadyNow }) {
        (self.local, self.clock) = (local, clock)
        (aloneBegan, tellAlone) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    private var isDown: Bool { state.withLock { clock() - $0.downAt < Self.downS } }
    private var rests: Bool { state.withLock { clock() < $0.restsTill } }
    /// The last answer was made in the app without the server: by the timetable, without delays.
    var isAlone: Bool { local.isReady && state.withLock { $0.isAlone } }
    /// The device is online again.
    func wake() {
        state.withLock { $0.downAt = -.infinity }
        Task { await local.again(atOnce: true) }
    }

    func prepare(_ request: Data, wakes: Bool) {
        if local.isReady, !rests { Task { await local.prepare(request, wakes: wakes) } }
    }

    /// - Parameter isServers: better on the server while it answers (it knows more words, and a trip through several places takes many searches)
    /// - Parameter isLiveOnly: by the timetable alone is no answer
    /// - Parameter read: the answer out of the message the app has made
    /// - Parameter there: asks the server
    /// - Returns: the answer, and whether it is by the timetable alone, without live data
    func answer<T: Sendable>(
        _ method: String,
        _ request: Data,
        isServers: Bool,
        vias: Int = 0,
        isLiveOnly: Bool = false,
        read: @escaping @Sendable (Data) throws -> T,
        there: @escaping @Sendable () async throws -> T
    ) async throws -> (T, isTimetable: Bool) {
        guard let wait = Self.waits[method] else { return (try await there(), false) }
        guard local.isReady else {
            Task { await local.again() }
            return (try await there(), false)
        }
        // (a trip through several places takes the server long, too)
        let server = method == "Plan" && vias > 0 ? (vias == 1 ? 12 : 22) : wait.server
        if isDown {
            if !isLiveOnly, case .answer(let a, let isTimetable) = try await here(
                method,
                request,
                read,
                isAlone: true,
                within: wait.here + server
            ) { return (a, isTimetable) }
            let a = try await there()
            isThere()
            return (a, false)
        }
        let soon = Self.soon(method), asksHere = !isServers && !rests
        // When the app's engine came to this question (it may have had others before).
        let begun = Begun(clock)
        // Whatever happens is told here, one after the other.
        let (said, tell) = AsyncStream.makeStream(of: Said<T>.self)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        func after(_ s: Double, _ what: Said<T>) {
            tasks.append(Task { if (try? await Within.sleep(s)) != nil { tell.yield(what) } })
        }
        // (`isSpare`: the app has no live data, but can answer by the timetable)
        var isAsked = false, isAtWork = false, isSpare = false, isOnlyServers = false, isLate = false,
            failure: (any Error)?
        func askServer() {
            isAsked = true
            tasks
                .append(Task {
                    do { tell.yield(.there(.success(try await there()))) } catch { tell.yield(.there(.failure(error))) }
                })
            after(server, .tooLate)
        }
        func askHere() {
            isAtWork = true
            // (as long as the server beside it has, and a little more)
            tasks.append(Task {
                do { tell.yield(.here(.success(try await self.here(
                    method,
                    request,
                    read,
                    isAlone: false,
                    within: soon + server + 1,
                    began: { begun.note() }
                )))) } catch { tell.yield(.here(.failure(error))) }
            })
        }
        if asksHere { askHere() } else { askServer() }
        // (a search is not waited for as long as the server may take: SearchContent)
        if asksHere || method == "Search" && !rests { after(soon, .late) }
        for await s in said {
            switch s {
            case .here(.success(.answer(let answer, let isTimetable))):
                state.withLock { $0.slow = 0 }
                return (answer, isTimetable)
            case .here(.failure(let refusal)):
                state.withLock { $0.slow = 0 }
                throw refusal
            case .here(.success(let other)):
                isAtWork = false
                if case .noLive = other { isSpare = true }
                if case .servers = other { isOnlyServers = true }
                if !isAsked { askServer() }
            case .late:
                if isAsked { if isServers, failure == nil { askHere() } } else { askServer() }
            case .there(.success(let answer)):
                isThere()
                // (that it had to wait for other questions does not make the phone slow)
                if isAtWork, asksHere, let at = begun.at, clock() - at >= soon {
                    state.withLock {
                        $0.slow += 1
                        if $0.slow >= Self.tooSlow { ($0.slow, $0.restsTill) = (0, clock() + Self.restS) }
                    }
                }
                return (answer, false)
            case .there(.failure(let e)):
                if e is CancellationError { throw e }
                if failure == nil { failure = e }
            case .tooLate: isLate = true
            }
            // (that the server says no is not the end while the app may still answer)
            if isAtWork { continue }
            // While the app can answer instead, the server is not waited for as long.
            if isLate, failure == nil, !isOnlyServers, !isLiveOnly, isSpare || !asksHere {
                failure = KanteError(reason: .down, message: "It took too long")
            }
            guard let e = failure else { continue }
            guard (e as? KanteError)?.reason == .down else { throw e }
            state.withLock { $0.downAt = clock() }
            tasks.forEach { $0.cancel() }
            // (asked again it would say the same)
            if isOnlyServers || isLiveOnly { throw e }
            if case .answer(let a, let isTimetable) = try await here(method, request, read, isAlone: true, within: 60) {
                return (
                    a,
                    isTimetable
                )
            }
            throw e
        }
        throw CancellationError()
    }
    private final class Begun: Sendable {
        private let began = Mutex<Double?>(nil), clock: @Sendable () -> Double
        init(_ clock: @escaping @Sendable () -> Double) {
            self.clock = clock
        }
        func note() {
            began.withLock { $0 = clock() }
        }
        var at: Double? { began.withLock { $0 } }
    }
    /// What the app says to a question.
    private enum Here<T: Sendable>: Sendable { case answer(T, isTimetable: Bool), none, noLive, servers }
    private enum Said<T: Sendable>: Sendable { case here(Result<Here<T>, any Error>), there(Result<T, any Error>), late,
                                                    tooLate
    }
    private func isThere() {
        state.withLock { ($0.downAt, $0.isAlone) = (-.infinity, false) }
    }

    private func here<T: Sendable>(
        _ method: String,
        _ request: Data,
        _ read: @Sendable (Data) throws -> T,
        isAlone: Bool,
        within s: Double,
        began: @escaping @Sendable () -> Void = {}
    ) async throws -> Here<T> {
        // (nobody waits for it any more: it does not go on either)
        let work = Task { [local] in await local.ask(method, request, alone: isAlone, began: began) }
        let answer = await Within.seconds(s) { await work.value }
        if answer == nil { work.cancel() }
        try Task.checkCancellation()
        switch answer {
        case nil, .some(.none): return .none
        case .noLive: return .noLive
        case .servers: return .servers
        // (a ride or a stop that came with the server's newest live data, perhaps)
        case .refused(KanteError.notFound, _) where !isAlone: return .none
        case .refused(let code, let said): throw KanteError.status(code, message: said)
        case .done(let d, let isLive):
            guard let a = try? read(d) else { return .none }
            note(isAlone: !isLive)
            return .answer(a, isTimetable: !isLive)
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
