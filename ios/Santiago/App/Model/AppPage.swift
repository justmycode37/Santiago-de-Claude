import Foundation

/// The app's pages, in the order of the tabs (docs/layout.md).
nonisolated enum AppPage: String, CaseIterable, Identifiable, Sendable {
    case now, map, explore
    var id: String { rawValue }
}

/// What is open on each page: a stack of its own for every one, so that a page is as it was when the traveller comes back to it.
nonisolated struct PagePaths<Route: Hashable>: Equatable {
    private var stacks: [AppPage: [Route]] = [:]

    init() {}

    subscript(page: AppPage) -> [Route] {
        get { stacks[page] ?? [] }
        set { stacks[page] = newValue.isEmpty ? nil : newValue }
    }

    /// Opens a route where it can be seen, and says on which page that is: what needs the map on the map, all else on the page on show.
    /// What lies on top there already is not laid over itself.
    mutating func open(_ route: Route, needsMap: Bool, on page: AppPage) -> AppPage {
        let to = needsMap ? .map : page
        if self[to].last != route { self[to].append(route) }
        return to
    }

    /// What is open anywhere, also on the pages that are not on show.
    var everywhere: [Route] { AppPage.allCases.flatMap { self[$0] } }

    mutating func removeAll(where gone: (Route) -> Bool) {
        for page in AppPage.allCases { self[page].removeAll(where: gone) }
    }

    mutating func clear() { stacks = [:] }

    /// What was open on Now or Explore has been left for good: it is nowhere any more, also not on the map.
    func isLeft(in now: PagePaths, _ isIt: (Route) -> Bool) -> Bool {
        AppPage.allCases.contains { $0 != .map && self[$0].contains(where: isIt) } && !now.everywhere.contains(where: isIt)
    }

    /// One trip at a time: where one has just been opened on a page, it leaves the others.
    mutating func keepOne(since old: PagePaths, _ isIt: (Route) -> Bool) {
        guard let page = AppPage.allCases.first(where: { self[$0].contains(where: isIt) && !old[$0].contains(where: isIt) }) else { return }
        for other in AppPage.allCases where other != page { self[other].removeAll(where: isIt) }
    }

    /// Back from the map: what `goes` there goes on over what the page has by now, and the map is left empty.
    mutating func moveFromMap(to page: AppPage, _ goes: (Route) -> Bool) {
        guard page != .map else { return }
        self[page] += self[.map].filter(goes)
        self[.map] = []
    }

    /// "Show on map": what is open on a page goes on there, in place of what the map had.
    mutating func moveToMap(from page: AppPage) {
        guard page != .map, !self[page].isEmpty else { return }
        self[.map] = self[page]
        self[page] = []
    }
}
