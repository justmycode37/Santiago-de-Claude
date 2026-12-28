import AVFoundation
import PhotosUI
import SwiftUI

/// The AR camera, full screen over the map. With a journey (`AppModel.arContext`) it goes with the traveller through the whole trip: the stop
/// and the vehicle of the next ride, where to get off, the last walk to the door. Without one it is Scan: which stop this is, which side of
/// the road, and what leaves from it.
struct ARScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @State private var store: ARGuidanceStore?
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if access == .denied || access == .restricted {
                CameraAccessPage(restricted: access == .restricted) { dismiss() }
            } else if let store {
                ARLiveView(store: store) { dismiss() } openStop: { open($0, edge: $1) }
            } else {
                // iOS asks over this
                VStack {
                    HStack(alignment: .top, spacing: 10) {
                        GlassRound("xmark", label: "Close AR camera") { dismiss() }
                        StatusPill(title: "Starting the camera…", detail: Text("Allow camera access if you are asked."))
                            .frame(maxWidth: .infinity)
                        Color.clear.frame(width: 48, height: 48)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
        }
        // light text on dark glass, whatever the phone's appearance: the picture behind can be anything
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await start() }
        .onChange(of: scenePhase) { _, p in
            // (allowed in Settings meanwhile, or no longer)
            if p == .active,
               !isScene { access = AVCaptureDevice.authorizationStatus(for: .video); Task { await start() } }
            if p == .background { store?.stop() }
            else if p == .active { if access == .authorized { store?.start() } else { store?.stop() } }
        }
        .onDisappear { store?.stop() }
    }

    /// A picture plays the camera's part (`ARScenes`): no permission counts.
    private var isScene: Bool {
        #if DEBUG
            ARScenes.current != nil
        #else
            false
        #endif
    }

    private func start() async {
        #if DEBUG
            if let scene = ARScenes.current {
                if scene.denied { access = .denied; return }
                access = .authorized
            }
        #endif
        if access == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
        guard access == .authorized, store == nil else { return }
        let s = ARGuidanceStore(context: app.arContext, location: app.location, kante: app.kante)
        s.developer = app.settings.settings.devOptions
        if let context = app.arContext {
            s.tracked = { [tracking] in trip(context, tracking, waiting: $0) }
        } else if tracking.isTracking, let id = tracking.journeyID, let journey = app.journeys.journey(id: id) {
            // Scan on the way: it says where the next ride leaves from
            let context = ARGuidanceContext(journey: journey.api)
            s.nextRide = { [tracking, location = app.location] in
                let phase = trip(context, tracking, waiting: nil)?.phase
                    ?? ARPhase.of(
                        context,
                        now: AppClock.now,
                        location: location.location,
                        offset: AppClock.shared.offset
                    )
                if case .board(let i) = phase, context.rides.indices.contains(i) { return context.rides[i] }
                return nil
            }
        }
        #if DEBUG
            s.sceneBoard = ARScenes.current?.board
            s.sceneCompassError = ARScenes.current == nil ? nil : 10
            if UserDefaults.standard
                .bool(forKey: "ar.diagnostics") { s.developer = true } // dev.sh shot … -- -ar.diagnostics YES
        #endif
        s.start()
        store = s
    }

    /// What the live tracking says of this journey; nothing when it follows another one.
    private func trip(_ context: ARGuidanceContext, _ tracking: TrackingStore, waiting: Int?) -> TrackedTrip? {
        tracking.follower.flatMap {
            TrackedTrip(
                context,
                following: tracking.journeyID,
                plan: TrackedPlan($0),
                track: $0.track,
                place: tracking.place,
                now: tracking.now,
                waiting: waiting
            )
        }
    }

    /// "Show on map": the camera goes, the stop's departures come.
    private func open(_ stop: PlatformStop, edge: Int?) {
        let edge = edge.flatMap { stop.edges.indices.contains($0) ? stop.edges[$0] : nil }
        dismiss()
        app.map.show((edge ?? stop.edges[0]).coordinate, zoom: max(app.map.zoom, 18))
        app.open(.departures(stop.place(edge: edge)))
    }
}

/// The page when the camera was not allowed: what it is for and the way to allow it.
private struct CameraAccessPage: View {
    let restricted: Bool
    let close: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "camera")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)
                    .accessibilityHidden(true)
                Text("Camera access is off").font(.title.bold()).wholeText().accessibilityAddTraits(.isHeader)
                Text(restricted ? "This iPhone does not allow apps to use the camera (Screen Time or its management)."
                    :
                    "Santiago reads stop signs and the displays of buses, trams and trains to show you your stop, your vehicle and the way. The pictures stay on your iPhone.")
                    .foregroundStyle(.secondary)
                    .wholeText()
                if !restricted {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: { Text("Open Settings").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4) }
                        .mainButton()
                        .padding(.top, 16)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 32)
            .padding(.vertical, 60) // (the ✕)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .topLeading) { GlassRound("xmark", label: "Close AR camera", action: close).padding(
            .horizontal,
            16
        ).padding(.top, 8) }
    }
}

