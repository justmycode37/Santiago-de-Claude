import CoreLocation
import Foundation

/// The stops around a place, from the list that comes with the app: without asking anybody.
nonisolated struct NearStop: Hashable, Sendable, Identifiable {
    var stop: OutsideStop
    var mode: PlatformStop.Mode
    /// As the crow flies, to its nearest platform.
    var metres: Double
    var id: String { stop.uic }
}

nonisolated enum NearStops {
    /// None further than this, as on the iPhone's Now page.
    static let withinM = 1000.0

    /// The few worth a line on a wrist, nearest first. Which few: a railway station counts as if it were much nearer than it is, and a tram stop a bit, as more
    /// leaves from there. So the station 300 m away stays in the list whatever stands at each corner before it, and a street full of stops does not fill it.
    static func find(at c: CLLocationCoordinate2D, in pack: PlatformPack, limit: Int = 6) -> [NearStop] {
        pack.stops(near: c, within: withinM).compactMap { near -> NearStop? in
            let stop = OutsideStop(uic: String(near.stop.uic), name: near.stop.name)
            // (abroad the engine knows none by its number)
            return stop.stations.isEmpty ? nil : NearStop(stop: stop, mode: near.stop.mode, metres: near.distance)
        }
        .sorted { ($0.weighed, $0.id) < ($1.weighed, $1.id) }.prefix(max(0, limit))
        .sorted { ($0.metres, $0.id) < ($1.metres, $1.id) }
    }
}

nonisolated private extension NearStop {
    var weighed: Double {
        switch mode {
        case .train: metres * 0.4
        case .tram: metres * 0.8
        case .bus, .boat, .cable: metres
        }
    }
}

/// Which position is good enough for the stops around one and the ways from here: as `StartPosition` has it for the iPhone, and with less for the battery.
nonisolated enum NearFix {
    /// An older one is where they were, and one further off is the area, not the place.
    static let freshS = 120.0, roughM = 500.0
    /// With one as good as this it is not looked for any longer, and after this long not with any.
    static let enoughM = 100.0, looksS = 30.0
    /// On a page that stays on show it is looked for anew from this age on, so that there is a new one before the old one says nothing any more.
    static let againS = 60.0

    static func isGood(_ l: CLLocation, now: Date) -> Bool {
        abs(now.timeIntervalSince(l.timestamp)) < freshS && (0 ... roughM).contains(l.horizontalAccuracy)
    }
    static func isEnough(_ l: CLLocation, now: Date) -> Bool {
        isGood(l, now: now) && l.horizontalAccuracy <= enoughM
    }
    /// The one known still counts: while it is looked for anew a bit longer than one that has just been found, or it would be gone for some seconds each time.
    static func isHeld(_ l: CLLocation, now: Date) -> Bool {
        abs(now.timeIntervalSince(l.timestamp)) < freshS + looksS && (0 ... roughM).contains(l.horizontalAccuracy)
    }
    /// It is looked for (anew).
    static func isDue(_ known: CLLocation?, now: Date) -> Bool {
        guard let known else { return true }
        return !isEnough(known, now: now) || abs(now.timeIntervalSince(known.timestamp)) >= againS
    }
    /// Whether what was just found is taken. (One that is good enough also in place of a better one that is older: with that the search is over.)
    static func takes(_ new: CLLocation, over known: CLLocation?, now: Date) -> Bool {
        isBetter(new, than: known, now: now) || (isDue(known, now: now) && !isDue(new, now: now))
    }
    /// Whether `new` takes the place of the one known: a rougher one does only once they may be somewhere else.
    static func isBetter(_ new: CLLocation, than old: CLLocation?, now: Date) -> Bool {
        guard isGood(new, now: now) else { return false }
        guard let old, isGood(old, now: now) else { return true }
        return new.horizontalAccuracy <= old.horizontalAccuracy || new.distance(from: old) > old
            .horizontalAccuracy + new.horizontalAccuracy
    }
}
