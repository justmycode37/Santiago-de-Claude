import Foundation

/// Whether a day on skis or a bike is measured right now, also with the phone locked in a pocket: from coming to an area's runs, trails or lifts
/// until leaving them. For the battery less is asked for while you sit in a hut, and nothing once nothing was measured for hours (iOS
/// lets nothing start again in the background: from then on it waits for the app to be opened).
nonisolated struct SportWatch: Sendable {
    enum Level: Sendable {
        case off
        /// You stay where you are: a rough place now and then tells when you go on.
        case rest
        case measure
    }
    private(set) var level = Level.off

    /// Come this near a run, trail or lift, and it begins; it ends further away than it began, so that it does not go on and off (m).
    static let nearM = 1000.0, leaveM = 2000.0
    /// Within so many metres for so long, you stay (m, s).
    static let stillM = 150.0, stillS = 600.0
    /// Fixes rougher than this say nothing of how near you are (m): in a hut the phone may only know its mast, kilometres off.
    static let vagueM = 500.0

    /// Only a second fix so much later (s) says that you left: one alone may be wrong by kilometres and claim to be good, as where the
    /// phone knows a mobile Wi-Fi from elsewhere.
    static let awayS = 60.0
    /// A fix older than this (s) is not where you are now: iOS may give the last one it knew first.
    static let oldS = 60.0
    /// At rest a fix is only looked at once you moved so far, or so long after the last one (m, s): they may come every second.
    static let restM = 50.0, restS = 30.0
    /// Before the first run, so far across the area or up (m), you are on your way to it: by a mountain railway that is not among the lifts, say.
    static let goesM = 1000.0, climbsM = 100.0
    /// So near the saved Home, you are at home (m).
    static let homeM = 200.0

    /// How long it goes on (s).
    struct Patience: Sendable {
        /// After the app was opened, or you got about before the first run: many live beside a trail, and only looked something up.
        var first = 3600.0
        /// The same where that was at Home, until you get about.
        var home = 20 * 60.0
        /// After the last run.
        var later = 3 * 3600.0
    }
    private let patience: Patience

    init(patience: Patience = Patience()) {
        self.patience = patience
    }

    /// Since when you are at about the same place.
    private var spot: (time: Double, point: SportPoint)?
    /// Where you were as the time began, and the lowest height since.
    private var base: (point: SportPoint, height: Double?)?
    /// The last run measured, the app opened or the way to the first run, and the latest fix (ms).
    private var run: Double?, active: Double?, latest: Double?
    /// `active` was at Home.
    private var isFromHome = false
    /// The first fix from elsewhere since the last one from here (ms).
    private var away: Double?
    /// Too long without anything measured: it has ended by itself.
    private(set) var isTired = false

    /// How near counts, for a fix this accurate (m); nil: it is too rough to tell. One rough fix is no way out of the area.
    func reachM(accuracy: Double = 0) -> Double? {
        guard accuracy <= Self.vagueM else { return nil }
        return level == .off ? Self.nearM : Self.leaveM + accuracy
    }

    /// How long it goes on from the latest fix if nothing more is heard (s); nil: it is off. No fix may come while you stay, so whoever
    /// holds this keeps the time too, and then calls `end`.
    var leftS: Double? { level == .off ? nil : timeLeft }
    private var timeLeft: Double {
        func left(_ since: Double, _ s: Double) -> Double {
            s - ((latest ?? since) - since) / 1000
        }
        let first = isFromHome ? patience.home : patience.first
        return max(0, run.map { left($0, patience.later) } ?? 0, active.map { left($0, first) } ?? first)
    }

    /// The app is opened, or the recorder switched on: the time counts anew.
    mutating func begin() {
        (spot, base, active, away, isTired) = (nil, nil, nil, nil, false)
        if level == .rest { level = .measure }
        if level == .off { (run, latest) = (nil, nil) }
    }

    mutating func end() {
        (level, isTired) = (.off, true)
    }

    /// - Parameters:
    ///   - isNear: within `reachM` of a run, trail or lift; nil: not known.
    ///   - fix: nil: only `isNear` is news.
    ///   - height: metres above the sea, where the phone knows it well.
    ///   - isInside: within the area itself, not only near it.
    ///   - isHome: at the saved Home.
    ///   - measured: a stretch ended with this fix.
    ///   - mayBegin: false: what goes on goes on, but nothing begins now.
    mutating func step(
        isNear: Bool?,
        fix: LiveFix? = nil,
        height: Double? = nil,
        isInside: Bool = false,
        isHome: Bool = false,
        measured: Bool = false,
        mayBegin: Bool = true
    ) {
        guard let fix else {
            if active == nil { isFromHome = isHome }
            if isNear == true, level == .off, !isTired, mayBegin { level = .measure }
            return
        }
        if isNear == false { return leave(fix) }
        if isNear == true { away = nil }
        if level == .off, isNear == nil || !mayBegin { return }
        if measured { (run, isTired) = (fix.time, false) }
        guard !isTired else { return }
        let p = SportPoint(fix.coordinate)
        if active == nil ||
            (run == nil && isInside && getsAbout(p, fix.accuracy, height))
        { (active, base, isFromHome) = (
            fix.time,
            (p, height),
            isHome
        ) }
        if let height, height < base?.height ?? .infinity { base?.height = height }
        if measured || spot.map({ SportGeo.distM($0.point, p) > max(Self.stillM, fix.accuracy) }) ?? true { spot = (
            fix.time,
            p
        ) }
        latest = fix.time
        if timeLeft <= 0 { return end() }
        level = fix.time - (spot?.time ?? fix.time) > Self.stillS * 1000 ? .rest : .measure
    }

    private func getsAbout(_ p: SportPoint, _ accuracy: Double, _ height: Double?) -> Bool {
        guard let base else { return false }
        if let low = base.height, let height, height - low >= Self.climbsM { return true }
        return SportGeo.distM(base.point, p) > Self.goesM + accuracy
    }

    /// A fix from elsewhere.
    private mutating func leave(_ fix: LiveFix) {
        if let away, fix.time - away >= Self.awayS * 1000 { self = SportWatch(patience: patience); return }
        if away == nil { away = fix.time }
        guard level != .off else { return }
        latest = fix.time
        if timeLeft <= 0 { end() }
    }
}
