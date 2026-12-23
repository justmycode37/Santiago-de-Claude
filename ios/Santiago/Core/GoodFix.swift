import CoreLocation

extension LocationService {
    /// Where the traveller is, when that is known well enough to say what leaves from there and when to go: a fix of the last two minutes
    /// that is less than 500 m off (as the AR camera asks for its stops, AR/Model/ScanSession.swift). nil: say that it is looked for, and
    /// plan nothing from an older one. A page that uses it calls `keepFixGood` while it is on show.
    var goodFix: CLLocation? { location.flatMap { Self.isGood($0, now: Date()) ? $0 : nil } }

    nonisolated static func isGood(_ fix: CLLocation, now: Date) -> Bool {
        // (the phone's own clock stamps the fixes, not `AppClock`)
        StillHere.isGood(.init(fix), now: now.timeIntervalSince1970)
    }

    /// Until the task ends `goodFix` does not run out, also while the phone lies still (`StillHere`). `who`: the page, as in `want`.
    func keepFixGood(for who: String) async {
        var still = StillHere()
        defer { want([], for: who) }
        while !Task.isCancelled {
            var isAsking = false
            // (without "Precise Location" no fix is ever good: the page asks for that instead)
            if isAuthorized, isPrecise, case .ask(let anew) = still.step(location.map { .init($0) }, now: Date().timeIntervalSince1970) {
                isAsking = true
                want([.way], for: who)
                if anew { start() }
            } else { want([], for: who) }
            try? await Task.sleep(for: .seconds(isAsking || !isAuthorized ? 1 : 5))
        }
    }
}

private nonisolated extension StillHere.Fix {
    init(_ l: CLLocation) { self.init(accuracy: l.horizontalAccuracy, at: l.timestamp.timeIntervalSince1970) }
}
