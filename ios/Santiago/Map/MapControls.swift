import SwiftUI

/// The round buttons under the menu: where you are, and north while the map is turned or tilted (`.locate-btn`, `.north-btn`). They go while you search,
/// while the menu is out and while the sheet is so high that it would cover them.
struct MapControls: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking
    @Environment(Outdoors.self) private var outdoors
    @State private var isTurned = false

    private var isShown: Bool {
        let detent = app.isHomeOpen(search) ? app.homeDetent : app.sheetHeight > 0 && app.panel == nil ? app.detent : .low
        return !app.searching && app.menu == .closed && !app.askingLocation && !app.isSheetHigh && detent != .full
    }

    var body: some View {
        // (under way the map goes with the trip by itself, until it is moved)
        let isGuiding = app.isGuiding(tracking), hasLocate = !isGuiding || tracking.camera.state != .on
        VStack(spacing: 10) {
            if hasLocate { LocateButton() }
            if isTurned { NorthButton(map: app.map) }
            // (while a trip is followed the column is its)
            if let here = outdoors.mapHere, !tracking.isTracking { Fab(WebIcon.Sport.map, label: "Piste map") { outdoors.show(here) } }
        }
        .frame(width: Fab.size)
        .background { MapTurn(map: app.map, isFollowing: tracking.camera.state == .on, isTurned: $isTurned) }
        .opacity(isShown ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isShown)
        .animation(WebCurve.spring.animation(0.28), value: hasLocate)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
        .padding(.trailing, 12)
        .padding(.top, app.hasBar && app.isTripOpen ? 12 : 66) // (the bottom bar has the menu: over it, beside the trip's card, there is room)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

/// Says whether the map is turned away from north or tilted, once it has come to rest so; not while it goes with a trip (`showNorth` of src/app/follow-cam.ts).
private struct MapTurn: View {
    let map: MapModel, isFollowing: Bool
    @Binding var isTurned: Bool
    @State private var ears = Ears()

    private final class Ears {}

    private static func isAway(_ heading: Double, _ pitch: Double) -> Bool { min(heading, 360 - heading) > 0.5 || pitch > 0.5 }
    private func rests() { isTurned = !isFollowing && Self.isAway(map.heading, map.pitch) }

    var body: some View {
        Color.clear
            .onAppear {
                rests()
                map.onCameraMove(ears) { if isTurned, !Self.isAway($0.heading, $0.pitch) { isTurned = false } }
            }
            .onChange(of: map.viewport.map { [$0.center.latitude, $0.center.longitude, $0.zoom, $0.heading, $0.pitch] }) { rests() }
            .onChange(of: isFollowing) { _, on in if on { isTurned = false } }
    }
}

/// Where you are: the map goes there and follows you, once more turns it the way you face.
private struct LocateButton: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var asksForLocation = false
    /// Tapped before the app may know where you are: followed as soon as it may.
    @State private var wantsToFollow = false

    private var map: MapModel { app.map }
    private var isOn: Bool { map.follow != .none || tracking.camera.isHere }

    var body: some View {
        Button(action: locate) {
            Icon(isOn ? .locateOn : WebIcon.Bar.locate, size: 22).foregroundStyle(isOn ? Palette.accentInk : Palette.icon)
        }
        .buttonStyle(FabStyle(haptic: nil))
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .onChange(of: app.location.isAuthorized) { _, may in
            if may, wantsToFollow { map.arrivalIsFelt = true; map.follow = .location }
            wantsToFollow = false
        }
        .alert(Text("Location is off"), isPresented: $asksForLocation) {
            Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Allow it in Settings to see where you are and plan from there.")
        }
    }

    private var label: LocalizedStringKey {
        if tracking.isTracking { return "Back to where you are" }
        switch map.follow {
        case .none: return "Show my location"
        case .location: return "Turn the map the way I face"
        case .heading: return "Turn the map north up"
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
            if tracking.isTracking { return tracking.camera.start() } // (under way the map goes with the trip)
            if map.follow == .none { map.arrivalIsFelt = true }
            map.cycleFollow()
        }
    }
}

/// A tap lays the map flat with north up, and it is theirs.
private struct NorthButton: View {
    let map: MapModel
    @Environment(TrackingStore.self) private var tracking
    /// Degrees from north, while the map moves too.
    @State private var heading = 0.0
    @State private var ears = Ears()

    private final class Ears {}

    var body: some View {
        Button { Haptics.play(.select); tracking.camera.pause(); map.setCamera(heading: 0, pitch: 0, duration: 0.5) } label: { Icon(WebIcon.Bar.north, size: 26).rotationEffect(.degrees(-heading)) }
            .buttonStyle(FabStyle(haptic: nil))
            .accessibilityLabel("Turn the map north up")
            .onAppear {
                heading = map.heading
                map.onCameraMove(ears) { if abs($0.heading - heading) > 0.2 { heading = $0.heading } }
            }
    }
}

private extension WebIcon {
    /// Filled while the map goes with you.
    static let locateOn: WebIcon = {
        var icon = Bar.locate
        icon.parts = icon.parts.map { var p = $0; p.kind = .both; return p }
        return icon
    }()
}
