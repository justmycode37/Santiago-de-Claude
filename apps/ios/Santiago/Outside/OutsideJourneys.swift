import Foundation
import WidgetKit

/// Tells the widget "Next trip" which journeys are saved and which one is followed (docs/outside.md).
final class OutsideJourneys {
    static let shared = OutsideJourneys(store: .shared) {
        WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.nextTrip)
    }

    private let store: OutsideStore
    private let reload: () -> Void
    /// nil: not known yet since the app was started; what was written before stays until then.
    private var saved: [SavedJourney]?
    private var followed: OutsideJourney??
    private var followedRides = ""

    init(store: OutsideStore, reload: @escaping () -> Void) {
        (self.store, self.reload) = (store, reload)
    }

    func tell(saved: [SavedJourney]) {
        self.saved = saved
        tell()
    }

    /// The trip that is followed, as often as it changes: what is written goes by the minute. nil: none is.
    /// - Parameter aboard: the rides they were seen on
    func follow(_ trip: JourneyTimeline?, aboard: Set<Int> = []) {
        let new = trip.flatMap { OutsideJourney(followed: $0, aboard: aboard) }
        guard followed != .some(new) else { return }
        (followed, followedRides) = (.some(new), trip?.journey.ridesKey ?? "")
        tell()
    }

    private func tell() {
        let before = store.journeys
        let own = followed ?? before.first(where: \.isFollowed)
        // (one that is followed is there once: with its times of now)
        let rest = saved
            .map { all in
                all.filter { followedRides.isEmpty || $0.j.rides != followedRides }.compactMap { OutsideJourney($0) }
            } ??
            before.filter { !$0.isFollowed }
        if store.tell([own].compactMap(\.self) + rest) { reload() }
    }
}

extension OutsideStore {
    /// The Now page's last answers for Home and Work, for the widget "Saved places": when to leave and with what, not where from or where to.
    func tell(_ kept: NowKept) {
        let ways = kept.answers.filter { [OutsidePlace.home, OutsidePlace.work].contains($0.key) }
            .mapValues { OutsideWays(
                ways: $0.options.compactMap { OutsideWay($0) },
                asked: $0.asked
            ) }.filter { !$0.value.ways.isEmpty }
        if tell(ways: ways) { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.places) }
    }
}
