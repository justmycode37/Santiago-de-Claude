import ActivityKit
import Foundation

/// The followed journey on the Lock Screen and in the Dynamic Island, told by the app alone (no push server): the activity's own clocks
/// run on between the updates, and it says so where none have come for a while.
final class TripActivity {
    private var activity: Activity<TripActivityAttributes>?
    private var shown: TripNow?
    private var shownAt = ContinuousClock.now
    /// The step looked at with "Next", and until when.
    private var ahead: (step: Int, until: ContinuousClock.Instant)?
    /// Changes of what is said go out at once; its distances and times at most so often.
    static let everyS = 5.0, aheadS = 15.0
    /// Without an update for so long it is marked as old; it is told again before that.
    static let staleS = 240.0, againS = 120.0

    /// One left over from before the app was ended follows nothing any more.
    static func endOrphans() {
        Task { for a in Activity<TripActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    /// The followed journey as it is now. `isVisible`: only then may iOS be asked for a new one.
    func show(_ f: TripFollower, _ g: Guidance, now: Double, isVisible: Bool) {
        if activity?.activityState == .dismissed { return } // (swiped away: that is their wish until the next journey)
        var state = TripNow(f, g, now: now)
        if let a = ahead { if a.until > .now, let s = TripNow(ahead: a.step, of: f) { state = s } else { ahead = nil } }
        let age = ContinuousClock.now - shownAt, isNews = shown.map { $0.title != state.title || $0.tone != state.tone || $0.isAhead != state.isAhead || $0.warning != state.warning } ?? true
        guard isNews || (state != shown && age >= .seconds(Self.everyS)) || age >= .seconds(Self.againS) else { return }
        // (before the trip nobody tells it anything: it is as old as it should be)
        let content = ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: max(Self.staleS, f.trip.start - now - TripFollower.T.liveS + Self.staleS)))
        if let activity, activity.activityState != .ended {
            Task { await activity.update(content) }
        } else {
            guard isVisible, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let words = TripNowWords(destination: f.trip.destination, next: String(localized: "Next"), end: String(localized: "End"), stale: String(localized: "Not updated for a while"),
                                     arrival: String(localized: "Arrival"))
            activity = try? Activity.request(attributes: TripActivityAttributes(words: words), content: content)
            guard activity != nil else { return }
        }
        (shown, shownAt) = (state, .now)
    }

    /// "Next": the step after the one shown; after the last, the present one again.
    func lookAhead(from step: Int, in f: TripFollower) {
        let i = (ahead.map { $0.until > .now ? $0.step : step } ?? step) + 1
        ahead = f.trip.steps.indices[min(i, f.trip.steps.count)...].first { TripNow(ahead: $0, of: f) != nil }.map { ($0, .now + .seconds(Self.aheadS)) }
        if ahead == nil { shown = nil }
    }

    /// It is followed no more. Arrived, it stays until ten minutes after the trip's end (`syncOngoing` of the web), else it goes at once.
    func end(hasArrived: Bool = false, tripEnd: Double = 0, now: Double = 0) {
        guard let activity else { return }
        let left = tripEnd + 600 - now, last = shown.map { ActivityContent(state: $0, staleDate: nil) }
        Task { await activity.end(last, dismissalPolicy: hasArrived && left > 0 ? .after(Date(timeIntervalSinceNow: left)) : .immediate) }
        (self.activity, shown, ahead) = (nil, nil, nil)
    }
}
