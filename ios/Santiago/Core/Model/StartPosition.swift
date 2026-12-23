import CoreLocation

/// Whether the position is where the traveller is now, for what starts there: iOS keeps the last one while the iPhone is locked, and it can
/// be hours old when a widget or a notification opens the app.
nonisolated enum StartPosition {
    /// So long what starts at the traveller waits for a position (the web's WAIT_MS), and one older than `freshS` counts as none.
    static let waitS = 5.0, freshS = 120.0
    /// One that is further off than this is the area, not the place.
    static let roughM = 500.0
    /// Nearer than this to the old start, the journeys are the same ones.
    static let movedM = 100.0

    /// - Parameter isPrecise: without "Precise Location" none is exact: it is as good as it gets.
    static func isCurrent(_ l: CLLocation?, isPrecise: Bool = true, now: Date = Date()) -> Bool {
        guard let l else { return false }
        return abs(now.timeIntervalSince(l.timestamp)) < freshS && (!isPrecise || l.horizontalAccuracy <= roughM)
    }

    /// Whether a trip planned from the old position is planned again from the new one.
    static func plansAgain(from old: CLLocation, at new: CLLocation) -> Bool { new.distance(from: old) >= movedM }

    /// Waits until `isCurrent` says so, or the time is up; whether it does then.
    @MainActor static func wait(_ seconds: Double = waitS, until isCurrent: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while !isCurrent(), ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        return isCurrent()
    }
}
