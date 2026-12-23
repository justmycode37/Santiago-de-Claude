import SwiftUI

/// The round buttons over the map, Santiago's own (index.html `#menu`, src/app/overlays.ts): ••• fans out into what is not
/// needed all the time, and below it where you are, and the compass while the map is turned.
struct MapControls: View {
    @Environment(AppModel.self) private var app
    @Environment(Addons.self) private var addons
    @Environment(TrackingStore.self) private var tracking
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var glass
    @State private var asksForLocation = false
    /// Locate was tapped before the app may know where you are: followed as soon as it may.
    @State private var wantsToFollow = false
    /// The fan's "Views" shows its choice.
    @State private var picksView = false

    private var map: MapModel { app.map }
    private var isOpen: Bool { app.menuOpen }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: 10) {
                RoundGlassButton(isOpen ? "xmark" : "ellipsis", label: isOpen ? "Close" : "More") { set(open: !isOpen) }
                    .glassEffectID("more", in: glass)
                if isOpen { fan } else {
                    RoundGlassButton(locateSymbol, label: locateLabel, isOn: map.follow != .none || tracking.camera.state == .on, action: locate)
                        .glassEffectID("locate", in: glass)
                        .sensoryFeedback(.selection, trigger: map.follow)
                    if MapModel.has3D {
                        RoundGlassButton(map.is3D ? "view.2d" : "view.3d", label: map.is3D ? "Look straight down" : "Look across in 3D") { map.toggle3D() }
                            .glassEffectID("3d", in: glass)
                            .sensoryFeedback(.selection, trigger: map.is3D)
                    }
                    MapCompass(map: map).frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                }
            }
        }
        .onChange(of: app.location.isAuthorized) { _, may in
            if may, wantsToFollow { map.follow = .location }
            wantsToFollow = false
        }
        .onChange(of: app.path) { _, _ in if isOpen { set(open: false) } }
        .onChange(of: app.menuOpen) { _, open in if !open { picksView = false } }
        .alert(Text("Location is off"), isPresented: $asksForLocation) {
            Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Allow it in Settings to see where you are and plan from there.")
        }
    }

    // MARK: The fan

    @ViewBuilder private var fan: some View {
        if addons.isEnabled(.events) || addons.isEnabled(.places) {
            FanButton("mappin.and.ellipse", "Events and places", isOn: app.overlaysOn, id: "places", in: glass) { app.overlaysOn.toggle() }
                .accessibilityAddTraits(app.overlaysOn ? .isSelected : [])
                .sensoryFeedback(.selection, trigger: app.overlaysOn)
        }
        if let here = outdoors.mapHere { // (of the slopes you are on)
            FanButton("map", "Piste map", id: "piste", in: glass) { set(open: false); outdoors.open(here.map, of: here.area, openURL) }
                .accessibilityHint(here.map.isPicture ? Text(verbatim: "") : Text("Opens in the browser"))
        }
        if addons.isEnabled(.ar) {
            FanButton("camera.viewfinder", "AR camera", id: "ar", in: glass) { set(open: false); app.arContext = nil; app.showAR = true }
        }
        FanButton("puzzlepiece.extension", "Add-ons", id: "addons", in: glass) { set(open: false); app.openSettings(at: .addons) }
        FanButton("gearshape", "Settings", id: "settings", in: glass) { set(open: false); app.openSettings() }
        HStack(spacing: 10) {
            if picksView { views } else {
                Button { withAnimation(motion) { picksView = true } } label: { FanLabel("Views") }
                    .buttonStyle(PressFade())
                    .accessibilityHidden(true)
                    .glassEffectID("views-label", in: glass)
            }
            RoundGlassButton("square.3.layers.3d", label: "Views", isOn: picksView) { withAnimation(motion) { picksView.toggle() } }
                .glassEffectID("views", in: glass)
        }
    }

    /// How the map looks: Normal, Satellite, and from the side.
    private var views: some View {
        HStack(spacing: 0) {
            choice("Normal", isOn: map.style == .standard) { map.style = .standard }
            choice("Satellite", isOn: map.style == .satellite) { map.style = .satellite }
            if !MapModel.has3D {
                choice("3D", isOn: map.is3D) { map.toggle3D() }
                    .accessibilityLabel(map.is3D ? "Look straight down" : "Look across in 3D")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID("views-label", in: glass)
    }

    private func choice(_ title: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(isOn ? Palette.accentInk : .primary)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var motion: Animation { still ? .easeOut(duration: 0.15) : .bouncy(duration: 0.35, extraBounce: 0.05) }

    private func set(open: Bool) {
        withAnimation(motion) { app.menuOpen = open }
    }

    // MARK: Where you are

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

/// One line of the fan: its word on a small piece of glass, and its round button.
private struct FanButton: View {
    let symbol: String
    let title: LocalizedStringKey
    var isOn = false
    let id: String
    let space: Namespace.ID
    let action: () -> Void

    init(_ symbol: String, _ title: LocalizedStringKey, isOn: Bool = false, id: String, in space: Namespace.ID, action: @escaping () -> Void) {
        (self.symbol, self.title, self.isOn, self.id, self.space, self.action) = (symbol, title, isOn, id, space, action)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: action) { FanLabel(title) }
                .buttonStyle(PressFade())
                .accessibilityHidden(true)
                .glassEffectID(id + "-label", in: space)
            RoundGlassButton(symbol, label: title, isOn: isOn, action: action)
                .glassEffectID(id, in: space)
        }
    }
}

private struct FanLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// There while the map is turned; a tap puts north up again.
private struct MapCompass: View {
    let map: MapModel
    /// Degrees from north, while the map moves too.
    @State private var heading = 0.0
    @State private var ears = Ears()

    private final class Ears {}
    private var isTurned: Bool { min(heading, 360 - heading) > 1 }

    var body: some View {
        ZStack {
            if isTurned {
                // (only the needle turns: glass that turns is drawn as large as the square round it)
                Button { map.setCamera(heading: 0) } label: {
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 18, weight: .medium)).foregroundStyle(Color.primary)
                        .rotationEffect(.degrees(-heading))
                        .frame(width: RoundGlassButton.size, height: RoundGlassButton.size)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("North up")
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: isTurned)
        .onAppear {
            heading = map.heading
            map.onCameraMove(ears) { if abs($0.heading - heading) > 0.2 { heading = $0.heading } }
        }
    }
}