/// The camera with what the store has to say on top.
struct ARLiveView: View {
    let store: ARGuidanceStore
    let close: () -> Void
    let openStop: (PlatformStop, Int?) -> Void

    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var torch = false
    @State private var picked: PhotosPickerItem?
    /// Where the card at the bottom begins, from the top of the screen.
    @State private var cardTop: Double?
    /// The plain camera, without ARKit.
    @State private var plain = !ARCameraView.isSupported
    /// Another one starts the camera afresh.
    @State private var attempt = 0
    #if DEBUG
        @State private var capture: URL?
    #endif

    var body: some View {
        ZStack {
            pictures.onPicture().ignoresSafeArea()
            GeometryReader { geo in
                // (laid out upright for whoever holds the phone, then turned with it: outlines on what they mark, words and arrows upright)
                let size = store.up.upright(geo.size)
                marks(
                    ScreenFit(picture: store.pictureSize, screen: size),
                    in: size,
                    card: cardTop.map { max(0, geo.size.height - $0) } ?? 0
                )
                .frame(width: size.width, height: size.height)
                .rotationEffect(.degrees(store.up.degrees))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .onChange(of: geo.size, initial: true) { _, s in store.screen = s }
            }
            .onPicture()
            .ignoresSafeArea()
            VStack(spacing: 12) {
                top
                if store.diagnostics != nil { developer }
                Spacer(minLength: 0)
                if let n = store
                    .notice { NoticePill(text: n).transition(.opacity.combined(with: .move(edge: .bottom))) }
                Group {
                    if store.isScan { ScanCard(sheet: store.sheet, retry: store.retryDepartures, open: show) }
                    else { guidance }
                }
                .frame(maxWidth: 520)
                .onGeometryChange(for: Double.self) { $0.frame(in: .global).minY } action: { cardTop = $0 }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .animation(still ? nil : .snappy, value: store.notice)
        }
        .haptic(.success, trigger: store.found, always: true)
        .haptic(.success, trigger: store.recognisedStops, always: true)
        .haptic(.select, trigger: store.tapped) { $1 != nil }
        .onChange(of: store.phase) { _, _ in
            guard !store.title.isEmpty else { return }
            AccessibilityNotification
                .Announcement([store.title, store.subtitle].filter { !$0.isEmpty }.joined(separator: ". ")).post()
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let picture = await PickedPhoto.open(data)
                {
                    torch = false
                    store.use(CIImage(cgImage: picture))
                }
                picked = nil
            }
        }
        .accessibilityAction(.escape, close)
    }

    // MARK: The picture

    private var events: CameraEvents {
        CameraEvents(
            onFrame: { [store] in store.offer($0) },
            onState: { [store] in if store.camera != $0 { store.camera = $0 } },
            onNoTracking: { plain = true },
            onTorchOff: { torch = false }
        )
    }

