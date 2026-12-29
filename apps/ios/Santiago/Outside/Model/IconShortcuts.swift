import Foundation

/// What a long press on the app's icon offers: Home, Work, the departures near you and your latest searches.
nonisolated struct IconShortcut: Equatable, Sendable {
    var title: String
    var symbol: String
    var link: OutsideLink

    /// iOS shows four at most and leaves the last ones out. Home and Work that are not set yet (they open the search for them) make room
    /// for the latest searches.
    static let shown = 4

    static func list(places: [OutsidePlace], recent: [RecentShortcut], words: OutsideWords) -> [IconShortcut] {
        func role(_ r: OutsidePlace.Role, _ title: String, _ symbol: String,
                  _ link: OutsideLink) -> (item: IconShortcut, isSet: Bool)
        {
            (IconShortcut(title: title, symbol: symbol, link: link), places.contains { $0.role == r })
        }
        var fixed = [role(.home, words.home, AppSymbol.house, .home), role(.work, words.work, "briefcase", .work)]
        let latest = recent
            .map { IconShortcut(title: $0.label, symbol: "clock.arrow.circlepath", link: .recent($0.id)) }
        while fixed.count + 1 + latest.count > shown,
              let i = fixed.lastIndex(where: { !$0.isSet }) { fixed.remove(at: i) }
        return Array((fixed.map(\.item) + [IconShortcut(title: words.near, symbol: "tram", link: .departures)] + latest)
            .prefix(shown))
    }
}
