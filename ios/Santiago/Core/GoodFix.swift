import CoreLocation

extension LocationService {
    /// Where the traveller is, when that is known well enough to say what leaves from there and when to go: a fix of the last two minutes
    /// that is less than 500 m off (as the AR camera asks for its stops, AR/Model/ScanSession.swift). nil: say that it is looked for, and
    /// plan nothing from an older one.
    var goodFix: CLLocation? { location.flatMap { Self.isGood($0, now: Date()) ? $0 : nil } }

    nonisolated static func isGood(_ fix: CLLocation, now: Date) -> Bool {
        // (the phone's own clock stamps the fixes, not `AppClock`)
        fix.horizontalAccuracy >= 0 && fix.horizontalAccuracy < 500 && abs(now.timeIntervalSince(fix.timestamp)) < 120
    }
}
