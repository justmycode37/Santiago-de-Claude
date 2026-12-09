import MapKit
import SwiftUI

/// The map under everything. Each feature draws its own layer (Map/Layers/): search pins, the journey, the live
/// vehicles, events and places. A layer is MapContent; a feature fills its own file.
struct MapScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var live
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        @Bindable var app = app
        Map(position: $app.camera) {
            UserAnnotation()
            PlacesMapLayer()
            SearchPinsLayer(store: search)
            JourneyMapLayer(app: app)
            TrackingMapLayer(tracking: tracking)
            LiveVehiclesLayer(app: app, store: live)
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapPitchToggle()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            app.visibleRegion = context.region
            live.mapHeading = context.camera.heading
        }
        .searchGestures()
        .overlay(alignment: .topTrailing) {
            MapButtons()
                .padding(.trailing, 8)
                .padding(.top, 120)
        }
    }
}

/// The round buttons over the map: settings and the AR camera.
struct MapButtons: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons

    var body: some View {
        VStack(spacing: 10) {
            button("gearshape.fill", label: "Settings") { app.showSettings = true }
            if addons.isEnabled(.ar) {
                button("camera.viewfinder", label: "AR camera") { app.arContext = nil; app.showAR = true }
            }
        }
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .foregroundStyle(Palette.accentInk)
        }
        .accessibilityLabel(label)
    }
}
