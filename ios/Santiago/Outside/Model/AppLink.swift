import Foundation

/// Every address that opens the app from outside, read in one place: the icon's shortcuts, widgets, controls and Siri (`OutsideLink`), a place
/// shared from another app or a `geo:` address, and a shared journey. `AppRouter` carries it out. A GPX file is not one of them: Outdoors
/// opens it.
nonisolated enum AppLink: Equatable, Sendable {
    case go(OutsideLink)
    case share(SharedPlace.Shared)
    case journey(URL)

    /// nil for a file and for any address that asks for nothing.
    init?(_ url: URL) {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "geo" { self = .share(.init(text: url.absoluteString)); return }
        if SharedJourney.isLink(url) { self = .journey(url); return }
        guard scheme == OutsideLink.scheme || url.host() == Self.web else { return nil }
        if let go = url.fragment(percentEncoded: true).flatMap({ OutsideLink(hash: "#" + $0) }) { self = .go(go); return }
        guard let shared = SharedPlace.shared(url: url) else { return nil }
        self = .share(shared)
    }

    private static let web = URL(string: SharedJourney.webApp)?.host()

    /// Planned from where you are: it waits while the app asks whether it may know that.
    func needsPosition(hasHome: Bool, hasWork: Bool) -> Bool {
        switch self {
        case .go(.home): return hasHome
        case .go(.work): return hasWork
        case .go(.board), .go(.search), .journey: return false
        case .go(.departures), .go(.recent), .go(.saved): return true
        case .share(let s): return SharedPlace(s)?.at != nil
        }
    }
}
