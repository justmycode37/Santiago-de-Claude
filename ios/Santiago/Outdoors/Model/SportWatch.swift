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
    /// With nothing measured for this long it ends (s).
    static let idleS = 3 * 3600.0

    /// How near counts now (m).
    var reachM: Double { level == .off ? Self.nearM : Self.leaveM }

    /// Since when you are at about the same place.
    private var spot: (time: Double, point: SportPoint)?
    /// When something was measured last, or it began (ms).
    private var counted: Double?
    private var isTired = false

    /// The app is opened, or the recorder switched on: the hours count anew.
    mutating func begin() {
        (spot, counted, isTired) = (nil, nil, false)
        if level == .rest { level = .measure }
    }

    /// `isNear`: within `reachM` of a run, trail or lift. `fix` nil: only that is news. `measured`: a stretch ended with this fix.
    mutating func step(isNear: Bool, fix: LiveFix? = nil, measured: Bool = false) {
        guard isNear else { self = SportWatch(); return }
        guard let fix else {
            if level == .off, !isTired { level = .measure }
            return
        }
        let p = SportPoint(fix.coordinate)
        if measured || counted == nil { counted = fix.time }
        if measured || spot.map({ SportGeo.distM($0.point, p) > max(Self.stillM, fix.accuracy) }) ?? true { spot = (fix.time, p) }
        if let counted, fix.time - counted > Self.idleS * 1000 { isTired = true }
        level = isTired ? .off : fix.time - (spot?.time ?? fix.time) > Self.stillS * 1000 ? .rest : .measure
    }
}

nonisolated extension SportArea {
    /// Whether p is within so many metres of a run, trail or lift.
    func isNear(_ p: SportPoint, within m: Double) -> Bool {
        ways.contains { SportGeo.beside($0.path, p).d <= m } || lifts.contains { SportGeo.beside($0.path, p).d <= m }
    }
}
