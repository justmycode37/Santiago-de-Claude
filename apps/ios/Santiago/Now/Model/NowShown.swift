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
        enum Why: String, Decodable, Sendable { case old, noInternet = "offline", failed }
        var why: Why
        var asked: Double
    }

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
        let name: String, offset: Double?, within: Double?
        switch place {
        case .looking: (name, offset, within) = ("looking", nil, nil)
        case .exact: (name, offset, within) = ("exact", nil, nil)
        case .missing: (name, offset, within) = ("missing", nil, nil)
        case .rough(let at, let radius):
            (name, offset, within) = ("rough", from.map { at.metres(to: $0) }, radius)
        }
        let context = NowOption.Context(place: name, known: here != nil, precise: isPrecise, offset: offset,
                                        within: within, online: isOnline, failed: failed)
        let moved = here.flatMap { h in from.map { h.metres(to: $0) } }
        guard let decision = NowOption.read(options, now: now, asked: asked, moved: moved, shown: context),
              let says = decision.says else { return .failed }
        switch says {
        case .finding: return .finding
        case .notFound: return .notFound
        case .rough: return .rough
        case .searching: return .searching
        case .noWay: return .noWay
        case .offline: return .noInternet
        case .failed: return .failed
        case .option:
            guard let asked, let next = decision.option(options) else { return .failed }
            return .option(next, note: decision.why.map { Note(why: $0, asked: asked) }, isDim: decision.dim == true)
        }
    }
}