    @ViewBuilder private var pictures: some View {
        ZStack {
            #if DEBUG
                if let scene = ARScenes
                    .current { StillCameraView(scene: scene, events: events).onAppear { plain = true } } else { camera }
            #else
                camera
            #endif
            if let photo = store.photo {
                Color.black
                PhotoView(picture: photo.picture)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { p in
            if store.photo == nil,
               store.camera == .failed || store.camera == .busy { store.camera = .starting; attempt += 1 }
            else { store.tap(p) }
        }
        .accessibilityElement()
        .accessibilityLabel(store.isScan ? "Camera" : "AR camera")
        .accessibilityHint(store.isScan ? "Reads the stop signs you point it at." : "")
    }

    @ViewBuilder private var camera: some View {
        let runs = CameraState.runs(behindPhoto: store.photo != nil, scenePhase)
        if plain { PlainCameraView(runs: runs, torch: torch, events: events).id(attempt) }
        else { ARCameraView(
            runs: runs,
            arrowBearing: found || !store.arrowOnGround ? nil : store.arrowBearing,
            northAgain: store.northAgain,
            torch: torch,
            events: events
        ).id(attempt) }
    }

    // MARK: On the picture

    @ViewBuilder private func marks(_ fit: ScreenFit?, in size: CGSize, card: Double) -> some View {
        ZStack {
            if let fit {
                if let s = store.sign, store.vehicles.isEmpty || !typeSize.isAccessibilitySize { SignOutline(
                    mark: s,
                    frame: fit.rect(s.box),
                    screen: size,
                    up: store.up,
                    card: card,
                    dims: store.isScan
                ).offset(offset(store.signShift, fit)) }
                ForEach(store.vehicles) { v in
                    VehicleOutline(mark: v, frame: fit.rect(v.box), screen: size, up: store.up, card: card)
                        .animation(still ? nil : .smooth(duration: 0.3), value: v)
                        .transition(.opacity)
                }
                .offset(offset(store.vehicleShift, fit))
                if let t = store.tapped {
                    TapRing().position(fit.rect(TextBox(t.x, t.y, 0, 0)).origin)
                }
            }
            ForEach(store.tags) { TagView(tag: $0, width: min(size.width, size.height) * 0.8).position(
                x: $0.x * size.width,
                y: $0.y * size.height
            ).transition(.opacity) }
            if plain || !store.arrowOnGround, store.vehicles.isEmpty,
               let turn = store.turn
            { TurnArrow(turn: turn).position(
                x: size.width / 2,
                y: size.height * 0.27
            ) }
        }
        .animation(still ? nil : .smooth(duration: 0.25), value: store.vehicles.map(\.id))
        .animation(still ? nil : .smooth(duration: 0.25), value: store.tags.map(\.id))
        .allowsHitTesting(false)
        // (they move all the time; what matters of them is announced, and the card says it)
        .accessibilityHidden(true)
    }

    private func offset(_ s: CGSize, _ fit: ScreenFit) -> CGSize {
        CGSize(
            width: s.width * fit.picture.width * fit.scale,
            height: s.height * fit.picture.height * fit.scale
        )
    }

    // MARK: The top

    private var top: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                GlassRound("xmark", label: store.isScan ? "Close scan" : "Close AR camera", action: close)
                ZStack {
                    Color.clear.frame(height: 48)
                    if let s = store.status { StatusPill(title: s.title, detail: s.detail) }
                }
                .frame(maxWidth: .infinity)
                if store.isScan {
                    if store
                        .photo != nil { GlassRound("camera.fill", label: "Use the camera again") { store.use(nil) } }
                    else {
                        PhotosPicker(selection: $picked, matching: .images) { GlassRound.face("photo", on: false) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Use a photo instead")
                    }
                }
                if store.photo == nil, TorchLight.exists {
                    GlassRound(torch ? "flashlight.on.fill" : "flashlight.off.fill", label: "Torch", on: torch) {
                        Haptics.play(.toggle(!torch)); torch.toggle()
                    }
                }
            }
        }
        .animation(still ? nil : .snappy, value: store.photo == nil)
    }

    private var developer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: store.diagnostics ?? "").font(.caption2.monospaced())
            #if DEBUG
                if !store.isScan {
                    if let capture { ShareLink(item: capture) { Text("Share the last 10 s") } }
                    else { Button("Save last 10 s") { capture = store.capture() } }
                }
            #endif
        }
        .buttonStyle(.bordered) // (a `ShareLink` is among them)
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassEffect(.overPicture, in: .rect(cornerRadius: 18))
    }

    private var guidance: some View {
        GuidanceCard(
            phase: store.phase,
            title: store.title,
            subtitle: store.subtitle,
            turn: store.turn,
            up: store.up,
            mine: found
        )
    }

    /// The traveller's own vehicle is on the picture: the way is not needed any more.
    private var found: Bool { store.vehicles.contains { $0.kind == .green } }

    private func show(_ uic: Int, _ edge: Int?) {
        Task {
            guard let stop = await PlatformStore.shared.pack()?.stop(uic: uic) else { return }
            openStop(stop, edge)
        }
    }
}

/// A photo from the library, made no larger than the readers and the screen can use: 48 megapixels would take 190 MB drawn whole.
enum PickedPhoto {
    nonisolated static let longSide = 3000

    @concurrent nonisolated static func open(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
             kCGImageSourceShouldCacheImmediately: true,
             kCGImageSourceThumbnailMaxPixelSize: longSide] as CFDictionary
        )
    }
}

/// A photo in place of the camera, filling the screen as the camera does.
private struct PhotoView: View {
    let picture: CIImage
    @Environment(\.displayScale) private var pixels
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geo in
            Group { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().frame(
                width: geo.size.width,
                height: geo.size.height
            ).clipped() } }
                .task(id: ObjectIdentifier(picture)) { image = await Self.draw(
                    picture,
                    covering: CGSize(width: geo.size.width * pixels, height: geo.size.height * pixels)
                ) }
        }
    }

    /// At the screen's pixels, not the photo's.
    @concurrent nonisolated private static func draw(_ p: CIImage, covering s: CGSize) async -> CGImage? {
        let k = min(1, max(s.width / p.extent.width, s.height / p.extent.height))
        let small = p.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
        return CIContext().createCGImage(small, from: small.extent.integral)
    }
}
