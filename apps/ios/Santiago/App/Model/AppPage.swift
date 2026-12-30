import Foundation

/// The app's pages, in the order of the tabs (docs/layout.md).
typealias AppPage = AppWire.Page

extension AppWire.Page: Identifiable {
    nonisolated var id: String { rawValue }
}

/// What is open on each page: a stack of its own for every one, so that a page is as it was when the traveller comes back to it.
nonisolated struct PagePaths<Route: Hashable>: Equatable {
    private var stacks: [AppPage: [Route]] = [:]

    init() {}

    subscript(page: AppPage) -> [Route] {
        get { stacks[page] ?? [] }
        set { stacks[page] = newValue.isEmpty ? nil : newValue }
    }

    /// Native routes stay in memory. Rust sees the same ID whenever two destinations compare equal.
    @discardableResult
    mutating func dispatch(
        on page: AppPage, origin: AppPage? = nil,
        kind: @escaping (Route) -> AppWire.Screen,
        event: ((Route) -> AppWire.Card) -> AppWire.Event
    ) -> AppWire.Update {
        var entries: [Route] = []
        var ids: [Route: Int] = [:]
        func card(_ route: Route) -> AppWire.Card {
            if let id = ids[route] { return AppWire.Card(id: id, kind: kind(route)) }
            let id = entries.count
            entries.append(route)
            ids[route] = id
            return AppWire.Card(id: id, kind: kind(route))
        }
        let stacks = AppPage.allCases.map { self[$0].map(card) }
        let state = AppWire.State(origin: origin, page: page, stacks: stacks)
        let request = AppWire.Transition(event: event(card), state: state)
        let reply: AppWire.Update = Rules.ask(.application, ["transition": request])!
        for (tab, stack) in zip(AppPage.allCases, reply.state.stacks) {
            self[tab] = stack.map { entries[$0.id] }
        }
        return reply
    }

    var everywhere: [Route] { AppPage.allCases.flatMap { self[$0] } }

    mutating func removeAll(where gone: (Route) -> Bool) {
        for page in AppPage.allCases { self[page].removeAll(where: gone) }
    }

    mutating func clear() {
        stacks = [:]
    }

    func isLeft(in now: PagePaths, _ isIt: (Route) -> Bool) -> Bool {
        everywhere.contains(where: isIt) && !now.everywhere.contains(where: isIt)
    }

    mutating func keepOne(since old: PagePaths, _ isIt: @escaping (Route) -> Bool) {
        let previous = AppPage.allCases.map { old[$0].contains(where: isIt) }
        dispatch(on: .now, kind: { isIt($0) ? .results : .other }) { _ in .reconcile(previous: previous) }
    }
}
