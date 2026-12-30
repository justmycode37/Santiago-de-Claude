import CoreLocation
import SwiftUI

// Where the 3D stations are entered from: a step of a journey, a platform or a stop, and what is read ahead for them
// (apps/web/src/extensions/station-3d/index.ts).

extension Addons {
    /// Whether to offer the 3D view of a station (a UIC number, an engine station id or a name): the 3D stations add-on is
    /// on, and the station has a model or a layout.
    func offersStation3D(_ stationID: String) -> Bool {
        isEnabled(.station3D) && Station3DCatalog
            .viewKey(for: stationID) != nil
    }
}

extension AppModel {
    /// The station views of the journey that is chosen, from where you are now: for what opens one, not for a view's `body`,
    /// which would be worked out again with every fix.
    var stationViews: JourneyStations { stationViews(user: location.location?.coordinate) }
    /// The same without where you are: which walks and platforms have a view.
    var plannedStationViews: JourneyStations { stationViews(user: nil) }
    private func stationViews(user: CLLocationCoordinate2D?) -> JourneyStations {
        JourneyStations(
            journeys.timeline,
            allowsFormation: journeys.timeline.map { journeys.publicAccess($0.journey).allowsFormation } == true,
            user: user,
            startIsChosen: from != nil,
            destination: (journeys.plannedTo ?? to)?.coordinate
        )
    }

    /// "Done" on the last step: the view closes, and the journey goes on to its next step.
    func station3DDone(_ r: Station3DRequest) {
        station3D = nil
        guard let i = r.step, let t = journeys.timeline, let j = journeys.selected, let part = JourneyStations.part(
            ofStep: i + 1,
            in: t
        ) else { return }
        journeys.focusedPart = part
        JourneyMapLayer.fit(j, app: self, part: part)
    }
}

/// "3D view" under a walk or a change of the chosen journey; nothing where the station cannot be shown.
struct StationStepButton: View {
    /// The step of `JourneyStore.timeline`.
    let step: Int
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons

    var body: some View {
        if addons.isEnabled(.station3D), app.plannedStationViews.offers(step: step) {
            Button { if let r = app.stationViews.request(forStep: step) { app.open(.station3DWalk(r)) } } label: {
                Label(
                    "3D view",
                    systemImage: "cube.transparent"
                )
            }
            .buttonStyle(.chip())
            .padding(.vertical, 3)
            .accessibilityLabel("Show this walk in 3D, inside the station")
        }
    }
}

/// "3D view" of a stop, or of one of its platforms: among the large buttons of a departure board, or round at the foot of a place's card.
struct StationCardAction: View {
    /// The stop's UIC number or the engine's station id.
    let stationID: String
    let name: String
    var platform = ""
    var coordinate: CLLocationCoordinate2D?
    var isRound = false
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons

    var body: some View {
        if addons.isEnabled(.station3D), let v = view(app.plannedStationViews) {
            if isRound {
                RoundGlassButton("cube.transparent", label: "3D view") { open(v) }.accessibilityLabel(v.title)
            } else {
                CardAction("3D view", symbol: "cube.transparent") { open(v) }.accessibilityLabel(v.title)
            }
        }
    }
    private func open(_ v: JourneyStations.PlatformView) {
        app.open(.station3DWalk((view(app.stationViews) ?? v).request))
    }
    private func view(_ s: JourneyStations) -> JourneyStations.PlatformView? {
        s.platform(uic: stationID, name: name, ref: platform, at: coordinate, whole: platform.isEmpty)
    }
}

/// Reads the stations of the chosen journey ahead, so that their views open at once, keeps the list of stations new, and lets
/// go of stations when memory is short (`StationMemory`).
private struct StationsAhead: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
            .task {
                await Station3DCatalog.warm()
                await Station3DCatalog.refresh()
            }
            .onChange(of: app.station3D?.stationID, initial: true) { StationMemory.shared.shown = $1 }
            .task(id: app.journeys.selected?.id) {
                // (also without the add-on: the map shows their levels)
                guard app.journeys.selected != nil else { return }
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                let boarded = (app.journeys.timeline?.rides ?? []).flatMap { [$0.from.uic, $0.to.uic] }
                    .compactMap { StationLevels.key(uic: $0) }
                for key in app.plannedStationViews.keys.union(boarded) { await Station3DLoader.shared.preload(key) }
            }
    }
}
extension View {
    func stationsAhead(_ app: AppModel) -> some View {
        modifier(StationsAhead(app: app))
    }
}
