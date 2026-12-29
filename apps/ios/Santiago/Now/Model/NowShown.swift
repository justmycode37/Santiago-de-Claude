import Foundation

/// What a card says at a moment.
nonisolated enum NowShown: Equatable, Sendable {
    /// Nobody knows yet where you are.
    case finding
    /// It was looked for long enough.
    case notFound
    /// Only roughly where you are, kilometres off perhaps: when to leave cannot be said.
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
    ///   - failed: it is said that the last tries had no answer (`NowRetry`)
    ///   - here: where you are, when that is known well enough (`LocationService.goodFix`)
    ///   - place: what is known of it else
    ///   - isPrecise: "Precise Location" is on; without it an exact place will not come back
    static func of(
        _ options: [NowOption],
        asked: Double?,
        from: LatLon?,
        failed: Bool,
        here: LatLon?,
        place: HereLook.Place = .looking,
        isPrecise: Bool = true,
        isOnline: Bool,
        now: Double
    ) -> NowShown {
        let unknown: NowShown = place.isRough ? .rough : place == .missing ? .notFound : .finding
        if here == nil {
            // (nor from an earlier answer: nobody will know whether it still holds)
            if !isPrecise { return unknown }
            // (lost a while ago, in a station's hall: an answer from there still counts while the circle holds that place)
            if case .rough(let at, let within) = place,
               from.map({ at.metres(to: $0) > within }) ?? true { return .rough }
        }
        let away = here.flatMap { h in from.map { h.metres(to: $0) } } ?? 0
        if let asked, away < farM, let next = NowOption.next(options, now: now) {
            let why: Note
                .Why? = !isOnline ? .noInternet : failed ? .failed : here == nil || abs(now - asked) > freshS ? .old :
                nil
            return .option(
                next,
                note: why.map { Note(why: $0, asked: asked) },
                isDim: away > NowOption.movedM || (here == nil && place.isRough)
            )
        }
        if !isOnline { return .noInternet }
        if here == nil { return unknown }
        if failed { return .failed }
        return asked != nil && options.isEmpty && away <= NowOption.movedM ? .noWay : .searching
    }
}
