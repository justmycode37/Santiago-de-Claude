import SwiftUI

extension AppModel {
    /// A page is looked at, or what is open on it, with nothing over it. (All three are always there, with what is open on them: `RootView`.)
    func isLookedAt(_ page: AppPage, _ search: SearchStore) -> Bool { self.page == page && !searching && !hasCover(search) }
}

extension View {
    /// Asks for a stop's board in turns: `open` as one begins, then `ask` at once and every half minute, only while the board is looked at.
    func boardTurns(_ turn: BoardTurn, every seconds: Double = 30, open: @escaping () async -> Void, ask: @escaping () async -> Void) -> some View {
        task(id: turn) {
            guard turn.asks else { return }
            await open()
            await turn.run(every: seconds, ask)
        }
    }
}

/// What counts down by itself: drawn again every few seconds, and only while its page is looked at.
struct Ticking<Content: View>: View {
    let seconds: Double
    @ViewBuilder let content: (Date) -> Content
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.page) private var page

    init(every seconds: Double, @ViewBuilder content: @escaping (Date) -> Content) { (self.seconds, self.content) = (seconds, content) }

    var body: some View {
        TimelineView(.animation(minimumInterval: seconds, paused: !app.isLookedAt(page, search))) { _ in content(AppClock.now) }
    }
}
