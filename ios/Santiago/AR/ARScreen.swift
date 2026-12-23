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
            }
        }
        // light text on dark glass, whatever the phone's appearance: the picture behind can be anything
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await start() }
        .onChange(of: scenePhase) { _, p in
            // (allowed in Settings meanwhile)
            if p == .active, access != .authorized { access = AVCaptureDevice.authorizationStatus(for: .video); Task { await start() } }
            if p == .background { store?.stop() } else if p == .active { store?.start() }
        }
        .onDisappear { store?.stop() }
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
            s.tracked = { [tracking] in tracking.plan.flatMap { TrackedTrip(context, plan: $0, track: tracking.track, place: tracking.place) } }
        } else if tracking.isTracking, let id = tracking.journeyID, let journey = app.journeys.journey(id: id) {
            // Scan on the way: it says where the next ride leaves from
            let context = ARGuidanceContext(journey: journey.api)
            s.nextRide = { [tracking, location = app.location] in
                let phase = tracking.plan.flatMap { TrackedTrip(context, plan: $0, track: tracking.track, place: tracking.place)?.phase }
                    ?? ARPhase.of(context, now: Date(), location: location.location)
                if case .board(let i) = phase, context.rides.indices.contains(i) { return context.rides[i] }
                return nil
            }
        }
        #if DEBUG
        s.sceneBoard = ARScenes.current?.board
        #endif
        s.start()
        store = s
    }

    /// "Show on map": the camera goes, the stop's departures come.
    private func open(_ stop: PlatformStop, edge: Int?) {
        let at = stop.edges[edge.flatMap { stop.edges.indices.contains($0) ? $0 : nil } ?? 0].coordinate
        let uic = String(stop.uic)
        dismiss()
        app.focus(at, span: 0.002)
        app.open(.departures(AppPlace(id: "stop:\(uic)", name: stop.name, coordinate: at, kind: .stop, kanteID: Station.id(uic: uic))))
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
                Image(systemName: "camera.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Palette.navy.mix(with: .white, by: 0.75))
                    .frame(width: 84, height: 84)
                    .background(Palette.navy, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(.bottom, 10)
                    .accessibilityHidden(true)
                Text("Camera access is off").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(restricted ? "This iPhone does not allow apps to use the camera (Screen Time or its management)."
                    : "Santiago reads stop signs and the displays of buses, trams and trains to show you your stop, your vehicle and the way. The pictures stay on your iPhone.")
                    .foregroundStyle(.secondary)
                if !restricted {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: { Text("Open Settings").frame(maxWidth: .infinity).padding(.vertical, 4) }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                        .padding(.top, 16)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 32)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { h, _ in h }
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .topLeading) { GlassRound("xmark", label: "Close AR camera", action: close).padding(.horizontal, 16).padding(.top, 8) }
    }
}

/// The camera with what the store has to say on top.
struct ARLiveView: View {
    let store: ARGuidanceStore
    let close: () -> Void
    let openStop: (PlatformStop, Int?) -> Void

    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var torch = false
    @State private var picked: PhotosPickerItem?
    /// The plain camera, without ARKit.
    @State private var plain = !ARCameraView.isSupported
    /// Another one starts the camera afresh.
    @State private var attempt = 0
    @State private var capture: URL?

