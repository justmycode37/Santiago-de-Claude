import SwiftUI

/// The round buttons at the end of the map's top edge: where you are, the layers, and the compass while the map is turned.
struct MapControls: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            VStack(spacing: 10) {
                LocateButton()
                RoundGlassButton("square.3.layers.3d", label: "Map layers") { app.showMapLayers = true }
                MapCompass(map: app.map).frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
            }
        }
    }
}

/// Where you are: the map goes there and follows you, once more turns it the way you face. From Now it opens the map there.
struct LocateButton: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var asksForLocation = false
    /// Tapped before the app may know where you are: followed as soon as it may.
    @State private var wantsToFollow = false

    private var map: MapModel { app.map }
    private var isOnMap: Bool { app.page == .map }

    var body: some View {
        RoundGlassButton(isOnMap ? symbol : "location", label: isOnMap ? label : "Show where I am", isOn: isOnMap && (map.follow != .none || tracking.camera.state == .on), action: locate)
            .onChange(of: app.location.isAuthorized) { _, may in
                if may, wantsToFollow { map.arrivalIsFelt = true; app.page = .map; map.follow = .location }
                wantsToFollow = false
            }
            .alert(Text("Location is off"), isPresented: $asksForLocation) {
                Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                Button("Not now", role: .cancel) {}
            } message: {
                Text("Allow it in Settings to see where you are and plan from there.")
            }
    }

    private var symbol: String {
        if tracking.isTracking { return tracking.camera.state == .on ? "location.north.line.fill" : "location" }
        switch map.follow {
        case .none: return "location"
        case .location: return "location.fill"
        case .heading: return "location.north.line.fill"
        }
    }

    private var label: LocalizedStringKey {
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
        case .denied, .restricted:
            Haptics.play(.warning)
            asksForLocation = true
        default:
            Haptics.play(.select)
            app.location.start()
            // (under way the map goes with the trip)
            if tracking.isTracking {
                app.page = .map
                return tracking.camera.start()
            }
            if !isOnMap || map.follow == .none { map.arrivalIsFelt = true }
            if isOnMap { map.cycleFollow() } else { app.page = .map; map.follow = .location }
        }
    }
}

/// There while the map is turned; a tap puts north up again.
private struct MapCompass: View {
    let map: MapModel
    /// Degrees from north, while the map moves too.
    @State private var heading = 0.0
    @State private var ears = Ears()
    @Environment(\.accessibilityReduceMotion) private var still

    private final class Ears {}
    private var isTurned: Bool { min(heading, 360 - heading) > 1 }

    var body: some View {
        ZStack {
            if isTurned {
                // (only the needle turns: glass that turns is drawn as large as the square round it)
                Button { Haptics.play(.select); map.setCamera(heading: 0) } label: {
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.primary)
                        .rotationEffect(.degrees(-heading))
                        .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.feltPlain)
                .accessibilityLabel("North up")
                .transition(still ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: isTurned)
        .onAppear {
            heading = map.heading
            map.onCameraMove(ears) { if abs($0.heading - heading) > 0.2 { heading = $0.heading } }
        }
    }
}
