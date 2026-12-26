import SwiftUI

extension EnvironmentValues {
    /// What a screen was opened as (`SheetDestination`); nil in the home sheet.
    @Entry var route: SheetRoute?
}

extension AppModel {
    /// A screen is looked at: it is what was opened last (nil: the home sheet, with nothing opened), and neither the search, Settings nor a
    /// cover lies over it. A card on the map leaves the sheet in view: what is open there is looked at too.
    func isLookedAt(_ route: SheetRoute?, _ search: SearchStore) -> Bool { (path.last == route || path.last { $0.mapCard == nil } == route) && !searching && !showSettings && fareDialog == nil && !hasCover(search) }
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

/// What counts down by itself: drawn again every few seconds, and only while its screen is looked at.
struct Ticking<Content: View>: View {
    let seconds: Double
    @ViewBuilder let content: (Date) -> Content
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.route) private var route

    init(every seconds: Double, @ViewBuilder content: @escaping (Date) -> Content) { (self.seconds, self.content) = (seconds, content) }

    var body: some View {
        TimelineView(.animation(minimumInterval: seconds, paused: !app.isLookedAt(route, search))) { _ in content(AppClock.now) }
    }
}
