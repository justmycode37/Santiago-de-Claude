import Foundation

/// What a card says at a moment.
nonisolated enum NowShown: Equatable, Sendable {
    /// Nobody knows yet where you are.
    case finding
    /// It was looked for long enough.
    case notFound
    /// Only roughly where you are, kilometres off perhaps: when to leave cannot be said, not from an earlier answer either.
    case rough
    case searching
    case option(NowOption, note: Note?, isDim: Bool)
    /// The engine knows no way there.
    case noWay
    case noInternet
    /// The phone has a connection, but no answer came.
    case failed

    /// Why the times may not be right any more, and when they were.
    struct Note: Equatable, Sendable {
        enum Why: Sendable { case old, noInternet, failed }
        var why: Why
        var asked: Double
    }

    /// Older than this the times are shown with their age.
    static let freshS = 180.0
    /// From further than this the last answer says nothing about here.
    static let farM = 1000.0

    /// - Parameters:
    ///   - asked: when the answer came, and `from` where it was asked; nil before the first
    ///   - failed: the last try had no answer
    ///   - here: where you are, when that is known well enough (`LocationService.goodFix`)
    ///   - place: what is known of it else
    static func of(_ options: [NowOption], asked: Double?, from: LatLon?, failed: Bool, here: LatLon?, place: HereLook.Place = .looking, isOnline: Bool, now: Double) -> NowShown {
        if here == nil, place.isRough { return .rough }
        let away = here.flatMap { h in from.map { h.metres(to: $0) } } ?? 0
        if let asked, away < farM, let next = NowOption.next(options, now: now) {
            let why: Note.Why? = !isOnline ? .noInternet : failed ? .failed : here == nil || abs(now - asked) > freshS ? .old : nil
            return .option(next, note: why.map { Note(why: $0, asked: asked) }, isDim: away > NowOption.movedM)
        }
        if !isOnline { return .noInternet }
        if here == nil { return place == .missing ? .notFound : .finding }
        if failed { return .failed }
        return asked != nil && options.isEmpty && away <= NowOption.movedM ? .noWay : .searching
    }
}
