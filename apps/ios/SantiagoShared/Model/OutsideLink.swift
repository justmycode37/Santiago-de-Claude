import Foundation

/// What a shortcut, a widget, a control or Siri asks of the app: `santiago://open#go=…`, the hashes of the web app (`#go=home`,
/// `#go=board&id=8507000`) and two of our own (a saved place, the search). The app reads them with `AppLink`.
nonisolated enum OutsideLink: Hashable, Sendable {
    case home, work, departures
    /// A stop's board, by its number.
    case board(String)
    /// One of the latest searches (`RecentShortcut`).
    case recent(String)
    /// A saved place, by its id.
    case saved(String)
    /// A saved journey, by its id; `OutsideJourney.followed`: the one that is followed.
    case journey(String)
    /// The search, with this typed.
    case search(String)

    static let scheme = "santiago"
    static let maxText = 120

    var hash: String {
        switch self {
        case .home: return "#go=home"
        case .work: return "#go=work"
        case .departures: return "#go=departures"
        case .board(let id): return "#go=board&id=\(id)"
        case .recent(let id): return "#go=recent&id=\(id)"
        case .saved(let id): return "#go=saved&id=\(id)"
        case .journey(let id): return "#go=journey&id=\(id)"
        case .search(let q):
            let text = q.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxText)
            return "#go=search" +
                (text
                    .isEmpty ? "" : "&q=" +
                    (String(text).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
    }
    var url: URL { URL(string: "\(Self.scheme)://open\(hash)")! }
}
