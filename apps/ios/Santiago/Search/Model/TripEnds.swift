import Foundation

/// The trip whose ends the search sets (the app; a stand-in in the tests).
protocol TripHost: AnyObject {
    /// nil: where you are.
    var from: AppPlace? { get set }
    var to: AppPlace? { get set }
    /// The trip is open on the page on show: a place that is picked there is another end of it.
    var isTripOpen: Bool { get }
    /// Leaving now again and by no stop on the way, whatever was chosen for the trip before.
    func resetTime()
}

extension TripHost {
    /// The trip is one of another page: what is picked here begins a new one, from where the traveller is, leaving now and by no stop on
    /// the way.
    var isElsewhere: Bool { to != nil && !isTripOpen }
    func beginAnew() {
        from = nil
        resetTime()
    }
}

/// Setting the trip's ends from what was picked, and what the history keeps of it (`choose`, `chooseTrip`, `startHere` in
/// apps/web/src/app/trip-ends.ts, `rememberChoice`, `rememberTrip` in search-history-ui.ts). Each says whether it did: both ends at one
/// spot are refused.
struct TripEnds {
    let trip: any TripHost
    let history: SearchHistory

    /// A place picked as the destination, from where the trip starts now. The place is remembered, and the trip when its start
    /// was picked too. The first destination leaves now; another one keeps the time that was chosen, unless the trip is one of another page.
    func choose(_ place: AppPlace) -> Bool {
        let isNew = trip.isElsewhere
        if place.isSameEnd(as: isNew ? nil : trip.from) { return false }
        if isNew { trip.beginAnew() } else if trip.to == nil { trip.resetTime() }
        remember(place)
        rememberTrip(from: trip.from, to: place)
        trip.to = place
        return true
    }

    /// A trip of the history: it leaves now. Only the trip is remembered, not its places.
    func choose(from: AppPlace, to: AppPlace) -> Bool {
        if to.isSameEnd(as: from) { return false }
        trip.resetTime()
        rememberTrip(from: from, to: to)
        (trip.from, trip.to) = (from, to)
        return true
    }

    /// A place picked as where the trip starts. With a destination it is a trip, which is remembered with the place.
    func start(at place: AppPlace) -> Bool {
        if place.isSameEnd(as: trip.to) { return false }
        trip.from = place
        if let to = trip.to {
            remember(place)
            rememberTrip(from: place, to: to)
        }
        return true
    }

    /// A place put into one of the trip's fields, on the timetable or the trip's card: remembered as above, and the time and the stop on
    /// the way that were chosen there stay.
    func fill(start: Bool, with place: AppPlace) -> Bool {
        if place.isSameEnd(as: start ? trip.to : trip.from) { return false }
        if start { trip.from = place } else { trip.to = place }
        remember(place)
        if let to = trip.to { rememberTrip(from: trip.from, to: to) }
        return true
    }

    /// Both fields from a trip of before, at the time that is chosen.
    func fill(from: AppPlace, to: AppPlace) -> Bool {
        if to.isSameEnd(as: from) { return false }
        rememberTrip(from: from, to: to)
        (trip.from, trip.to) = (from, to)
        return true
    }

    enum Swapped { case trip, asksDestination, sameSpot }

    /// The way back (`swapNow`): where you are, `here`, is the start where none is picked, and the trip is remembered. With neither, the
    /// destination becomes the start, and where to is still to be said.
    func swap(here: AppPlace?) -> Swapped {
        guard let start = trip.from ?? here else {
            (trip.from, trip.to) = (trip.to, nil)
            return .asksDestination
        }
        if start.isSameEnd(as: trip.to) { return .sameSpot }
        // (where you were when it became the destination is not where you start from now)
        let from = trip.to?.kind == .currentLocation && here != nil ? nil : trip.to
        (trip.from, trip.to) = (from, start)
        rememberTrip(from: from, to: start)
        return .trip
    }

    /// Opened from outside (a shortcut, a shared place): from where you are, now, whatever was planned before.
    func startAfresh() {
        trip.beginAnew()
    }

    private func remember(_ p: AppPlace) {
        if let hp = p.historyPlace, hp.origin != "pin" { history.record(place: hp) }
    }

    private func rememberTrip(from: AppPlace?, to: AppPlace) {
        if let from = from?.historyPlace, let to = to.historyPlace, from.origin != "pin",
           to.origin != "pin"
        { history.record(.trip(
            from: from,
            to: to
        )) }
    }
}
