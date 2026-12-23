import MapKit
import SwiftUI

/// The three outdoor add-ons' stores.
@Observable
final class Outdoors {
    let ski: SportStore
    let bike: SportStore
    let hikes = HikeStore()
    let skiTrip: SportTripPlanner
    let bikeTrip: SportTripPlanner

    init(app: AppModel) {
        /// Your position, when it is not older than a quarter of an hour.
        func you() -> SportPoint? { app.location.location.flatMap { $0.timestamp.timeIntervalSinceNow > -900 ? SportPoint($0.coordinate) : nil } }
        ski = SportStore(.ski, you: you)
        bike = SportStore(.mtb, you: you)
        skiTrip = SportTripPlanner(store: ski, plan: SportTripPlanner.engine(app)) { app.journeys.take($0) }
        bikeTrip = SportTripPlanner(store: bike, plan: SportTripPlanner.engine(app)) { app.journeys.take($0) }
    }

    func store(_ sport: Sport) -> SportStore { sport == .ski ? ski : bike }
    var sports: [(store: SportStore, trip: SportTripPlanner, addon: Addon)] { [(ski, skiTrip, .ski), (bike, bikeTrip, .mtb)] }
}

/// Puts the outdoor stores into the environment and tells them where you are, what the map shows, which add-ons are on and what
/// journeys were planned. One line in SantiagoApp: `.outdoorStores(app)`, inside `.addonStores(app)`.
struct OutdoorStores: ViewModifier {
    let app: AppModel
    @State private var outdoors: Outdoors
    @State private var tripAddons = TripAddons()
    @State private var lastFix = Date.distantPast
    @Environment(Addons.self) private var addons
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel) {
        self.app = app
        _outdoors = State(initialValue: Outdoors(app: app))
    }

    private struct Trip: Equatable {
        var answers: Int
        var trip: Int
        var detour: TripDetour?
        var on: [Bool]
    }

    private var on: [Bool] { [addons.isEnabled(.ski), addons.isEnabled(.mtb), addons.isEnabled(.hiking)] }
    private var trip: Trip { Trip(answers: app.journeys.answers, trip: app.journeys.tripNumber, detour: app.journeys.detour, on: on) }

    /// What the way shown means for the journey it is part of.
    private struct Way: Equatable { var side: TripSide?, seconds: Double? }
    private func way(_ s: SportStore) -> Way { Way(side: s.way?.trip, seconds: s.way?.route?.seconds) }

    func body(content: Content) -> some View {
        content
            .environment(outdoors)
            .environment(tripAddons)
            .onChange(of: on, initial: true) { _, _ in switchAddons() }
            .onChange(of: trip) { _, _ in updateTrip() }
            .onChange(of: way(outdoors.ski)) { _, _ in outdoors.skiTrip.follow() }
            .onChange(of: way(outdoors.bike)) { _, _ in outdoors.bikeTrip.follow() }
            .onChange(of: app.visibleRegion.map(RegionKey.init), initial: true) { _, _ in showRegion() }
            .onChange(of: app.location.location) { _, _ in readFixes() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { outdoors.sports.forEach { $0.store.recorder.save() } }
            }
            .onOpenURL { url in
                guard url.isFileURL else { return }
                let isOn = addons.isEnabled(.hiking)
                Task { await outdoors.hikes.receive(url, isOn: isOn) }
                if !isOn { app.open(.addons) }
            }
    }

    private func switchAddons() {
        for s in outdoors.sports {
            let isOn = addons.isEnabled(s.addon)
            s.store.setOn(isOn)
            if isOn { tripAddons.add(s.trip) } else { tripAddons.remove(s.trip) }
        }
        if addons.isEnabled(.hiking) {
            Task { await outdoors.hikes.readWaiting() }
        } else {
            outdoors.hikes.closeList()
            outdoors.hikes.close()
        }
        updateTrip()
    }

    private func updateTrip() {
        let j = app.journeys
        var planned: SportTripPlanner.Trip?
        if j.phase == .loaded, let from = j.plannedFrom, let to = j.plannedTo, let best = j.bestID.flatMap(j.journey(id:)) {
            planned = .init(from: from, to: to, query: j.query, plans: SportPlans(journeys: j.journeys, walk: j.walkOnly, best: best))
        }
        for s in outdoors.sports { s.trip.update(planned, detour: j.detour, otherIsOn: addons.isEnabled(s.addon == .ski ? .mtb : .ski)) }
    }

    private func showRegion() {
        guard let r = app.visibleRegion else { return }
        let box = SportBox(r.center.longitude - r.span.longitudeDelta / 2, r.center.latitude - r.span.latitudeDelta / 2,
                           r.center.longitude + r.span.longitudeDelta / 2, r.center.latitude + r.span.latitudeDelta / 2)
        let zoom = PlaceLayout.zoom(longitudeDelta: r.span.longitudeDelta) - 1 // (as the web map counts it: tiles of 512)
        for s in outdoors.sports { s.store.show(box, zoom: zoom) }
        // (the size only tells swisstopo how fine to look: a phone's width, and the height that goes with the region)
        let height = r.span.longitudeDelta > 0 ? 390 * r.span.latitudeDelta / (r.span.longitudeDelta * cos(r.center.latitude * .pi / 180)) : 800
        outdoors.hikes.show(box, zoom: zoom, width: 390, height: Int(min(2000, max(100, height))))
    }

    /// Every fix since the last time, not only the latest: the speed is measured from them.
    private func readFixes() {
        for l in app.location.recentFixes where l.timestamp > lastFix {
            lastFix = l.timestamp
            guard let fix = LiveFix(l) else { continue }
            for s in outdoors.sports { s.store.position(fix, simulated: l.sourceInformation?.isSimulatedBySoftware == true) }
        }
    }
}

extension View {
    /// The ski, bike and hiking add-ons' stores (see `OutdoorStores`).
    func outdoorStores(_ app: AppModel) -> some View { modifier(OutdoorStores(app: app)) }
}

extension SportTripPlanner {
    /// Plans with the engine and the traveller's settings, as the journeys on screen are.
    static func engine(_ app: AppModel) -> Plan {
        { from, to, query, via in
            let settings = app.settings.settings
            var request = JourneyPlanning.request(from: from.point.coordinate, to: to.point.coordinate, toKanteID: to.id, at: query.date, arriveBy: false, options: settings.planOptions)
            if let via {
                var v = Kante_V1_Via()
                v.place.pos = Kante_V1_Coord(via.place.point.coordinate)
                if via.place.isStation, let id = via.place.id { v.place.id = id }
                v.stayS = UInt32(max(0, via.stayS))
                request.via = [v]
            }
            let kante = app.kante, closer = settings.lessOutside ? JourneyPlanning.closerRequest(request) : nil, asked = request
            async let answer = try? kante.plan(asked)
            async let extra = Self.ask(kante, closer)
            guard let a = await answer else { return nil }
            return JourneyPlanning.result(answer: a, extra: await extra, request: asked, lessOutside: settings.lessOutside, shelter: .bundled)
                .map { SportPlans(journeys: $0.list, walk: $0.walk, best: $0.best) }
        }
    }

    private static func ask(_ kante: KanteClient, _ request: Kante_V1_PlanRequest?) async -> Kante_V1_PlanResponse? {
        guard let request else { return nil }
        return try? await kante.plan(request)
    }
}
