import AVFoundation
import SwiftUI

/// The AR camera, full screen over the map. With a journey (`AppModel.arContext`) it goes with the traveller through
/// the whole trip: the stop and the vehicle of the next ride, where to get off, the last walk to the door. Without
/// one it is Scan: it reads any stop sign or vehicle display in view and says what it recognised.
struct ARScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var store: ARGuidanceStore?
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel("Close")
            .padding()
        }
        .task {
            if camera == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                camera = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
        .onDisappear { store?.stop() }
        .statusBarHidden()
    }

    @ViewBuilder private var content: some View {
        if !ARCameraView.isSupported {
            placeholder("AR isn't available here",
                        "The AR camera needs a recent iPhone or iPad with a rear camera. On this device (or the simulator) plan with the map and the journey screens instead.",
                        symbol: "arkit")
        } else if camera == .denied || camera == .restricted {
            placeholder("Camera access is off",
                        "Santiago reads stop signs and vehicle displays with the camera. Allow camera access in Settings to use the AR camera.",
                        symbol: "camera.fill", settings: true)
        } else if camera == .authorized, let store {
            ARLiveView(store: store)
        } else if camera == .authorized {
            ProgressView().tint(.white).task {
                let s = ARGuidanceStore(context: app.arContext, location: app.location, kante: app.kante)
                s.start()
                store = s
            }
        } else {
            ProgressView().tint(.white)
        }
    }

    private func placeholder(_ title: String, _ text: String, symbol: String, settings: Bool = false) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(text)
        } actions: {
            if settings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }.buttonStyle(.borderedProminent)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// The camera with what the store has to say on top: outlines on signs and vehicles, the card, the arrow.
private struct ARLiveView: View {
    let store: ARGuidanceStore

    var body: some View {
        ZStack {
            ARCameraView(arrowBearing: store.arrowBearing, onFrame: { store.offer($0) }, onTracking: { store.setTracking($0) })
                .ignoresSafeArea()
            GeometryReader { geo in
                ForEach(store.overlays) { o in
                    OverlayBox(overlay: o, frame: ARLiveView.place(o.box, image: store.imageSize, in: geo.size))
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            VStack(spacing: 8) {
                Spacer()
                if store.phase == nil, !store.findings.isEmpty { FindingsList(findings: store.findings) }
                GuidanceCard(title: store.title, subtitle: store.subtitle, turn: store.turn, hint: store.trackingHint)
            }
            .padding()
        }
    }

    /// A box in the upright picture (0–1) → the screen, where the camera fills it (aspect fill, centred).
    static func place(_ b: TextBox, image: CGSize, in view: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let s = max(view.width / image.width, view.height / image.height)
        let ox = (view.width - image.width * s) / 2, oy = (view.height - image.height * s) / 2
        return CGRect(x: ox + b.x * image.width * s, y: oy + b.y * image.height * s, width: b.w * image.width * s, height: b.h * image.height * s)
    }
}

/// One outline: navy (yours), rose (not yours), faint (what a display says), a sign's plate (tang when the sign and
/// the position disagree). Strong outlines carry a white halo so they stand out on any picture.
private struct OverlayBox: View {
    let overlay: ARGuidanceStore.Overlay
    let frame: CGRect

    private var color: Color {
        switch overlay.style {
        case .yours: return Palette.navy
        case .notYours: return Palette.rose
        case .display: return .white.opacity(0.75)
        case .sign, .signGuess: return .white
        case .signConflict: return Palette.tang
        }
    }

    var body: some View {
        let strong = overlay.style == .yours || overlay.style == .notYours
        ZStack(alignment: .topLeading) {
            if strong {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.white, lineWidth: 7)
                    .frame(width: max(frame.width, 1), height: max(frame.height, 1))
            }
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(color, style: StrokeStyle(lineWidth: strong ? 4 : 2, dash: overlay.style == .signGuess ? [6, 4] : []))
                .frame(width: max(frame.width, 1), height: max(frame.height, 1))
            if !overlay.text.isEmpty {
                Text(overlay.text)
                    .font(strong ? .subheadline.bold() : .caption)
                    .foregroundStyle(strong ? .white : .primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(strong ? AnyShapeStyle(color) : AnyShapeStyle(.regularMaterial), in: Capsule())
                    .fixedSize()
                    .offset(y: -30)
            }
        }
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .combine)
    }
}

/// The two-line card at the bottom: what to do now, and where. With a target: an arrow to turn toward it.
private struct GuidanceCard: View {
    let title: String
    let subtitle: String
    let turn: Double?
    let hint: String?

    var body: some View {
        HStack(spacing: 12) {
            if let turn {
                ZStack {
                    Circle().fill(Palette.walk)
                    Image(systemName: "arrow.up")
                        .font(.title2.bold())
                        .foregroundStyle(Palette.navy)
                        .rotationEffect(.degrees(turn))
                }
                .frame(width: 48, height: 48)
                .accessibilityLabel(GuidanceMath.turnWords(turn))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(2)
                if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                if let hint { Text(hint).font(.caption).foregroundStyle(Palette.warn) }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Scan: what was recognised lately.
private struct FindingsList: View {
    let findings: [ARGuidanceStore.Finding]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(findings) { f in
                HStack(spacing: 10) {
                    Image(systemName: f.symbol).foregroundStyle(Palette.accentInk).frame(width: 24)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(f.title).font(.subheadline.bold())
                        Text(f.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