    var body: some View {
        ZStack {
            pictures.ignoresSafeArea()
            GeometryReader { geo in
                marks(ScreenFit(picture: store.pictureSize, screen: geo.size), in: geo.size)
                    .onChange(of: geo.size, initial: true) { _, s in store.screen = s }
            }
            .ignoresSafeArea()
            VStack(spacing: 12) {
                top
                if store.diagnostics != nil { developer }
                Spacer(minLength: 0)
                if let n = store.notice { NoticePill(text: n).transition(.opacity.combined(with: .move(edge: .bottom))) }
                if store.isScan { ScanCard(sheet: store.sheet, retry: store.retryDepartures, open: show) } else { GuidanceCard(store: store) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .animation(still ? nil : .snappy, value: store.notice)
        }
        .sensoryFeedback(.success, trigger: store.found)
        .sensoryFeedback(.success, trigger: store.recognisedStops)
        .sensoryFeedback(.selection, trigger: store.tapped) { _, new in new != nil }
        .onChange(of: store.phase) { _, _ in
            guard !store.title.isEmpty else { return }
            AccessibilityNotification.Announcement([store.title, store.subtitle].filter { !$0.isEmpty }.joined(separator: ". ")).post()
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let picture = CIImage(data: data, options: [.applyOrientationProperty: true]) { store.use(picture) }
                picked = nil
            }
        }
        .accessibilityAction(.escape, close)
    }

    // MARK: The picture

    private var events: CameraEvents {
        CameraEvents(onFrame: { [store] in store.offer($0) }, onState: { [store] in if store.camera != $0 { store.camera = $0 } }, onNoTracking: { plain = true })
    }

    @ViewBuilder private var pictures: some View {
        ZStack {
            #if DEBUG
            if let scene = ARScenes.current { StillCameraView(scene: scene, events: events) } else { camera }
            #else
            camera
            #endif
            if let photo = store.photo {
                Color.black
                PhotoView(picture: photo.picture)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .global) { p in
            if store.photo == nil, store.camera == .failed || store.camera == .busy { store.camera = .starting; attempt += 1 } else { store.tap(p) }
        }
        .accessibilityElement()
        .accessibilityLabel(store.isScan ? "Camera" : "AR camera")
        .accessibilityHint(store.isScan ? "Reads the stop signs you point it at." : "")
    }

    @ViewBuilder private var camera: some View {
        if plain { PlainCameraView(torch: torch, events: events).id(attempt) }
        else { ARCameraView(arrowBearing: store.arrowBearing, torch: torch, events: events).id(attempt) }
    }

    // MARK: On the picture

    @ViewBuilder private func marks(_ fit: ScreenFit?, in size: CGSize) -> some View {
        ZStack {
            if let fit {
                if let s = store.sign { SignOutline(mark: s, frame: fit.rect(s.box), screen: size, dims: store.isScan).offset(offset(store.signShift, fit)) }
                ForEach(store.vehicles) { v in
                    VehicleOutline(mark: v, frame: fit.rect(v.box), screen: size)
                        .animation(still ? nil : .smooth(duration: 0.3), value: v)
                        .transition(.opacity)
                }
                .offset(offset(store.vehicleShift, fit))
                if let t = store.tapped {
                    TapRing().position(fit.rect(TextBox(t.x, t.y, 0, 0)).origin)
                }
            }
            ForEach(store.tags) { TagView(tag: $0).position(x: $0.x * size.width, y: $0.y * size.height).transition(.opacity) }
            if plain, let turn = store.turn { FlatArrow(turn: turn).position(x: size.width / 2, y: size.height * 0.3) }
        }
        .animation(still ? nil : .smooth(duration: 0.25), value: store.vehicles.map(\.id))
        .animation(still ? nil : .smooth(duration: 0.25), value: store.tags.map(\.id))
        .allowsHitTesting(false)
    }

    private func offset(_ s: CGSize, _ fit: ScreenFit) -> CGSize { CGSize(width: s.width * fit.picture.width * fit.scale, height: s.height * fit.picture.height * fit.scale) }

    // MARK: The top

    private var top: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                GlassRound("xmark", label: store.isScan ? "Close scan" : "Close AR camera", action: close)
                Group { if let s = store.status { StatusPill(title: s.title, detail: s.detail) } }
                    .frame(maxWidth: .infinity, minHeight: 48)
                if store.isScan {
                    if store.photo != nil { GlassRound("camera.fill", label: "Use the camera again") { store.use(nil) } }
                    else {
                        PhotosPicker(selection: $picked, matching: .images) { GlassRound.face("photo", on: false) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Use a photo instead")
                    }
                }
                if store.photo == nil, Torch.exists {
                    GlassRound(torch ? "flashlight.on.fill" : "flashlight.off.fill", label: "Torch", on: torch) { torch.toggle() }
                }
            }
        }
        .animation(still ? nil : .snappy, value: store.photo == nil)
    }

    private var developer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: store.diagnostics ?? "").font(.caption2.monospaced())
            if !store.isScan {
                if let capture { ShareLink("Share the last 10 s", item: capture) } else { Button("Save last 10 s") { capture = store.capture() } }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    private func show(_ uic: Int, _ edge: Int?) {
        Task {
            guard let stop = await PlatformStore.shared.pack()?.stop(uic: uic) else { return }
            openStop(stop, edge)
        }
    }
}

// MARK: - Pieces

/// A round button of glass over the picture.
struct GlassRound: View {
    let symbol: String
    let label: LocalizedStringKey
    var on = false
    let action: () -> Void

