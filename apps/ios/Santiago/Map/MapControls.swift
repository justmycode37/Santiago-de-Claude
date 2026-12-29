import SwiftUI

/// The round buttons at the end of the map's top edge: where you are, the layers, and the compass while the map is turned; under the trip's
/// card those the sheet leaves room for (`MapButtons`).
struct MapControls: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var isTurned = false
    /// Where they begin on the screen.
    @State private var top: CGFloat = 0
    /// Where they are across the screen.
    @State private var sides = [CGFloat](repeating: 0, count: 2)
    @Environment(\.layoutDirection) private var direction

    private var room: CGFloat? {
        guard app.sheetIsUp(search), app.screenHeight > 0, app.sheetHeight > 0 else { return nil }
        return app.screenHeight - app.sheetHeight - MapButtons.gap - top
    }
    /// How high and how wide the levels may be, all of them open.
    private func listRoom(_ shown: Int) -> CGFloat? {
        guard app.screenHeight > 0 else { return nil }
        let isUp = app.sheetIsUp(search) && app.sheetHeight > 0
        return MapButtons.listRoom(
            screen: app.screenHeight,
            covered: isUp ? app.sheetHeight : ShellSize.tabs + ShellSize.gap + app.stripHeight,
            top: top,
            shown: shown
        )
    }
    private var listWidth: CGFloat {
        MapButtons.reach(
            from: sides[0],
            to: sides[1],
            screen: app.screenWidth,
            isRightToLeft: direction == .rightToLeft
        ) - 12
    }

    var body: some View {
        let shown = MapButtons.shown(room: room, isTurned: isTurned, hasLevels: app.map.levels.station != nil),
            isOpen = app.map.levels.isListed && shown.contains(.levels)
        VStack(alignment: .trailing, spacing: MapButtons.gap) {
            ButtonColumn(shown: shown).equatable()
            // (with glass of its own: what lies in the buttons' would be drawn where the list has ended, too)
            if isOpen { LevelFan(
                room: listRoom(shown.count),
                width: listWidth
            ).transition(still ? .opacity : .opacity.combined(with: .scale(scale: 0.8, anchor: .topTrailing))) }
        }
        .frame(width: MapButtons.size, alignment: .topTrailing)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
        .onGeometryChange(for: [CGFloat].self) { let f = $0.frame(in: .global); return [f.minX, f.maxX] } action: {
            sides = $0
        }
        .background { MapTurn(map: app.map, isTurned: $isTurned) }
        .animation(.easeOut(duration: 0.2), value: shown)
        .animation(still ? .easeOut(duration: 0.15) : .bouncy(duration: 0.35, extraBounce: 0.05), value: isOpen)
        #if DEBUG
            .onChange(of: app.map.levels.station?.key, initial: true) {
                if DebugScene.showsLevels { app.map.levels.isListed = true }
            }
        #endif
    }
}

/// The buttons that are there. (Of their own: at every step of a finger that pulls the sheet it is worked out how many there is room for, and they are made
/// again only when that changes.)
private struct ButtonColumn: View, Equatable {
    let shown: [MapButtons]
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still

    nonisolated static func == (a: ButtonColumn, b: ButtonColumn) -> Bool {
        a.shown == b.shown
    }

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            VStack(alignment: .trailing, spacing: MapButtons.gap) {
                ForEach(shown, id: \.self) { b in
                    button(b).transition(still ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                }
            }
        }
    }

    @ViewBuilder private func button(_ b: MapButtons) -> some View {
        switch b {
        case .locate: LocateButton()
        case .layers: RoundGlassButton("square.3.layers.3d", label: "Map layers") { app.showMapLayers = true }
        case .compass: MapCompass(map: app.map)
        case .levels: LevelButton()
        }
    }
}

/// Says whether the map is turned away from north.
private struct MapTurn: View {
    let map: MapModel
    @Binding var isTurned: Bool
    @State private var ears = Ears()

    private final class Ears {}

    private func hear(_ heading: Double) {
        if (min(heading, 360 - heading) > 1) != isTurned { isTurned.toggle() }
    }

    var body: some View {
        Color.clear.onAppear {
            hear(map.heading)
            map.onCameraMove(ears) { hear($0.heading) }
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
        RoundGlassButton(
            isOnMap ? symbol : "location",
            label: isOnMap ? label : "Show where I am",
            isOn: isOnMap && (map.follow != .none || tracking.camera.isHere),
            action: locate
        )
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
        if tracking.isTracking { return tracking.camera.isHere ? "location.north.line.fill" : "location" }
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

/// A tap puts north up again.
private struct MapCompass: View {
    let map: MapModel
    /// Degrees from north, while the map moves too.
    @State private var heading = 0.0
    @State private var ears = Ears()

    private final class Ears {}

    var body: some View {
        // (only the needle turns: glass that turns is drawn as large as the square round it)
        Button { Haptics.play(.select); map.setCamera(heading: 0) } label: {
            Image(systemName: "location.north.fill")
                .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.primary)
                .rotationEffect(.degrees(-heading))
                .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                .contentShape(Circle())
                .contrastEdge(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel("North up")
        .onAppear {
            heading = map.heading
            map.onCameraMove(ears) { if abs($0.heading - heading) > 0.2 { heading = $0.heading } }
        }
    }
}
