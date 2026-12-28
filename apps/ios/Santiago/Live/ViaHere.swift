import Foundation

/// A spot on the map as a stop on the way: "Via here" on a dropped pin's card (apps/web/src/app/pins.ts `pinMenuItems`), and "Pick a spot on the map" for the trip under way.
extension TrackingStore {
    /// The spot would be a stop of the trip under way, unless another one is planned right under its card.
    private var viaIsUnderWay: Bool {
        isTracking && !isArrived && app.mapPath.last(where: { if case .tracking = $0 { true } else { $0.isTrip } })?
            .isTrip != true
    }
    var takesViaPlace: Bool { app.journeys.features.contains("via_place") }

    /// There is a trip that can have one more stop, and the engine plans by any place.
    func takesVia(_ place: AppPlace) -> Bool {
        guard takesViaPlace else { return false }
        if viaIsUnderWay { return !isReplanning && viasAhead().vias.count < JourneyVia.most }
        return app.journeys.takesAnotherVia && place.id != app.to?.id && place.id != app.from?.id
    }

    /// One more stop, after the last: the trip is on show again and planned by it.
    func goVia(_ place: AppPlace, _ search: SearchStore) {
        Haptics.play(.select)
        let isUnderWay = viaIsUnderWay
        app.close(place, search.latest(place))
        guard isUnderWay, let journeyID else {
            guard search.set(.via(app.journeys.vias.count), to: place) else { return }
            if !app.mapPath.contains(where: \.isTrip) {
                if let page = AppPage.allCases
                    .first(where: { app.paths[$0].contains(where: \.isTrip) }) { app.page = page }
                else { app.open(.journeys) }
            }
            return app.planTripAgain()
        }
        app.showGuide(journeyID)
        let ahead = viasAhead()
        addVia(place, to: ahead.vias, of: ahead)
    }

    /// - Parameter vias: those of `ahead` as they were changed meanwhile. Where another way was found since, they are no longer the ones to change.
    func addVia(_ place: AppPlace, to vias: [JourneyVia], of ahead: ViasAhead) {
        let now = viasAhead(), isSame = now.id == ahead.id
        var all = isSame ? vias : now.vias
        all.put(JourneyEnd(place), at: all.count)
        changeVias(all, behind: isSame ? ahead.behind : now.behind)
    }
}