    init(_ symbol: String, label: LocalizedStringKey, on: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.on = on
        self.action = action
    }

    var body: some View {
        Button(action: action) { Self.face(symbol, on: on) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    static func face(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(on ? AnyShapeStyle(.black) : AnyShapeStyle(.white))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .glassEffect(on ? .regular.tint(.white).interactive() : .regular.interactive(), in: Circle())
    }
}

private struct StatusPill: View {
    let title: LocalizedStringKey
    let detail: Text?

    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.subheadline.weight(.semibold))
            if let detail { detail.font(.caption).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .combine)
    }
}

private struct NoticePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}

/// The two lines at the bottom: what to do now, and where. With a target: an arrow that turns towards it.
private struct GuidanceCard: View {
    let store: ARGuidanceStore
    @Environment(\.accessibilityReduceMotion) private var still

    /// The vehicle was found: the card says so in the same colour as its label.
    private var mine: Bool { store.vehicles.contains { $0.kind == .green } }

    private var symbol: String {
        switch store.phase {
        case .ride?: "figure.seated.side.right"
        case .arrived?: "checkmark"
        case .walk?: "figure.walk"
        default: mine ? "checkmark" : "binoculars.fill"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let turn = store.turn, !mine {
                    Image(systemName: "arrow.up").rotationEffect(.degrees(turn)).animation(still ? nil : .smooth(duration: 0.2), value: turn)
                } else { Image(systemName: symbol).contentTransition(.symbolEffect(.replace)) }
            }
            .font(.title2.weight(.bold))
            .foregroundStyle(store.turn != nil && !mine ? Palette.navy.mix(with: .black, by: 0.25) : .white)
            .frame(width: 52, height: 52)
            .background(store.turn != nil && !mine ? Palette.walk : Palette.navy, in: Circle())
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.title).font(.headline).lineLimit(4)
                if !store.subtitle.isEmpty { Text(store.subtitle).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(4) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 30))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([store.title, store.subtitle, store.turn.map(GuidanceMath.turnWords) ?? ""].filter { !$0.isEmpty }.joined(separator: ". ")))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// A vehicle on the picture: navy and ticked is yours, rose is not, the rest says what its display says.
private struct VehicleOutline: View {
    let mark: ARGuidanceStore.VehicleMark
    let frame: CGRect
    let screen: CGSize
    @State private var label = CGSize.zero

    private var colour: Color { mark.kind == .green ? Palette.navy : mark.kind == .red ? Palette.rose : .white.opacity(0.7) }
    private var strong: Bool { mark.kind == .green || mark.kind == .red }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(16, frame.height / 4), style: .continuous)
        ZStack {
            shape.strokeBorder(.white, lineWidth: strong ? 5 : 0)
                .overlay { shape.strokeBorder(colour, lineWidth: strong ? 3 : 1.5).padding(strong ? 1 : 0) }
                .shadow(color: .black.opacity(0.35), radius: 3)
                .frame(width: max(frame.width, 24), height: max(frame.height, 24))
                .position(x: frame.midX, y: frame.midY)
                .accessibilityHidden(true)
            if !mark.text.isEmpty {
                text.onGeometryChange(for: CGSize.self, of: \.size) { label = $0 }
                    .position(MarkLabel.place(label, over: frame, in: screen))
            }
        }
    }

    private var text: some View {
        HStack(spacing: 6) {
            if strong { Image(systemName: mark.kind == .green ? "checkmark.circle.fill" : "xmark.circle.fill").accessibilityHidden(true) }
            Text(mark.text).multilineTextAlignment(.leading)
        }
        .font(strong ? .subheadline.bold() : .footnote.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, strong ? 7 : 5)
        .background(strong ? AnyShapeStyle(mark.kind == .green ? Color(hex: 0x344D77) : Color(hex: 0xA8456B)) : AnyShapeStyle(.black.opacity(0.62)), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(strong ? 0.9 : 0.25), lineWidth: strong ? 1.5 : 0.5) }
        .frame(maxWidth: max(120, screen.width * 0.8))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Where a mark's words go: over it, or inside it at the top of the screen; never off the sides.
enum MarkLabel {
    /// What the buttons at the top take.
    static let top = 122.0

