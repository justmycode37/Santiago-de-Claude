import Foundation
import WidgetKit

/// Tells the complications what the app knows of the saved places' ways and of the starred stops, and the system when they are to be drawn again or asked anew what they
/// offer (docs/watch.md, "Complications"). Only where something has changed: they may be drawn again only so often a day.
final class WatchFaceTeller {
    private let store: OutsideStore
    private let ways: WaysStore
    private var spots: [String: WatchSpot] = [:]
    /// The stops whose place was looked for.
    private var looked: [OutsideStop] = []
    private var looking: Task<Void, Never>?

    init(store: OutsideStore, ways: WaysStore) {
        (self.store, self.ways) = (store, ways)
        ways.changed = { [weak self] in self?.tellWays() }
    }

    /// The iPhone has said something, or what it said last was read again.
    func take(_ new: WatchNews) {
        spots = new.spots
        tellWays()
        let center = WidgetCenter.shared, hasOtherTimes = store.hasOtherTripTimes()
        if store.takeNewFaces() {
            center.invalidateConfigurationRecommendations()
            for kind in [OutsideKind.nextTrip, OutsideKind.departures, OutsideKind.places] {
                center.invalidateRelevance(ofKind: kind)
            }
        } else if hasOtherTimes {
            center.invalidateRelevance(ofKind: OutsideKind.nextTrip)
        }
        lookForStops()
    }

    private func tellWays() {
        guard store.tell(found: ways.kept, spots: spots, now: Date.now.timeIntervalSince1970 + store.clockError)
        else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.places)
        WidgetCenter.shared.invalidateRelevance(ofKind: OutsideKind.places)
    }

    /// Where the starred stops are, so that their departures come up in the Smart Stack near them. The list of all stops is a large one: it is read a moment later, when
    /// the first page stands, and away from the main thread.
    private func lookForStops() {
        let stops = store.starredStops
        guard stops != looked else { return }
        looked = stops
        looking?.cancel()
        guard Set(stops) != Set(store.stopPins.map(\.stop)) else { return }
        looking = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let pack = await PlatformStore.shared.pack(), !Task.isCancelled, let self,
                  self.store.tell(stopPins: WatchStopPin.pins(of: stops, in: pack)) else { return }
            WidgetCenter.shared.invalidateRelevance(ofKind: OutsideKind.departures)
        }
    }
}

extension WatchModel {
    /// The departures of a stop that was tapped on a complication: under its name, also where the iPhone no longer names it.
    func openBoard(_ uic: String) {
        let named = (news.map { $0.stops + [$0.last].compactMap(\.self) } ?? []).first { $0.uic == uic }
            ?? store.knownStop(uic: uic)
        path = [.board(named ?? OutsideStop(uic: uic, name: words.departures))]
        guard named == nil else { return }
        Task {
            // (as long as they are still there)
            guard let pack = await PlatformStore.shared.pack(), let found = StopSearch.stop(uic, in: pack),
                  case .board(let shown) = path.last, path.count == 1, shown.uic == uic else { return }
            path = [.board(found)]
        }
    }
}
