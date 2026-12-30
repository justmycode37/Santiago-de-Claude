import CoreLocation

/// Whether the position is where the traveller is now, for what starts there: iOS keeps the last one while the iPhone is locked, and it can
/// be hours old when a widget or a notification opens the app.
nonisolated enum StartPosition {
    /// So long what starts at the traveller waits for a position (the web's WAIT_MS), and one older than `freshS` counts as none.
    static let waitS = Double(StartupPolicy.positionWaitMs) / 1000,
               freshS = Double(StartupPolicy.positionFreshMs) / 1000
    /// One that is further off than this is the area, not the place.
    static let roughM = Double(StartupPolicy.roughPositionM)
    /// Nearer than this to the old start, the journeys are the same ones.
    static let movedM = Double(StartupPolicy.replanDistanceM)
    /// Nearer than this to the old start its journeys are still of use where no new ones come.
    static let nearM = Double(StartupPolicy.keepPlanDistanceM)

    /// - Parameter isPrecise: without "Precise Location" none is exact: it is as good as it gets.
    static func isCurrent(_ l: CLLocation?, isPrecise: Bool = true, now: Date = Date()) -> Bool {
        guard let l else { return false }
        return abs(now.timeIntervalSince(l.timestamp)) < freshS && (!isPrecise || l.horizontalAccuracy <= roughM)
    }

    /// Whether a trip planned from the old position is planned again from the new one.
    static func plansAgain(from old: CLLocation, at new: CLLocation) -> Bool {
        new.distance(from: old) >= movedM
    }

    /// Whether the journeys from the old position stay where those from the new one cannot be had.
    static func staysUseful(from old: CLLocation, at new: CLLocation) -> Bool {
        new.distance(from: old) < nearM
    }

    /// Waits until `isCurrent` says so, or the time is up; whether it does then. Looks every 100 ms and counts the looks, not the clock:
    /// while the app is busy (just opened, say) a position that has come could otherwise be too late before anybody has looked.
    @MainActor static func wait(_ seconds: Double = waitS, until isCurrent: () -> Bool) async -> Bool {
        var looks = Int((seconds * 10).rounded(.up))
        while !isCurrent(), looks > 0, !Task.isCancelled {
            looks -= 1
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isCurrent()
    }
}