    static func place(_ size: CGSize, over f: CGRect, in screen: CGSize) -> CGPoint {
        let above = f.minY - 6 - size.height, y = above >= top ? above : min(max(f.minY + 8, top), screen.height * 0.6)
        let x = min(max(f.minX, 10), max(10, screen.width - size.width - 10))
        return CGPoint(x: x + size.width / 2, y: y + size.height / 2)
    }
}

/// The sign that was read; Scan dims the rest of the picture.
private struct SignOutline: View {
    let mark: ARGuidanceStore.SignMark
    let frame: CGRect
    let screen: CGSize
    let dims: Bool
    @State private var label = CGSize.zero

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            if dims {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: screen).insetBy(dx: -screen.width, dy: -screen.height))
                    p.addPath(shape.path(in: frame))
                }
                .fill(.black.opacity(0.42), style: FillStyle(eoFill: true))
            }
            shape.stroke(mark.kind == .conflict ? Palette.tang : .white, lineWidth: 3)
                .shadow(color: .black.opacity(0.4), radius: 4)
                .frame(width: max(frame.width, 12), height: max(frame.height, 12))
                .position(x: frame.midX, y: frame.midY)
            HStack(spacing: 5) {
                if mark.kind != .plain { Image(systemName: mark.kind == .recognised ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") }
                Text(verbatim: mark.label + mark.note)
            }
            .font(.subheadline.bold())
            .foregroundStyle(mark.kind == .conflict ? Color(hex: 0x1E2C45) : mark.kind == .recognised ? .white : .black)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(mark.kind == .conflict ? Palette.tang : mark.kind == .recognised ? Color(hex: 0x344D77) : .white, in: Capsule())
            .onGeometryChange(for: CGSize.self, of: \.size) { label = $0 }
            .position(MarkLabel.place(label, over: frame, in: screen))
        }
        .accessibilityHidden(true) // (Scan's card and the guidance say it)
    }
}

/// A stop where the compass has it: from the map, not from the picture, so its edge is dashed.
private struct TagView: View {
    let tag: ARGuidanceStore.StopTag

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: tag.mode.symbol).font(.caption.weight(.bold)).foregroundStyle(.black).frame(width: 26, height: 26).background(.white, in: Circle())
                Text(tag.name).fontWeight(.semibold).lineLimit(1)
                if !tag.ref.isEmpty {
                    Text(tag.ref).fontWeight(.bold).foregroundStyle(.black).padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22).background(.white, in: Capsule())
                }
                Text("\(tag.metres) m").foregroundStyle(.white.opacity(0.8)).monospacedDigit()
            }
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(.leading, 5)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .background(tag.recognised ? AnyShapeStyle(Color(hex: 0x344D77)) : AnyShapeStyle(.black.opacity(0.62)), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(tag.recognised ? 1 : 0.55), style: StrokeStyle(lineWidth: tag.recognised ? 2 : 1, dash: tag.recognised ? [] : [4, 3])) }
            .frame(maxWidth: 260)
            Rectangle().fill(.white.opacity(0.75)).frame(width: 2, height: 26)
        }
        // its foot stands on the point
        .alignmentGuide(VerticalAlignment.center) { $0[.bottom] }
        .shadow(color: .black.opacity(0.35), radius: 5)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

private struct TapRing: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(.white, lineWidth: 2)
            .frame(width: 68, height: 68)
            .scaleEffect(on ? 1.12 : 1)
            .shadow(color: .black.opacity(0.4), radius: 3)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { on = true } } }
    }
}

/// The way, flat over the picture: without ARKit there is no ground to lay it on.
private struct FlatArrow: View {
    let turn: Double

    var body: some View {
        Image(systemName: "location.north.fill")
            .font(.system(size: 72, weight: .bold))
            .foregroundStyle(Palette.walk)
            .rotationEffect(.degrees(turn))
            .rotation3DEffect(.degrees(55), axis: (1, 0, 0), perspective: 0.6)
            .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
            .accessibilityHidden(true)
    }
}

/// A photo in place of the camera, filling the screen as the camera does.
private struct PhotoView: View {
    let picture: CIImage
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geo in
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill().frame(width: geo.size.width, height: geo.size.height).clipped() }
        }
        .task(id: ObjectIdentifier(picture)) { image = await Self.draw(picture) }
    }

    @concurrent nonisolated private static func draw(_ p: CIImage) async -> CGImage? { CIContext().createCGImage(p, from: p.extent) }
}
