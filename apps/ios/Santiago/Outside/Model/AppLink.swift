import Foundation

/// Every address that opens the app from outside, read in one place: the icon's shortcuts, widgets, controls and Siri (`OutsideLink`), a place
/// shared from another app or a `geo:` address, a shared journey, what an add-on shares (`#event/<id>`, `#hikes`, `#hike/<id>`, `#skiday/<area>/2027-01-16`), and `#settings/…`. `AppRouter` carries it out. A GPX file is not one of them: Outdoors
/// opens it.
nonisolated enum AppLink: Equatable, Sendable {
    case go(OutsideLink)
    case share(SharedPlace.Shared)
    case journey(URL)
    case event(String)
    case hikes
    /// "s:" and the number of a signed route, or the id of a hike of your own.
    case hike(String)
    /// An area, and the day where it says one ("2027-01-16").
    case skiDay(String, day: String?)
    case settings(SettingsPage)

    enum SettingsPage: Equatable, Sendable { case first, language, addons }

    init?(_ url: URL) {
        guard let target = IncomingLink.read(url) else { return nil }
        if let go = OutsideLink(target) { self = .go(go); return }
        switch (target.kind, target.id) {
        case ("share", _):
            guard let fields = target.fields else { return nil }
            self = .share(fields)
        case ("journey", _): self = .journey(url)
        case ("hikes", _): self = .hikes
        case ("hike", let id?): self = .hike(id)
        case ("event", let id?): self = .event(id)
        case ("skiDay", let id?): self = .skiDay(id, day: target.day)
        case ("settings", "language"): self = .settings(.language)
        case ("settings", "addons"): self = .settings(.addons)
        case ("settings", _): self = .settings(.first)
        default: return nil
        }
    }

    /// The add-on that has the page: while it is off, the link waits for it to be switched on.
    @MainActor var addon: Addon? {
        switch self {
        case .event: .events
        case .hikes, .hike: .hiking
        case .skiDay: .ski
        case .go, .share, .journey, .settings: nil
        }
    }

    /// Planned from where you are: it waits while the app asks whether it may know that.
    func needsPosition(hasHome: Bool, hasWork: Bool) -> Bool {
        struct Position: Encodable { var hash: String, home: Bool, work: Bool }
        switch self {
        case .go(let go):
            let position = Position(hash: go.hash, home: hasHome, work: hasWork)
            return Rules.ask(.incoming, ["position": position]) ?? false
        case .share(let s): return SharedPlace(s)?.at != nil
        default: return false
        }
    }
}

nonisolated struct IncomingLink: Decodable {
    var kind: String
    var id: String?
    var day: String?
    var fields: SharedPlace.Shared?

    static func read(_ url: URL) -> IncomingLink? {
        struct Address: Encodable {
            var url: String
            let site = SharedJourney.webApp
            let server = OwnServer.address
            let custom = true
        }
        return Rules.ask(.incoming, ["link": Address(url: url.absoluteString)])
    }
}

/// Only the app reads a shortcut. The widgets only write it.
nonisolated extension OutsideLink {
    init?(hash: String) {
        guard let target: IncomingLink = Rules.ask(.incoming, ["hash": ["hash": hash]]) else { return nil }
        self.init(target)
    }

    init?(_ target: IncomingLink) {
        switch (target.kind, target.id) {
        case ("home", _): self = .home
        case ("work", _): self = .work
        case ("departures", _): self = .departures
        case ("board", let id?): self = .board(id)
        case ("recent", let id?): self = .recent(id)
        case ("saved", let id?): self = .saved(id)
        case ("savedJourney", let id?): self = .journey(id)
        case ("search", let q?): self = .search(q)
        default: return nil
        }
    }
}
