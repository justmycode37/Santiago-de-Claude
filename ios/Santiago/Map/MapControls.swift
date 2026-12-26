import SwiftUI

/// The round buttons at the end of the map's top edge, as the web app has them: the menu, where you are, and north while the map is turned or tilted; under
/// the trip's card those the sheet leaves room for (`MapButtons`). While the menu is out it stands alone. They keep the app's own look over the aerial photos.
struct MapControls: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @Environment(\.ownScheme) private var ownScheme
    @State private var isTurned = false
    /// Where they begin on the screen.
    @State private var top: CGFloat = 0

    private var room: CGFloat? {
        guard app.sheetIsUp(search), app.screenHeight > 0, app.sheetHeight > 0 else { return nil }
        return app.screenHeight - app.sheetHeight - MapButtons.gap - top
    }

    var body: some View {
        let shown = app.mapMenu == .closed ? MapButtons.shown(room: room, isTurned: isTurned, goesAlong: tracking.isTracking && tracking.camera.isHere) : [.menu]
        VStack(spacing: MapButtons.gap) {
            ForEach(shown, id: \.self) { b in
                button(b).zIndex(b == .menu ? 1 : 0).transition(still ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(width: MapButtons.size, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
        .padding(.top, (RoundGlassButton.size - MapButtons.size) / 2) // (in one line with the side menu's two lines)
        .background { MapTurn(map: app.map, isTurned: $isTurned) }
        .animation(.easeOut(duration: 0.15), value: shown)
        .environment(\.colorScheme, ownScheme ?? scheme)
    }

    @ViewBuilder private func button(_ b: MapButtons) -> some View {
        switch b {
        case .menu: MapMenuButton { needs in if let room, room < needs { app.detent = .peek } }
        case .locate: LocateButton()
        case .north: NorthButton(map: app.map)
        }
    }
}

/// Says whether the map is turned away from north, or tilted.
private struct MapTurn: View {
    let map: MapModel
    @Binding var isTurned: Bool
    @State private var ears = Ears()

    private final class Ears {}

    private func hear(_ heading: Double, _ pitch: Double) { if (min(heading, 360 - heading) > 0.5 || pitch > 0.5) != isTurned { isTurned.toggle() } }

    var body: some View {
        Color.clear.onAppear {
            hear(map.heading, map.pitch)
            map.onCameraMove(ears) { hear($0.heading, $0.pitch) }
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
        button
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

    /// The web's over the map, filled while the map goes with you; on Now one of the app's own.
    @ViewBuilder private var button: some View {
        if isOnMap {
            let isOn = map.follow != .none || tracking.camera.isHere
            Button(action: locate) {
                Icon(isOn ? WebIcon.Bar.locate.solid : WebIcon.Bar.locate).foregroundStyle(isOn ? Palette.accentInk : Palette.fabInk)
            }
            .buttonStyle(FabStyle(haptic: nil)) // (`locate` is felt)
            .accessibilityLabel(label)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        } else {
            RoundGlassButton("location", label: "Show where I am", action: locate)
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

/// A tap puts north up again, and lays the map flat.
private struct NorthButton: View {
    let map: MapModel
    /// Degrees from north, while the map moves too.
    @State private var heading = 0.0
    @State private var ears = Ears()

    private final class Ears {}

    var body: some View {
        Button { map.straighten() } label: { Icon(WebIcon.Bar.north, size: 26).rotationEffect(.degrees(-heading)) }
            .buttonStyle(FabStyle())
            .accessibilityLabel("North up")
            .onAppear {
                heading = map.heading
                map.onCameraMove(ears) { if abs($0.heading - heading) > 0.2 { heading = $0.heading } }
            }
    }
}
