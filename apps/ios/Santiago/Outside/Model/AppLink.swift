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

    /// nil for a file and for any address that asks for nothing.
    init?(_ url: URL) {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "geo" { self = .share(.init(text: url.absoluteString)); return }
        if SharedJourney.previewKey(url) != nil { self = .journey(url); return }
        guard scheme == OutsideLink.scheme || url.host() == Self.web else { return nil }
        if let page = url.fragment(percentEncoded: true).flatMap(Self.init(pageHash:)) { self = page; return }
        if let go = url.fragment(percentEncoded: true)
            .flatMap({ OutsideLink(hash: "#" + $0) }) { self = .go(go); return }
        if SharedJourney.isLink(url) { self = .journey(url); return }
        guard let shared = SharedPlace.shared(url: url) else { return nil }
        self = .share(shared)
    }

    /// As the web app's `hashId` reads them: the whole rest is the id, percent-encoded.
    private init?(pageHash hash: String) {
        func id(_ prefix: String) -> String? {
            guard hash.hasPrefix(prefix), let id = String(hash.dropFirst(prefix.count)).removingPercentEncoding,
                  !id.isEmpty, id.count <= 200 else { return nil }
            return id
        }
        if hash == "hikes" { self = .hikes } else if let e = id("event/") { self = .event(e) }
        else if let h = id("hike/") { self = .hike(h) }
        else if let m = hash.wholeMatch(of: #/skiday/([^/]+)(?:/(\d{4}-\d\d-\d\d))?/#) {
            guard let area = m.1.removingPercentEncoding, area.count <= 200 else { return nil }
            self = .skiDay(area, day: m.2.map(String.init))
        } else if hash == "settings" || hash.hasPrefix("settings/") {
            // (a page it does not know: the first one, as on the web)
            self = .settings(hash == "settings/language" ? .language : hash == "settings/addons" ? .addons : .first)
        } else { return nil }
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

    private static let web = URL(string: SharedJourney.webApp)?.host()

    /// Planned from where you are: it waits while the app asks whether it may know that.
    func needsPosition(hasHome: Bool, hasWork: Bool) -> Bool {
        switch self {
        case .go(.home): return hasHome
        case .go(.work): return hasWork
        case .go(.board), .go(.search), .go(.journey), .journey, .event, .hikes, .hike, .skiDay, .settings: return false
        case .go(.departures), .go(.recent), .go(.saved): return true
        case .share(let s): return SharedPlace(s)?.at != nil
        }
    }
}
