import Foundation
import Observation

/// The trip on the watch: the one the iPhone follows, or one that was started here.
@Observable final class TripStore {
    /// What it says now; nil: no trip is followed.
    private(set) var now: TripNow?
    private(set) var words: TripNowWords?
    /// Its rides and times, for the steps.
    private(set) var journey: OutsideJourney?
    /// The iPhone follows it, and knows where one is; else it goes by the times.
    private(set) var isPhones = false
    /// Nothing new has come for a while.
    private(set) var isStale = false

    /// Follow this one from the watch.
    func start(_ journey: OutsideJourney) {}
    /// Follow no more, wherever it was started.
    func end() {}
}
