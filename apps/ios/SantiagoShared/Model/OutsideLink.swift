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
    private static let start = "#go="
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

    /// nil for any other hash, and for one whose id is not one.
    init?(hash: String) {
        guard hash.hasPrefix(Self.start) else { return nil }
        let parts = hash.dropFirst(Self.start.count).split(
            separator: "&",
            maxSplits: 1,
            omittingEmptySubsequences: false
        ).map(String.init)
        func value(_ name: String) -> String? {
            parts.count > 1 && parts[1]
                .hasPrefix(name + "=") ? String(parts[1].dropFirst(name.count + 1)) : nil
        }
        func id(_ longest: Int) -> String? {
            value("id")
                .flatMap { s in
                    !s.isEmpty && s.count <= longest && s
                        .allSatisfy { $0.isASCII && ($0.isNumber || $0.isLowercase) } ? s : nil
                }
        }
        switch (parts[0], parts.count) {
        case ("home", 1): self = .home
        case ("work", 1): self = .work
        case ("departures", 1): self = .departures
        case ("board", 2):
            guard let n = value("id"), OutsideStop.isNumber(n) else { return nil }
            self = .board(n)
        case ("recent", 2):
            guard let id = id(16) else { return nil }
            self = .recent(id)
        case ("saved", 2):
            guard let id = id(40) else { return nil }
            self = .saved(id)
        case ("journey", 2):
            // (a UUID, in capitals)
            guard let id = value("id"), !id.isEmpty, id.count <= 40,
                  id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
            self = .journey(id)
        case ("search", 1): self = .search("")
        case ("search", 2):
            guard let q = value("q")?.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            else { return nil }
            self = .search(String(q.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxText)))
        default: return nil
        }
    }
}

/// (by its hash, as in an address)
nonisolated extension OutsideLink: Codable {
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer(), hash = try c.decode(String.self)
        guard let link = OutsideLink(hash: hash)
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "no link") }
        self = link
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hash)
    }
}
