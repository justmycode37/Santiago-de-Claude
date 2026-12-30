import SwiftUI

extension EnvironmentValues {
    /// What a screen was opened as (`SheetDestination`); nil on a page itself.
    @Entry var route: SheetRoute?
}

extension AppModel {
    /// A screen is looked at: its page is on show, it is what was opened there last (nil: the page itself, with nothing opened), and neither
    /// the search nor a cover lies over it. (All three pages are always there, with everything that is open on them: `RootView`.)
    func isLookedAt(_ page: AppPage, _ route: SheetRoute?, _ search: SearchStore) -> Bool {
        self.page == page && paths[page].last == route && !searching && !hasCover(search)
    }
}

extension View {
    /// Asks for a stop's board in turns: `open` as one begins, then `ask` at once and every half minute, only while the board is looked at.
    func boardTurns(
        _ turn: BoardTurn,
        every seconds: Double = DepartureBoard.refresh().everyMs / 1000,
        open: @escaping () async -> Void,
        ask: @escaping () async -> Void
    ) -> some View {
        task(id: turn) {
            guard turn.asks else { return }
            await open()
            await turn.run(every: seconds, ask)
        }
    }
}

/// What counts down by itself: drawn again every few seconds, and only while its screen is looked at.
struct Ticking<Content: View>: View {
    let seconds: Double
    @ViewBuilder let content: (Date) -> Content
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.page) private var page
    @Environment(\.route) private var route

    init(every seconds: Double, @ViewBuilder content: @escaping (Date) -> Content) {
        (self.seconds, self.content) = (
            seconds,
            content
        )
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: seconds, paused: !app.isLookedAt(page, route, search))) { _ in
            content(AppClock.now)
        }
    }
}
