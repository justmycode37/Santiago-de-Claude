import SwiftUI

/// A station in 3D over the whole screen (docs/station3d.md): the scene, the floors and the camera's buttons on glass over
/// it, and a card with the way, the trains and the steps, pulled up as the map's sheet is.
struct Station3DScreen: View {
    let request: Station3DRequest
    /// The last step is done: the journey goes on.
    var onDone: () -> Void = {}
    let close: () -> Void

    @Environment(LocationService.self) private var location
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var still
    @ScaledMetric(relativeTo: .caption) private var textScale: CGFloat = 1
    @State private var store: Station3DStore
    @State private var attempt = 0
    @State private var rest: Station3DRest = .saved
    @State private var before: Station3DRest?
    @State private var cardHeight: CGFloat = 0
    /// The card at its lowest.
    @State private var cardLow: CGFloat = 0
    @State private var headHeight: CGFloat = 0
    @State private var size = CGSize.zero
    @State private var topInset: CGFloat = 0

    init(
        request: Station3DRequest,
        settings: SettingsStore,
        onDone: @escaping () -> Void = {},
        close: @escaping () -> Void
    ) {
        self.request = request; self.onDone = onDone; self.close = close
        _store = State(initialValue: Station3DStore(request, settings: settings))
    }

    private var isReady: Bool { store.phase == .ready }
    private var covered: CGFloat { isReady ? Station3DRest.covered(by: cardHeight, low: cardLow, of: size.height) : 0 }

    var body: some View {
        ZStack {
            // (as the engine has the sky, engine/rust/crates/map/src/viewer/look.rs)
            Color(white: (scheme == .dark ? 0x15 : 0xF6) / 255).ignoresSafeArea()
            if let scene = store.scene {
                // (there before it is ready: the engine makes the station once it has a layer to draw on)
                StationSceneView(
                    scene: scene,
                    covered: UIEdgeInsets(
                        top: topInset + headHeight,
                        left: direction == .rightToLeft ? 64 : 0,
                        bottom: covered,
                        right: direction == .rightToLeft ? 0 : 64
                    ),
                    rests: isReady && rest == .large
                )
                .ignoresSafeArea()
                .accessibilityHidden(true)
                .opacity(isReady ? 1 : 0)
            }
            middle
            Station3DControls(store: store, covered: covered, headHeight: $headHeight, close: close)
                .opacity(rest == .large && isReady ? 0 : 1)
        }
        .animation(still ? nil : .easeOut(duration: 0.3), value: isReady)
        .onGeometryChange(for: [CGFloat].self) { [
            $0.size.width,
            $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom,
            $0.safeAreaInsets.top
        ] } action: {
            size = CGSize(width: $0[0], height: $0[1]); topInset = $0[2]
        }
        .sheet(isPresented: .constant(isReady)) {
            Station3DCard(store: store, rest: $rest, height: $cardHeight, lowest: $cardLow, screen: size.height) {
                if store.finish() { onDone() }
            }
        }
        .task(id: attempt) {
            await store.open(isDark: scheme == .dark, textScale: min(textScale, 1.7))
            #if DEBUG
                if isReady { await StationScenes.start(store) { rest = $0 } }
            #endif
            if isReady { await store.trackUser(location) }
        }
        .onChange(of: scheme) { _, s in store.set(dark: s == .dark) }
        .onChange(of: store.isBusy) { _, busy in
            // (the card makes room for the play-through, and comes back after it)
            if busy, rest != .low { before = rest; rest = .low } else if !busy,
                                                                         let b = before { before = nil; rest = b }
        }
        .onChange(of: rest) { _, r in if !store.isBusy { r.save() } }
        .onChange(of: location.location, initial: true) { _, l in
            if let l, -l.timestamp.timeIntervalSinceNow < 60 { IndoorNavigator.shared.feed(l) }
        }
        .onChange(of: location.heading) { _, h in if let h { IndoorNavigator.shared.feed(
            heading: h,
            accuracy: location.headingAccuracy
        ) } }
        .onDisappear { store.close() }
        .haptic(.failure, trigger: store.phase, always: true) { if case .failed = $1 { true } else { false } }
        .statusBarHidden(false)
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var middle: some View {
        switch store.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text("Loading the station…").font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case .failed(let why, let again):
            SheetNote(
                "The 3D view could not be shown",
                detail: Text(why),
                symbol: again ? "wifi.exclamationmark" : "cube.transparent"
            ) {
                HStack {
                    if again {
                        Button("Try again") { attempt += 1 }.buttonStyle(.feltBorderedProminent)
                            .foregroundStyle(Palette.onAccent)
                    }
                    Button("Close", action: close).buttonStyle(.feltBordered)
                }
                .controlSize(.large)
            }
        case .ready: EmptyView()
        }
    }
}

/// The heights the card rests at: the way and its buttons, about half the screen, all of it.
enum Station3DRest: String {
    case low, half, large

    /// What the card takes from the scene and its buttons: half the screen at most, but never less than it needs at its lowest (large text).
    static func covered(by height: CGFloat, low: CGFloat, of screen: CGFloat) -> CGFloat {
        min(
            height,
            max(screen * 0.5, min(low, screen * 0.8))
        )
    }

    private static let key = "santiago.station3d.card"
    static var saved: Station3DRest { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .low }
    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
    }

    func detent(low: CGFloat)
        -> PresentationDetent
    {
        switch self { case .low: .height(low); case .half: .half; case .large: .large }
    }
}
