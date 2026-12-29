import Foundation
import Observation

/// The departures of the stops that were looked at: a stop opened again has its last times at once, with their age. They are kept where the complications have
/// theirs, so that whoever asked last has asked for both.
@Observable final class BoardStore {
    private(set) var boards: [String: KeptBoard] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    private let store: OutsideStore
    init(store: OutsideStore) {
        self.store = store
    }
    /// Made up for a picture: nothing is asked for.
    @ObservationIgnored var isMadeUp = false

    /// Asks for one stop as often as it needs, until the task ends: the page has gone, or nobody looks at it.
    func keep(_ stop: OutsideStop, engine: String) async {
        if !isMadeUp, let last = store.board(of: stop.uic),
           last.tried > boards[stop.uic]?.tried ?? .distantPast { boards[stop.uic] = last }
        while !Task.isCancelled, !isMadeUp {
            let now = Date.now.timeIntervalSince1970, due = WatchAsks.next(boards[stop.uic], now: now)
            if due <= now { await ask(stop, engine: engine) } else {
                try? await Task.sleep(for: .seconds(min(3600, max(0.3, due - now))))
            }
        }
    }

    /// Once, now: a pull.
    func ask(_ stop: OutsideStop, engine: String) async {
        guard !isMadeUp, asked.insert(stop.uic).inserted else { return }
        defer { asked.remove(stop.uic) }
        let answer = await OutsideBoard.load(stop, engine: engine)
        // (nobody waits for it any more)
        guard !Task.isCancelled else { return }
        let board = (boards[stop.uic] ?? KeptBoard(tried: .now)).after(answer, now: .now)
        boards[stop.uic] = board
        store.keep(board, of: stop.uic)
    }

    #if DEBUG
        func make(_ all: [String: KeptBoard]) {
            (boards, isMadeUp) = (all, true)
        }
    #endif
}
