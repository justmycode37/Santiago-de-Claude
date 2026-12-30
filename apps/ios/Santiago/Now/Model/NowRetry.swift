import Foundation

/// What one of several questions asked side by side brought. As a child of a task group it has to be a type of its own: with a tuple of a text and a `Result` the
/// optimised app loses most of the answers and mostly crashes (Swift 6.3; a debug build and its tests show nothing of it, `scripts/dev.sh starts` does).
nonisolated struct NowAnswer<Value: Sendable>: Sendable {
    let id: String
    let result: Result<Value, any Error>
}

/// One slot per card or board. Swift owns the task and its payload. The shared
/// rule decides when to ask, which ticket can finish and what may be kept.
nonisolated struct NowRetry: Equatable, Sendable {
    struct State: Codable, Equatable, Sendable {
        let ticket: UInt32, pending: Bool, failed: UInt32
        let retryAt: Double?, settledAt: Double?, answeredAt: Double?
    }
    struct Reading: Decodable, Sendable {
        let state: State
        let accepted: Bool, replace: Bool, store: Bool, stale: Bool, said: Bool
        let retryIn: Double?, wait: Double?, interval: Double, moved: Bool
    }
    private struct Input: Encodable {
        let event: String, kind: String, now: Double, state: State?
        var ticket: UInt32?
        var interval: Double?, due: Bool?, distance: Double?
        var back = false, missing = false, saving = false, timetable = false, precisionChanged = false
        var force = false, offline = false, refused = false, kept: Bool?, allowStore = false
    }
    private let kind: String
    private var state: State?

    init(_ kind: String = "now") {
        self.kind = kind
    }

    private mutating func send(_ input: Input) -> Reading? {
        guard let answer: Reading = Rules.ask(.board, ["flow": input]) else { return nil }
        state = answer.state
        return answer
    }

    func view(_ secs: Double, online: Bool = true, interval: Double? = nil, back: Bool = false,
              missing: Bool = false, saving: Bool = false, timetable: Bool = false) -> Reading?
    {
        let query = Input(event: "view", kind: kind, now: secs, state: state, interval: interval, back: back,
                          missing: missing, saving: saving, timetable: timetable, offline: !online)
        return Rules.ask(.board, ["flow": query])
    }

    mutating func nearby(at secs: Double, distance: Double?, precisionChanged: Bool, force: Bool,
                         interval: Double) -> Reading?
    {
        let input = Input(event: "start", kind: kind, now: secs, state: state, interval: interval,
                          distance: distance, precisionChanged: precisionChanged, force: force)
        return send(input)
    }

    mutating func forget(at secs: Double) {
        _ = send(Input(event: "forget", kind: kind, now: secs, state: state))
    }

    func owns(_ ticket: UInt32) -> Bool {
        pending && state?.ticket == ticket
    }
    var ticket: UInt32 { state?.ticket ?? 0 }
    var pending: Bool { state?.pending == true }
    var isFailing: Bool { (state?.failed ?? 0) > 0 }
    func isSaid(isOnline: Bool = true) -> Bool {
        view(Self.clock(), online: isOnline)?.said == true
    }
    func isDue(_ secs: Double) -> Bool {
        view(secs)?.retryIn == 0
    }

    mutating func begin(at secs: Double, due: Bool? = nil, force: Bool = false, online: Bool = true,
                        interval: Double? = nil) -> UInt32?
    {
        let input = Input(event: "start", kind: kind, now: secs, state: state,
                          interval: interval, due: due, force: force, offline: !online)
        guard let answer = send(input), answer.accepted else { return nil }
        return answer.state.ticket
    }

    @discardableResult
    mutating func finish(_ ticket: UInt32, at secs: Double, error: (any Error)? = nil, cancelled: Bool = false,
                         kept: Bool? = nil, allowStore: Bool = false, interval: Double? = nil) -> Reading?
    {
        let failure = error as? KanteError
        let action = cancelled || error is CancellationError ? "cancel" : error == nil ? "success" : "failure"
        let query = Input(event: action, kind: kind, now: secs, state: state, ticket: ticket, interval: interval,
                          refused: failure?.reason == .refused || failure?.canRetry == false,
                          kept: kept, allowStore: allowStore)
        return send(query)
    }

    mutating func miss(_ error: any Error, at secs: Double) {
        if let ticket = begin(at: secs, force: true) { finish(ticket, at: secs, error: error) }
    }

    static func pause(_ all: some Sequence<NowRetry>, at secs: Double, most: Double) -> Double {
        all.compactMap { $0.view(secs)?.retryIn }.min().map { min(most, max(0.2, $0)) } ?? most
    }

    private static let start = ContinuousClock.now
    static func clock() -> Double {
        start.duration(to: .now) / .seconds(1)
    }
}
