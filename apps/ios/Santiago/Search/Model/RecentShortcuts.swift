import Foundation

/// The latest searches as shortcuts of the app's icon (apps/web/src/saved-places.ts `recentShortcuts`): the two last trips and places
/// that are not saved, each opened by `#go=recent&id=…`.
nonisolated struct RecentShortcut: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var link: String { "#go=recent&id=\(id)" }

    static let count = 2
    private static let pattern = Rx("^#go=recent&id=([0-9a-z]{1,16})\\z")

    /// The entry a shortcut's link names; nil for any other link.
    static func id(in hash: String) -> String? {
        pattern.exec(hash)?[1]
    }

    @MainActor static func list(history: SearchHistory, saved: SavedPlaces) -> [RecentShortcut] {
        let unsaved = saved.notSaved()
        return history.recent(count) { e in
            switch e.item {
            case .trip: return true
            case .place: return unsaved(e)
            case .category: return false
            }
        }.map { RecentShortcut(id: $0.id, label: $0.item.title) }
    }
}
