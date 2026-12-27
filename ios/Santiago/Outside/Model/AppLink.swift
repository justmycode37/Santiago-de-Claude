import Foundation

/// Every address that opens the app from outside, read in one place: the icon's shortcuts, widgets, controls and Siri (`OutsideLink`), a place
/// shared from another app or a `geo:` address, a shared journey, and what an add-on shares (`#event/<id>`, `#hikes`, `#hike/<id>`). `AppRouter` carries it out. A GPX file is not one of them: Outdoors
/// opens it.
nonisolated enum AppLink: Equatable, Sendable {
    case go(OutsideLink)
    case share(SharedPlace.Shared)
    case journey(URL)
    case event(String)
    case hikes
    /// "s:" and the number of a signed route, or the id of a hike of your own.
    case hike(String)

    /// nil for a file and for any address that asks for nothing.
    init?(_ url: URL) {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "geo" { self = .share(.init(text: url.absoluteString)); return }
        if SharedJourney.isLink(url) { self = .journey(url); return }
        guard scheme == OutsideLink.scheme || url.host() == Self.web else { return nil }
        if let page = url.fragment(percentEncoded: true).flatMap(Self.init(addonHash:)) { self = page; return }
        if let go = url.fragment(percentEncoded: true).flatMap({ OutsideLink(hash: "#" + $0) }) { self = .go(go); return }
        guard let shared = SharedPlace.shared(url: url) else { return nil }
        self = .share(shared)
    }

    /// As the web app's `hashId` reads them: the whole rest is the id, percent-encoded.
    private init?(addonHash hash: String) {
        func id(_ prefix: String) -> String? {
            guard hash.hasPrefix(prefix), let id = String(hash.dropFirst(prefix.count)).removingPercentEncoding, !id.isEmpty, id.count <= 200 else { return nil }
            return id
        }
        if hash == "hikes" { self = .hikes } else if let e = id("event/") { self = .event(e) } else if let h = id("hike/") { self = .hike(h) } else { return nil }
    }

    /// The add-on that has the page: while it is off, the link waits for it to be switched on.
    @MainActor var addon: Addon? {
        switch self {
        case .event: .events
        case .hikes, .hike: .hiking
        case .go, .share, .journey: nil
        }
    }

    private static let web = URL(string: SharedJourney.webApp)?.host()

    /// Planned from where you are: it waits while the app asks whether it may know that.
    func needsPosition(hasHome: Bool, hasWork: Bool) -> Bool {
        switch self {
        case .go(.home): return hasHome
        case .go(.work): return hasWork
        case .go(.board), .go(.search), .journey, .event, .hikes, .hike: return false
        case .go(.departures), .go(.recent), .go(.saved): return true
        case .share(let s): return SharedPlace(s)?.at != nil
        }
    }
}
