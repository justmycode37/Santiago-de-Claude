import Foundation
import Synchronization

/// Who answers a question where the engine also runs in the app: the app and the server are asked at the same time, and the first good answer counts. The
/// same as apps/web/src/engine-rpc.ts and EngineSides.kt of the Android app.
nonisolated final class EngineSides: Sendable {
    let local: LocalEngine
    private struct State { var downAt = -Double.infinity, isAlone = false }
    private let state = Mutex(State())
    private let clock: @Sendable () -> Double
    /// The app answers without the server from now on.
    let aloneBegan: AsyncStream<Void>
    private let tellAlone: AsyncStream<Void>.Continuation

    /// After this (seconds) a server that has not answered yet is late: the app may answer by the timetable. (Of a search: somebody is typing.)
    private static let late = [
        "Plan": 7, "PlanWalk": 3.5, "Reach": 3.5, "Departures": 3.5, "GetTrip": 3.5, "Refresh": 3.5, "Reverse": 1.2,
        "Search": 0.7,
    ]
    /// So long the app is asked first when the server was away or late.
    static let downS = 30.0

    init(_ local: LocalEngine, clock: @escaping @Sendable () -> Double = { AppClock.shared.steadyNow }) {
        (self.local, self.clock) = (local, clock)
        (aloneBegan, tellAlone) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    private var isDown: Bool { state.withLock { clock() - $0.downAt < Self.downS } }
    /// The last answer was made in the app without the server: by the timetable, without delays.
    var isAlone: Bool { local.isReady && state.withLock { $0.isAlone } }
    /// The device is online again.
    func wake() {
        isThere()
        Task { await local.again(atOnce: true) }
    }

    func prepare(_ request: Data, wakes: Bool) {
        if local.isReady { Task { await local.prepare(request, wakes: wakes) } }
    }

    /// - Parameter isServers: the app is not asked while the server answers (it knows more words, and a trip through several places takes many searches)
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
        guard var late = Self.late[method] else {
            let answer = try await there()
            // (one that was only late may be quick again)
            isThere()
            return (answer, false)
        }
        try Task.checkCancellation()
        // (a trip through several places takes long)
        if method == "Plan", vias > 0 { late = vias == 1 ? 12 : 22 }
        if !local.isReady { Task { await local.again() } }
        // Whatever happens is told here, one after the other.
        let (events, tell) = AsyncStream.makeStream(of: Event<T>.self)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        var isAsked = false, isLate = false, isAtWork = false, hasSaidAll = isLiveOnly
        var failure: (any Error)?, refusal: KanteError?
        func askServer() {
            isAsked = true
            tasks.append(Task {
                do { tell.yield(.there(try await there())) } catch { tell.yield(.notThere(error)) }
            })
        }
        func askApp(isAlone: Bool) {
            isAtWork = true
            // (with live data a little longer than the server has)
            let s = isAlone ? 60 : late + 1
            tasks.append(Task { tell.yield(await here(method, request, isAlone: isAlone, within: s, read)) })
        }
        let isSecond = local.isReady && isDown && !isLiveOnly, lateS = isSecond ? late / 2 : late
        tasks.append(Task { if (try? await Within.sleep(lateS)) != nil { tell.yield(.late) } })
        if !isSecond { askServer() }
        if isSecond || local.isReady && !isServers { askApp(isAlone: isSecond) }
        for await event in events {
            switch event {
            case .here(let answer, let isTimetable):
                // (a search has no delays: a server that is only slow with it is there)
                note(isAlone: isTimetable && (method != "Search" || isDown))
                return (answer, isTimetable)
            case .there(let answer):
                isThere()
                note(isAlone: false)
                return (answer, false)
            case .notHere(let isAll, let why):
                isAtWork = false
                hasSaidAll = hasSaidAll || isAll
                refusal = why ?? refusal
            case .notThere(let why):
                // (that nobody waits any more has ended this already)
                failure = why is CancellationError ? KanteError(reason: .down) : why
                if !Self.saysNo(why), !Self.isBusy(why) { isAway() }
            case .late: isLate = true
            }
            if !isAsked, isLate || !isAtWork {
                askServer()
                continue
            }
            if isAtWork { continue }
            if let failure, Self.saysNo(failure) { throw failure }
            guard failure != nil || isLate else { continue }
            // The server is away or late: the app answers by the timetable, beside it.
            if local.isReady, !hasSaidAll {
                if !isServers, !(failure.map(Self.isBusy) ?? false) { isAway() }
                askApp(isAlone: true)
            } else if let failure { throw refusal ?? failure }
        }
        throw CancellationError()
    }

    private enum Event<T: Sendable>: Sendable {
        case here(T, isTimetable: Bool)
        /// `isAll`: nor will it have one when it is asked again.
        case notHere(isAll: Bool, KanteError? = nil)
        case there(T), notThere(any Error), late
    }

    private func here<T: Sendable>(
        _ method: String,
        _ request: Data,
        isAlone: Bool,
        within s: Double,
        _ read: @Sendable (Data) throws -> T
    ) async -> Event<T> {
        // (nobody waits for it any more: it does not go on either)
        let work = Task { [local] in await local.ask(method, request, alone: isAlone) }
        let answer = await Within.seconds(s) { await work.value }
        if answer == nil { work.cancel() }
        switch answer {
        case nil, .some(.none): return .notHere(isAll: isAlone)
        case .servers: return .notHere(isAll: true)
        case .refused(let code, let said): return .notHere(isAll: true, .status(code, message: said))
        case .done(let data, let isLive):
            guard let a = try? read(data) else { return .notHere(isAll: true) }
            return .here(a, isTimetable: !isLive)
        }
    }

    private static func saysNo(_ e: any Error) -> Bool {
        (e as? KanteError).map { $0.reason != .down } ?? false
    }
    /// The server is there, but has been asked too much: this question the app answers, the next one it is asked again.
    private static func isBusy(_ e: any Error) -> Bool {
        (e as? KanteError)?.code == KanteError.resourceExhausted
    }
    private func isThere() {
        state.withLock { $0.downAt = -.infinity }
    }
    private func isAway() {
        state.withLock { $0.downAt = clock() }
    }
    private func note(isAlone: Bool) {
        let began = state.withLock { s in
            defer { s.isAlone = isAlone }
            return isAlone && !s.isAlone
        }
        if began { tellAlone.yield() }
    }
}
