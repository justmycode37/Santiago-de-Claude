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

    /// With nothing measured for this long it ends (s).
    struct Patience: Sendable {
        /// Before the first stretch: many live beside a trail, and only looked something up.
        var first = 20 * 60.0
        var later = 3 * 3600.0
    }
    private let patience: Patience

    init(patience: Patience = Patience()) { self.patience = patience }

    /// Since when you are at about the same place.
    private var spot: (time: Double, point: SportPoint)?
    /// When something was measured last, or it began (ms), and the latest fix.
    private var counted: Double?, latest: Double?
    private var hasMeasured = false
    private var isTired = false

    /// How near counts, for a fix this accurate (m); nil: it is too rough to tell. One rough fix is no way out of the area.
    func reachM(accuracy: Double = 0) -> Double? {
        guard accuracy <= Self.vagueM else { return nil }
        return level == .off ? Self.nearM : Self.leaveM + accuracy
    }

    /// How long it goes on from the latest fix if nothing more is heard (s); nil: it is off. No fix may come while you stay, so whoever
    /// holds this keeps the time too, and then calls `end`.
    var leftS: Double? {
        guard level != .off else { return nil }
        guard let counted, let latest else { return limitS }
        return max(0, limitS - (latest - counted) / 1000)
    }
    private var limitS: Double { hasMeasured ? patience.later : patience.first }

    /// The app is opened, or the recorder switched on: the time counts anew.
    mutating func begin() {
        (spot, counted, latest, isTired) = (nil, nil, nil, false)
        if level == .rest { level = .measure }
        if level == .off { hasMeasured = false }
    }

    /// Too long without anything measured.
    mutating func end() { (level, isTired) = (.off, true) }

    /// - Parameters:
    ///   - isNear: within `reachM` of a run, trail or lift; nil: not known.
    ///   - fix: nil: only `isNear` is news.
    ///   - measured: a stretch ended with this fix.
    ///   - onLift: it is on a lift's way, far from its stations: up there the first run is still to come.
    mutating func step(isNear: Bool?, fix: LiveFix? = nil, measured: Bool = false, onLift: Bool = false) {
        guard isNear != false else { self = SportWatch(patience: patience); return }
        guard let fix else {
            if isNear == true, level == .off, !isTired { level = .measure }
            return
        }
        if level == .off, isNear == nil { return }
        let p = SportPoint(fix.coordinate)
        let hasMoved = spot.map { SportGeo.distM($0.point, p) > max(Self.stillM, fix.accuracy) } ?? true
        if measured { (hasMeasured, isTired) = (true, false) }
        if measured || counted == nil || (onLift && hasMoved) { counted = fix.time }
        if measured || hasMoved { spot = (fix.time, p) }
        latest = fix.time
        if let counted, fix.time - counted > limitS * 1000 { isTired = true }
        level = isTired ? .off : fix.time - (spot?.time ?? fix.time) > Self.stillS * 1000 ? .rest : .measure
    }
}

nonisolated extension SportArea {
    /// Whether p is within so many metres of a run, trail or lift.
    func isNear(_ p: SportPoint, within m: Double) -> Bool {
        ways.contains { SportGeo.beside($0.path, p).d <= m } || lifts.contains { SportGeo.beside($0.path, p).d <= m }
    }

    /// Whether p is on a lift's way, well away from both its stations.
    func isOnLift(_ p: SportPoint) -> Bool {
        lifts.contains { l in
            guard let a = l.path.first, let b = l.path.last, SportGeo.distM(a, p) > 200, SportGeo.distM(b, p) > 200 else { return false }
            return SportGeo.beside(l.path, p).d <= 40
        }
    }
}
