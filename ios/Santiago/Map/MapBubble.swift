import CoreLocation
import SwiftUI

/// The card that stands on a place of the map and goes along with it (`AppModel.bubble`; the web's `platformPopup`). A tap on the map beside it
/// closes it.
struct MapBubbles: View {
    @Environment(AppModel.self) private var app
    @State private var anchor = BubbleAnchor()
    @State private var card = CGSize.zero
    @ScaledMetric(relativeTo: .body) private var unit = 1.0

    /// What neither the top of the screen nor the sheet covers.
    private var free: CGRect {
        let top = max(app.screen.top, app.topBar), size = app.screen.size
        return CGRect(x: 0, y: top, width: size.width, height: max(card.height + 16, size.height - max(app.sheetHeight, app.screen.foot) - top))
    }

    var body: some View {
        let route = app.bubble, size = app.screen.size
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if let route, let p = anchor.point {
                let at = BubblePosition.corner(of: card, at: p, in: size)
                FittedScroll(most: min(size.height * 0.52, 420)) { SheetDestination(route: route) }
                    .frame(width: min(320 * unit, size.width - 32) - 28)
                    .padding(EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 14))
                    .surface(in: RoundedRectangle(cornerRadius: 16, style: .circular))
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { card = $0 }
                    .offset(x: at.x, y: at.y)
                    .opacity(card.height < 40 ? 0 : 1) // (not before it is known how large it is)
                    .accessibilityElement(children: .contain)
                    .accessibilityAction(.escape) { app.closeBubble() }
                    .id(route)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            app.map.add(anchor)
            app.map.onEmptyTap(anchor) { [weak app] _ in app?.closeBubble() }
        }
        .onChange(of: route, initial: true) { _, now in
            if now == nil { card = .zero }
            anchor.place = now == nil ? nil : app.bubblePlace
        }
        // (once it is known how large it is, the map goes on until all of it is seen)
        .task(id: Look(route: route, card: card)) {
            guard route != nil, card.height >= 40, !app.map.isFollowing else { return }
            try? await Task.sleep(for: .milliseconds(50))
            while anchor.isMoving, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, let p = anchor.point else { return }
            let by = BubblePosition.pan(CGRect(origin: BubblePosition.corner(of: card, at: p, in: size), size: card), into: free)
            if by != .zero, let to = anchor.middle(movedBy: by) { app.map.setCamera(center: to) }
        }
    }

    private struct Look: Equatable { var route: SheetRoute?, card: CGSize }
}

/// Where the place is on the screen, in every frame in which the map moves.
@Observable
final class BubbleAnchor: MapLayer {
    private(set) var point: CGPoint?
    @ObservationIgnored var place: CLLocationCoordinate2D? { didSet { find() } }
    @ObservationIgnored private weak var surface: MapSurface?

    var isMoving: Bool { surface?.isMoving == true }

    func attach(to surface: MapSurface) {
        self.surface = surface
        find()
    }
    func detach() { surface = nil }
    func cameraMoved(_ camera: MapCameraFrame) { find() }
    func cameraSettled(_ viewport: MapViewport) { find() }
    func heightsChanged() { find() }

    private func find() {
        let now = place.flatMap { surface?.host.point(onGround: $0) }
        if now != point { point = now }
    }

    /// The middle of the map once it has gone on by so many points.
    func middle(movedBy by: CGVector) -> CLLocationCoordinate2D? {
        guard let surface else { return nil }
        let middle = surface.point(for: surface.camera.center)
        return surface.coordinate(at: CGPoint(x: middle.x + by.dx, y: middle.y + by.dy))
    }
}

// MARK: What is in it

/// The head of such a card (`.pf-head`): a sign, a name, a line under it.
struct BubbleHead: View {
    var icon: WebIcon?
    let name: Text
    var line: Text?

    var body: some View {
        HStack(spacing: 10) {
            if let icon { IconDisc(icon: icon, size: 30) }
            VStack(alignment: .leading, spacing: 0) {
                name.type(15, 600).foregroundStyle(Palette.barText).accessibilityAddTraits(.isHeader)
                if let line { line.type(13).foregroundStyle(Palette.barSecondary) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A button across such a card (`.pl-go`): the blue one it is mostly opened for, or a grey one under it.
struct BubbleButtonStyle: PrimitiveButtonStyle {
    var isMain = true

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(isMain: isMain)) }

    private struct Look: ButtonStyle {
        let isMain: Bool
        func makeBody(configuration: Configuration) -> some View {
            let isPressed = configuration.isPressed
            configuration.label.type(15, 600).foregroundStyle(isMain ? Color.white : Palette.barText)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(isMain ? Palette.userBlue : isPressed ? Palette.pressed : Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
                .overlay { if isMain, isPressed { RoundedRectangle(cornerRadius: 12, style: .circular).fill(.black.opacity(0.18)) } }
                .contentShape(Rectangle())
                .padding(.top, 10)
        }
    }
}

extension PrimitiveButtonStyle where Self == BubbleButtonStyle {
    static func bubble(isMain: Bool = true) -> BubbleButtonStyle { BubbleButtonStyle(isMain: isMain) }
}
