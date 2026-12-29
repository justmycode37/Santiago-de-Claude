import ActivityKit
import Foundation

/// The followed journey on the Lock Screen and in the Dynamic Island, told by the app alone (no push server): the activity's own clocks
/// run on between the updates, and it says so where none have come for a while.
final class TripActivity {
    private var activity: Activity<TripActivityAttributes>?
    private var pace = ActivityPace(), asks = ActivityAsks()
    private var shift = ClockShift()
    /// The step looked at with "Next", and until when.
    private var ahead: (step: Int, until: ContinuousClock.Instant)?
    static let aheadS = 15.0

    /// One left over from before the app was ended follows nothing any more.
    static func endOrphans() async {
        for a in Activity<TripActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
    }
    /// It says that it is old: the app was ended, and cannot follow anything again before it is opened.
    static func markOrphans() async {
        for a in Activity<TripActivityAttributes>.activities { await a.update(ActivityContent(
            state: a.content.state,
            staleDate: .now
        )) }
    }

    /// The followed journey as it is now. `isVisible`: only then may iOS be asked for a new one.
    func show(_ f: TripFollower, _ g: Guidance, stale: String? = nil, now: Double, isVisible: Bool) {
        if activity?.activityState == .dismissed { return } // (swiped away: that is their wish until the next journey)
        var state = TripNow(f, g, stale: stale, now: now)
        if let a = ahead { if a.until > .now, let s = TripNow(ahead: a.step, of: f) { state = s } else { ahead = nil } }
        // (its clocks run by the phone's, which may be off)
        state = state.onPhone(ahead: shift.ahead(trip: now, phone: Date().timeIntervalSince1970))
        let clock = ProcessInfo.processInfo.systemUptime
        // (iOS has ended it, after 8 hours: what it showed is gone, so a new one is due even where nothing has changed)
        if activity?.activityState == .ended { pace.reset() }
        guard pace.isDue(state, now: clock) else { return }
        // (before the trip nobody tells it anything: it is as old as it should be)
        let content = ActivityContent(
            state: state,
            staleDate: Date(timeIntervalSinceNow: max(
                ActivityPace.staleS,
                f.trip.start - now - TripFollower.T.liveS + ActivityPace.staleS
            ))
        )
        if let activity, activity.activityState != .ended {
            Task { await activity.update(content) }
            pace.told(state, now: clock)
        } else {
            guard isVisible, let n = asks.ask(now: clock) else { return }
            let words = TripNowWords.own(destination: f.trip.destination)
            Task {
                let new = await Self.request(TripActivityAttributes(words: words), content)
                guard asks.answered(n, isThere: new != nil, now: ProcessInfo.processInfo.systemUptime) else {
                    await new?.end(nil, dismissalPolicy: .immediate)
                    return
                }
                guard let new else { return }
                activity = new
                pace.told(state, now: clock) // (what has come up meanwhile goes out with the next look)
            }
        }
    }
    /// Away from the main thread: iOS may take seconds to refuse one.
    @concurrent private nonisolated static func request(
        _ a: TripActivityAttributes,
        _ content: ActivityContent<TripNow>
    ) async -> Activity<TripActivityAttributes>? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        return try? Activity.request(attributes: a, content: content)
    }
    /// The app has come to the front: after a refusal a new one may be asked for at once. (For another journey `end` sees to that.)
    func mayAskAgain() {
        asks.reset()
    }

    /// "Next": the step after the one shown; after the last, the present one again.
    func lookAhead(from step: Int, in f: TripFollower) {
        let i = (ahead.map { $0.until > .now ? $0.step : step } ?? step) + 1
        ahead = f.trip.steps.indices[min(i, f.trip.steps.count)...].first { TripNow(ahead: $0, of: f) != nil }.map { (
            $0,
            .now + .seconds(Self.aheadS)
        ) }
        if ahead == nil { pace.reset() }
    }

    /// It is followed no more. Arrived, it stays until ten minutes after the trip's end (`syncOngoing` of the web), else it goes at once.
    func end(hasArrived: Bool = false, tripEnd: Double = 0, now: Double = 0) {
        asks.end()
        guard let activity else { return }
        let left = tripEnd + 600 - now, last = pace.shown.map { ActivityContent(state: $0, staleDate: nil) }
        Task { await activity.end(
            last,
            dismissalPolicy: hasArrived && left > 0 ? .after(Date(timeIntervalSinceNow: left)) : .immediate
        ) }
        (self.activity, pace, ahead) = (nil, ActivityPace(), nil)
    }
}

extension TripNowWords {
    /// In the app's language.
    static func own(destination: String) -> TripNowWords {
        TripNowWords(
            destination: destination,
            next: String(localized: "Next"),
            end: String(localized: "End"),
            stale: String(localized: "Not updated for a while"),
            arrival: String(localized: "Arrival"),
            isRightToLeft: AppText.language.isRightToLeft,
            then: String(localized: "Then"),
            minutes: String(localized: "min"),
            leaveAt: String(localized: "Leave at"),
            leaveIn: String(localized: "Leave in"),
            otherWay: String(localized: "Find another way")
        )
    }
}
