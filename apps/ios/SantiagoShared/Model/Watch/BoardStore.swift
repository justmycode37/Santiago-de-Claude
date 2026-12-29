import Foundation
import Observation

/// The departures of the stops that were looked at: a stop opened again has its last times at once, with their age. They are kept where the complications have
/// theirs, so that whoever asked last has asked for both.
@Observable final class BoardStore {
    private(set) var boards: [String: KeptBoard] = [:]
    @ObservationIgnored private let asks = OneAtATime<String>()
    private let store: OutsideStore
    @ObservationIgnored var send: (URLRequest) async throws -> (Data, URLResponse) = WatchAsks.send
    init(store: OutsideStore) {
        self.store = store
    }
    /// Made up for a picture: nothing is asked for.
    @ObservationIgnored var isMadeUp = false

    /// The timetable's time.
    private var time: Double { Date.now.timeIntervalSince1970 + store.clockError }

    /// Asks for one stop as often as it needs, until the task ends: the page has gone, or nobody looks at it.
    func keep(_ stop: OutsideStop, engine: String) async {
        guard !isMadeUp else { return }
        if var last = store.board(of: stop.uic), last.tried > boards[stop.uic]?.tried ?? .distantPast {
            // (what a complication had no answer for, with the little time it has, this page has not asked for yet)
            if last.fails > 0, !last.isUnknown { (last.fails, last.tried) = (0, .distantPast) }
            boards[stop.uic] = last
        }
        await asks.keep(stop.uic) { WatchAsks.next(boards[stop.uic], now: time) - time } ask: {
            await load(stop, engine)
        }
    }

    /// All but those of these stops: the history was cleared.
    func forget(but kept: Set<String>) {
        guard !isMadeUp else { return }
        boards = boards.filter { kept.contains($0.key) }
    }

    /// Once, now: a pull.
    func ask(_ stop: OutsideStop, engine: String) async {
        guard !isMadeUp else { return }
        await asks.once(stop.uic) { await load(stop, engine) }
    }

    private func load(_ stop: OutsideStop, _ engine: String) async {
        let all = await OutsideBoard.answer(stop, engine: engine, send: send)
        // (nobody waits for it any more)
        guard !Task.isCancelled else { return }
        var answer = all.map(\.departures)
        if case .failure(let e as URLError) = answer, !WatchAsks.isOffline(e) {
            answer = .failure(OutsideBoardError.noAnswer("timed out"))
        }
        let now = Date(timeIntervalSince1970: time)
        var board = (boards[stop.uic] ?? KeptBoard(tried: now)).after(answer, now: now)
        if case .success(let new) = all, !new.isLive { board.isPlan = true }
        boards[stop.uic] = board
        store.keep(board, of: stop.uic)
    }

    #if DEBUG
        func make(_ all: [String: KeptBoard]) {
            (boards, isMadeUp) = (all, true)
        }
    #endif
}
