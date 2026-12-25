import Foundation

/// The HTTP for fares, hikes and lifts: as `URLSession.shared`, but its answers are kept in memory only and it takes no cookies.
nonisolated enum MemoryHTTP {
    static let session: URLSession = {
        // (once: those answers of earlier versions of the app are still in the shared cache on disk)
        if isFirst(.standard) { URLCache.shared.removeAllCachedResponses() }
        // Nothing asked (what you typed, where you go) is kept on disk, and no cookie tells these services it is you again.
        let c = URLSessionConfiguration.default
        // (a cache all the same: a hike search again within minutes asks nobody, and the lifts' list of resorts comes again only where it changed.
        // An answer may have about a twentieth of its size: that list has 0.8 MB)
        c.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 0)
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()

    private static let clearedKey = "santiago.http.cleared"
    /// Whether this is the first time it is asked on this phone.
    static func isFirst(_ defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: clearedKey) else { return false }
        defaults.set(true, forKey: clearedKey)
        return true
    }
}
