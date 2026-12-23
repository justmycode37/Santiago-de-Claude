import CoreLocation
import SwiftUI

// Where the 3D stations are entered from: a step of a journey, a platform or a stop, and what is read ahead for them
// (src/extensions/station-3d/index.ts).

extension Addons {
    /// Whether to offer the 3D view of a station (a UIC number, an engine station id or a name): the 3D stations add-on is
    /// on, and the station has a model or a layout.
    func offersStation3D(_ stationID: String) -> Bool { isEnabled(.station3D) && Station3DCatalog.viewKey(for: stationID) != nil }
}

extension AppModel {
    /// The station views of the journey that is chosen.
    var stationViews: JourneyStations {
        JourneyStations(journeys.timeline, user: location.location?.coordinate, startIsChosen: from != nil, destination: (journeys.plannedTo ?? to)?.coordinate)
    }

    /// "Done" on the last step: the view closes, and the journey goes on to its next step.
    func station3DDone(_ r: Station3DRequest) {
        station3D = nil
        guard let i = r.step, let t = journeys.timeline, let j = journeys.selected, let part = JourneyStations.part(ofStep: i + 1, in: t) else { return }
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
        if addons.isEnabled(.station3D), let r = app.stationViews.request(forStep: step) {
            Button { app.open(.station3DWalk(r)) } label: { Label("3D view", systemImage: "cube.transparent") }
                .buttonStyle(.chip())
                .padding(.vertical, 3)
                .accessibilityLabel("Show this walk in 3D, inside the station")
        }
    }
}

/// "3D view", "3D route" or "3D station layout" of a stop, or of one of its platforms.
struct StationPlaceButton<Style: PrimitiveButtonStyle>: View {
    /// The stop's UIC number or the engine's station id.
    let stationID: String
    let name: String
    var platform = ""
    var coordinate: CLLocationCoordinate2D?
    var level: Double?
    let style: Style
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons

    var body: some View {
        if addons.isEnabled(.station3D),
           let v = app.stationViews.platform(uic: stationID, name: name, ref: platform, at: coordinate, level: level, whole: platform.isEmpty) {
            Button { app.open(.station3DWalk(v.request)) } label: { Label(v.title, systemImage: "cube.transparent") }.buttonStyle(style)
        }
    }
}

/// The same among the large buttons of a stop's card.
struct StationCardAction: View {
    let stationID: String
    let name: String
    var platform = ""
    var coordinate: CLLocationCoordinate2D?
    /// A round button without a word, for the row at the foot of a place's card.
    var isRound = false
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons

    var body: some View {
        if addons.isEnabled(.station3D),
           let v = app.stationViews.platform(uic: stationID, name: name, ref: platform, at: coordinate, level: nil, whole: platform.isEmpty) {
            if isRound { RoundGlassButton("cube.transparent", label: "3D view") { app.open(.station3DWalk(v.request)) } }
            else { CardAction("3D view", symbol: "cube.transparent") { app.open(.station3DWalk(v.request)) }.accessibilityLabel(v.title) }
        }
    }
}

/// Reads the stations of the chosen journey ahead, so that their views open at once, and keeps the list of stations new.
private struct StationsAhead: ViewModifier {
    let app: AppModel
    @Environment(Addons.self) private var addons

    func body(content: Content) -> some View {
        content
            .task { await Station3DCatalog.refresh() }
            .task(id: app.journeys.selected?.id) {
                guard addons.isEnabled(.station3D), app.journeys.selected != nil else { return }
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                for key in app.stationViews.keys { await Station3DLoader.shared.preload(key) }
            }
    }
}
extension View {
    func stationsAhead(_ app: AppModel) -> some View { modifier(StationsAhead(app: app)) }
}
