import Foundation
import Synchronization

/// Who answers a question where the engine also runs in the app: the app first, the server beside it when that takes long, and each of them where the
/// other cannot (src/engine-rpc.ts in the web app).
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
        "Plan": (6, 7), "PlanWalk": (3.5, 3.5), "Reach": (3.5, 3.5), "Departures": (3.5, 3.5), "GetTrip": (3.5, 3.5), "Reverse": (1.4, 1.2), "Search": (0, 1.8),
    ]
    /// After this the server is asked as well, and the first answer counts.
    private static func soon(_ method: String) -> Double { method == "Plan" ? 0.9 : method == "Reverse" ? 0.3 : 0.5 }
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
    func wake() { state.withLock { $0.downAt = -.infinity } }

    func prepare(_ request: Data) { if local.isReady, !rests { Task { await local.prepare(request) } } }

    /// - Parameter isServers: better on the server while it answers (it knows more words, and a trip through several places takes many searches)
    /// - Parameter there: asks the server
    func answer(_ method: String, _ request: Data, isServers: Bool, vias: Int = 0, there: @escaping @Sendable () async throws -> Data) async throws -> Data {
        guard local.isReady, let wait = Self.waits[method] else { return try await there() }
        // (a trip through several places takes the server long, too)
        let server = method == "Plan" && vias > 0 ? (vias == 1 ? 12 : 22) : wait.server
        if isDown {
            if let a = try await here(method, request, isAlone: true, within: wait.here + server) { return a }
            return try await heard(there)
        }
        let soon = Self.soon(method), asksHere = !isServers && !rests
        // Whatever happens is told here, one after the other.
        enum Said { case here(Result<Data?, any Error>), there(Result<Data, any Error>), late, tooLate }
        let (said, tell) = AsyncStream.makeStream(of: Said.self)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        func after(_ s: Double, _ what: Said) { tasks.append(Task { if (try? await Within.sleep(s)) != nil { tell.yield(what) } }) }
        var isAsked = false, isAtWork = asksHere, failure: (any Error)?
        func askServer() {
            isAsked = true
            tasks.append(Task { do { tell.yield(.there(.success(try await there()))) } catch { tell.yield(.there(.failure(error))) } })
            after(server, .tooLate)
        }
        if asksHere {
            // (as long as the server beside it has, and a little more)
            tasks.append(Task {
                do { tell.yield(.here(.success(try await self.here(method, request, isAlone: false, within: soon + server + 1)))) } catch { tell.yield(.here(.failure(error))) }
            })
            after(soon, .late)
        } else { askServer() }
        for await s in said {
            switch s {
            case .here(.success(let answer?)):
                state.withLock { $0.slow = 0 }
                return answer
            case .here(.failure(let refusal)):
                state.withLock { $0.slow = 0 }
                throw refusal
            case .here(.success(nil)):
                isAtWork = false
                if !isAsked { askServer() }
            case .late:
                if !isAsked { askServer() }
            case .there(.success(let answer)):
                state.withLock {
                    ($0.downAt, $0.isAlone) = (-.infinity, false)
                    guard isAtWork, asksHere else { return }
                    $0.slow += 1
                    if $0.slow >= Self.tooSlow { ($0.slow, $0.restsTill) = (0, clock() + Self.restS) }
                }
                return answer
            case .there(.failure(let e)):
                if e is CancellationError { throw e }
                if failure == nil { failure = e }
            case .tooLate:
                // While the app could answer instead, the server is not waited for as long.
                if failure == nil, isAtWork || !asksHere { failure = KanteError(reason: .down, message: "It took too long") }
            }
            // (that the server says no is not the end while the app may still answer)
            guard let e = failure, !isAtWork || !asksHere else { continue }
            guard (e as? KanteError)?.reason == .down else { throw e }
            state.withLock { $0.downAt = clock() }
            if let a = try await here(method, request, isAlone: true, within: 60) { return a }
            throw e
        }
        throw CancellationError()
    }

    private func heard(_ there: @Sendable () async throws -> Data) async throws -> Data {
        let a = try await there()
        state.withLock { ($0.downAt, $0.isAlone) = (-.infinity, false) }
        return a
    }

    /// nil: it cannot say.
    private func here(_ method: String, _ request: Data, isAlone: Bool, within s: Double) async throws -> Data? {
        let answer = await Within.seconds(s) { [local] in await local.ask(method, request, alone: isAlone) } ?? .none
        try Task.checkCancellation()
        switch answer {
        case .none: return nil
        // (a ride or a stop that came with the server's newest live data, perhaps)
        case .refused(KanteError.notFound, _) where !isAlone: return nil
        case .refused(let code, let said):
            note()
            throw KanteError.status(code, message: said)
        case .done(let d):
            note()
            return d
        }
    }
    private func note() {
        let isAlone = !local.hasLive
        let began = state.withLock { s in
            defer { s.isAlone = isAlone }
            return isAlone && !s.isAlone
        }
        if began { tellAlone.yield() }
    }
}
