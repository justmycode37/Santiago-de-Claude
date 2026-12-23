import MapKit
import SwiftUI

/// The buttons over the map, as on Apple Maps: how it looks, where you are, 3D, the AR camera; the compass while it is turned.
struct MapControls: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var asksForLocation = false
    /// Locate was tapped before the app may know where you are: followed as soon as it may.
    @State private var wantsToFollow = false

    private var map: MapModel { app.map }

    var body: some View {
        // (one piece of glass in two parts: both take the same light from the map)
        GlassEffectContainer(spacing: 0) {
            VStack(spacing: 10) {
                MapButtonStack {
                    styleMenu
                    MapButton(locateSymbol, label: locateLabel, isOn: map.follow != .none || tracking.camera.state == .on, action: locate)
                        .sensoryFeedback(.selection, trigger: map.follow)
                }
                MapButtonStack {
                    MapButton(map.is3D ? "view.2d" : "view.3d", label: map.is3D ? "Look straight down" : "Look across in 3D") { map.toggle3D() }
                    if addons.isEnabled(.ar) {
                        MapButton("camera.viewfinder", label: "AR camera") { app.arContext = nil; app.showAR = true }
                    }
                }
                MapCompass(map: map).frame(width: 48, height: 48)
            }
        }
        .onChange(of: app.location.isAuthorized) { _, may in
            if may, wantsToFollow { map.follow = .location }
            wantsToFollow = false
        }
        .alert(Text("Location is off"), isPresented: $asksForLocation) {
            Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Allow it in Settings to see where you are and plan from there.")
        }
    }

    private var styleMenu: some View {
        Menu {
            Picker("Map", selection: Binding { map.style } set: { map.style = $0 }) {
                Label("Map", systemImage: "map").tag(MapStyleChoice.standard)
                Label("Satellite", systemImage: "globe.europe.africa").tag(MapStyleChoice.satellite)
            }
        } label: {
            Image(systemName: map.style == .standard ? "map.fill" : "globe.europe.africa.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Map style")
        .accessibilityValue(map.style == .standard ? Text("Map") : Text("Satellite"))
    }

    private var locateSymbol: String {
        if tracking.isTracking { return tracking.camera.state == .on ? "location.north.line.fill" : "location" }
        switch map.follow {
        case .none: return "location"
        case .location: return "location.fill"
        case .heading: return "location.north.line.fill"
        }
    }

    private var locateLabel: LocalizedStringKey {
        if tracking.isTracking { return "Back to where you are" }
        switch map.follow {
        case .none: return "Show where I am"
        case .location: return "Turn the map the way I face"
        case .heading: return "North up"
        }
    }

    private func locate() {
        switch app.location.authorization {
        case .notDetermined: wantsToFollow = true; app.location.start()
        case .denied, .restricted: asksForLocation = true
        default:
            app.location.start()
            if tracking.isTracking { return tracking.camera.start() }
            map.cycleFollow()
        }
    }
}

/// MapKit's compass: there while the map is turned, a tap puts north up again.
private struct MapCompass: UIViewRepresentable {
    let map: MapModel

    func makeUIView(context: Context) -> MKCompassButton {
        let b = MKCompassButton(mapView: map.hostView().view)
        b.compassVisibility = .adaptive
        return b
    }

    func updateUIView(_ view: MKCompassButton, context: Context) {}
}
