import CoreLocation
import SwiftUI

/// An end of the trip, or a stop on the way, whose pin was let go at another place of the map: it stands there from then on, until journeys go there.
struct MovedPin: Equatable {
    let end: TripEnd
    let place: AppPlace
    /// It is the trip under way that would go there: they are asked whether that ends (`EndFollowing`).
    var isAsking = false
}

/// "Hold a pin and move it" (`dropPin` of apps/web/src/app/pins.ts).
extension SearchStore {
    /// The trip's pin was let go there: its place is set, by the name of what stands there if that comes soon, and the journeys are planned again. False, and
    /// said so: it cannot be there.
    func movePin(_ end: TripEnd, to c: CLLocationCoordinate2D) -> Bool {
        guard let app, let place = pinPlace(end, at: c, from: app.from, to: app.to) else { return false }
        // (the pin moved before this one still waits for its name: it is set without)
        let hasOther = if let was = moved, isNamingMoved { set(was.end, to: was.place) } else { false }
        let pin = MovedPin(end: end, place: place), at = LatLon(c)
        moved = pin
        isNamingMoved = true
        let trip = tripAsked
        moveTask?.cancel()
        moveTask = Task { [weak self, places] in
            let asked = Task { try? await places.reverse(at) }
            let name = await Within.seconds(2) { await asked.value }
            let found = Self.pin(at, title: name), isLate = name == nil || Task.isCancelled
            if isLate { Task { [weak self] in if let name = await asked.value { self?.rename(found, title: name) } } }
            guard let self, !Task.isCancelled else { return }
            isNamingMoved = false
            // (closed meanwhile, or it is another trip by now)
            guard trip == tripAsked else { return moved = nil }
            guard set(end, to: found.appPlace) || hasOther else { return moved = nil }
            if !app.path.contains(where: \.isTrip) { app.open(.journeys) }
            app.planTripAgain()
            while app.journeys.phase == .loading, !Task.isCancelled { await app.journeys.settled() }
            if case .failed = app.journeys.phase { return } // (`movedPin`)
            if !Task.isCancelled { moved = nil }
        }
        return true
    }

    /// The pin that stands where it was let go. No journeys go there: it stays, to be moved on, as long as the trip asks for that place.
    var movedPin: MovedPin? {
        guard let app, let moved, !moved.isAsking, !isNamingMoved else { return moved }
        let vias = app.journeys.vias, asked: LatLon?
        switch moved.end {
        case .from: asked = app.from.map { LatLon($0.coordinate) }
        case .to: asked = app.to.map { LatLon($0.coordinate) }
        case .via(let i): asked = vias.indices.contains(i) ? LatLon(vias[i].place.coordinate) : nil
        }
        guard app.journeys.phase != .loaded, asked == LatLon(moved.place.coordinate) else { return nil }
        return moved
    }

    /// What a pin let go at `c` would be; nil, and said so: outside Switzerland, or where the trip's other end is.
    func pinPlace(_ end: TripEnd, at c: CLLocationCoordinate2D, from: AppPlace?, to: AppPlace?) -> AppPlace? {
        let at = LatLon(c), place = Self.pin(at).appPlace
        guard at.inSwitzerland else { flash(Self.onlySwitzerland); return nil }
        let other = switch end { case .from: to; case .to: from; case .via: nil as AppPlace? }
        guard !place.isSameEnd(as: other) else { flash(Self.sameEnds); return nil }
        return place
    }

    /// What the trip on the page is asked for by.
    private var tripAsked: [String?] {
        [app?.from?.id, app?.to?.id] + (app?.journeys.vias.map { "\($0.place.latitude),\($0.place.longitude)" } ?? [])
    }
}

extension TrackingStore {
    /// Whether the pin can be moved, of the journey on the map.
    /// - Parameter isFollowed: that is the one under way
    func canMovePin(_ end: TripEnd, isFollowed: Bool) -> Bool {
        let journeys = app.journeys
        if isFollowed { return own != nil && !end.isVia && journeys.detour == nil }
        // (an add-on's way has that end: it is not the trip's own)
        return switch end {
        case .from: app.to != nil && journeys.detour?.from == nil
        case .to: app.to != nil && journeys.detour?.to == nil
        case .via: takesViaPlace
        }
    }

    /// A pin of the journey on the map was let go at `c`. The trip under way ends for the new one, if they say so.
    func movePin(_ end: TripEnd, to c: CLLocationCoordinate2D, isFollowed: Bool, _ search: SearchStore) -> Bool {
        guard isFollowed else { return search.movePin(end, to: c) }
        guard let own, let place = search.pinPlace(
            end,
            at: c,
            from: own.startsHere ? nil : own.from?.place,
            to: own.to.place
        ) else { return false }
        search.moved = MovedPin(end: end, place: place, isAsking: true)
        if isArrived { endAndMove(search) } // (nothing is lost)
        return true
    }

    /// "End following": its trip is planned again from the page, with the pin where it is now.
    func endAndMove(_ search: SearchStore) {
        guard let pin = search.moved, pin.isAsking else { return }
        guard let own else { return search.moved = nil }
        let trip = own.by(viasAhead().vias)
        stop()
        app.journeys.take(trip)
        if !search.movePin(pin.end, to: pin.place.coordinate) { search.moved = nil }
    }
}

/// Asks before a pin that was moved ends the trip under way: over the sheet where that is up, else on the page.
struct MovedPinQuestion: ViewModifier {
    let isInSheet: Bool
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking

    func body(content: Content) -> some View {
        content
            .modifier(EndFollowing(asks: Binding { search.moved?.isAsking == true && app.sheetIsUp(search) == isInSheet
                } set: { _ in }, trip: tracking.underWay ?? "",
                keep: { search.moved = nil })
            {
                Haptics.play(.toggle(false)); tracking.endAndMove(search)
                })
    }
}
