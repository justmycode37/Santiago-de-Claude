import CoreLocation
import SwiftUI

/// The card that stands at a place of the map and moves with it (the web's `.pf-pop`): a stop's departures, a place of the map, what a long
/// press offers. There is one at a time, the last of `AppModel.path`; a tap on the map beside it puts it away.
struct MapCardHost: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let route = app.mapCard, let place = route.mapCard {
            MapCard(at: place, gap: route.isPinMenu ? 10 : 16, foot: route.isPinMenu ? 8 : 30) { SheetDestination(route: route) }.id(route)
        }
    }
}

private struct MapCard<Content: View>: View {
    let at: CLLocationCoordinate2D
    let gap: CGFloat
    /// What stays free under it.
    let foot: CGFloat
    @ViewBuilder let content: Content
    @Environment(AppModel.self) private var app
    @State private var place = MapCardPlace()

    /// The part of the map that is seen.
    private var free: CGRect {
        let screen = app.screen, top = max(screen.top, app.topBar) + 8
        return CGRect(x: 8, y: top, width: max(0, screen.size.width - 16), height: max(0, screen.size.height - app.sheetHeight - foot - top))
    }

    var body: some View {
        NoHigher(than: max(200, free.height)) { content }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { place.size = $0 }
            .modifier(StandsOnMap(place: place, corner: corner))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityAction(.escape) { app.back() }
            .onAppear {
                place.at = at
                app.map.add(place)
                app.map.onEmptyTap(place) { [app] _ in app.closeMapCard() }
                app.map.onUserGesture(place) { [weak place] _ in place?.isMovedByHand = true }
                AccessibilityNotification.ScreenChanged().post()
            }
            .onDisappear { app.map.remove(place) }
            // (once the map rests; not when it was moved by hand meanwhile)
            .onChange(of: Wish(size: place.size, free: free, rests: place.rests), initial: true) { _, _ in place.comeInSight(free, map: app.map, corner: corner) }
    }

    private func corner(_ card: CGSize, _ at: CGPoint) -> CGPoint { MapCardSpot.corner(of: card, at: at, gap: gap, in: app.screen.size) }

    private struct Wish: Equatable { var size: CGSize, free: CGRect, rests: Int }
}

/// As large as what is in it, and no higher than that: the rest of a long card scrolls.
private struct NoHigher: Layout {
    let than: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(.unspecified)
        return size.height <= than ? size : subviews[0].sizeThatFits(ProposedViewSize(width: nil, height: than))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// (alone: only this is made again in the frames in which the map moves)
struct StandsOnMap: ViewModifier {
    let place: MapCardPlace
    /// Where the upper left corner of a card of that size is, from where its place is.
    let corner: (CGSize, CGPoint) -> CGPoint

    func body(content: Content) -> some View {
        let corner = place.point.map { corner(place.size, $0) }
        content.offset(x: corner?.x ?? 0, y: corner?.y ?? 0).opacity(corner == nil || place.size == .zero ? 0 : 1)
    }
}

/// Where the card's place is on the screen, frame by frame.
@Observable
final class MapCardPlace: MapLayer {
    private(set) var point: CGPoint?
    /// Counts the times the map came to rest.
    private(set) var rests = 0
    var size = CGSize.zero
    @ObservationIgnored var at: CLLocationCoordinate2D?
    @ObservationIgnored var isMovedByHand = false
    @ObservationIgnored private weak var surface: MapSurface?

    func attach(to surface: MapSurface) {
        self.surface = surface
        look()
    }
    func detach() { surface = nil }
    func cameraMoved(_ camera: MapCameraFrame) { look() }
    func cameraSettled(_ viewport: MapViewport) { look(); rests += 1 }
    func heightsChanged() { look() }

    private func look() {
        guard let surface, let at, surface.bounds.width > 0 else { return }
        let now = surface.point(for: at)
        if now != point { point = now }
    }

    /// The map goes as far as it takes to see all of the card.
    func comeInSight(_ free: CGRect, map: MapModel, corner: (CGSize, CGPoint) -> CGPoint) {
        guard let surface, let point, size != .zero, !isMovedByHand, !surface.isMoving, free.height > 0 else { return }
        let by = MapCardSpot.pan(CGRect(origin: corner(size, point), size: size), into: free)
        guard abs(by.dx) > 1 || abs(by.dy) > 1 else { return }
        let middle = surface.bounds.inset(by: map.insets)
        map.setCamera(center: surface.coordinate(at: CGPoint(x: middle.midX + by.dx, y: middle.midY + by.dy)), duration: 0.25)
    }
}

extension View {
    /// What a card of the map looks like (`.maplibregl-popup-content`).
    /// - Parameter width: nil: as wide as what is in it
    func mapCardLook(width: CGFloat? = 320, padding: EdgeInsets = EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 14)) -> some View {
        modifier(MapCardLook(width: width, padding: padding))
    }
}

private struct MapCardLook: ViewModifier {
    let width: CGFloat?, padding: EdgeInsets
    @Environment(AppModel.self) private var app
    /// (it grows with its text, up to the screen's width)
    @ScaledMetric private var unit = 1.0

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(width: width.map { min($0 * unit, app.screen.size.width - 32) })
            .foregroundStyle(Palette.barText)
            .environment(\.webFont, .map)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .circular))
            .surface(in: RoundedRectangle(cornerRadius: 16, style: .circular))
    }
}

/// The head of a card of the map (`.pf-head`): a sign, its name, a line under it.
struct MapCardHead<Sign: View>: View {
    let name: Text
    var line: Text?
    @ViewBuilder let sign: Sign

    var body: some View {
        HStack(spacing: 10) {
            sign
            VStack(alignment: .leading, spacing: 0) {
                name.type(15, 600)
                if let line { line.type(13).foregroundStyle(Palette.barSecondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A button across such a card (`.pl-go`): the blue one it is mostly opened for, or a grey one under it (`.ski-alt`, `.mtb-alt`).
struct MapCardWideButtonStyle: PrimitiveButtonStyle {
    let isMain: Bool

    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look(isMain: isMain)) }

    private struct Look: ButtonStyle {
        let isMain: Bool
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.type(15, 600).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(isMain ? .white : Palette.barText)
                .background(isMain ? Palette.userBlue : configuration.isPressed ? Palette.pressed : Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
                .overlay { if isMain, configuration.isPressed { RoundedRectangle(cornerRadius: 12, style: .circular).fill(.black.opacity(0.18)) } }
                .contentShape(Rectangle())
                .padding(.top, 10)
        }
    }
}

extension PrimitiveButtonStyle where Self == MapCardWideButtonStyle {
    static func mapCardWide(isMain: Bool = true) -> MapCardWideButtonStyle { MapCardWideButtonStyle(isMain: isMain) }
}

/// What a long press on the map offers (`openPinMenu` in src/app/pins.ts): to start there, to go there,
/// or by way of it, and what add-ons have for that spot.
struct PinMenu: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    @Environment(PlaceAddons.self) private var addons: PlaceAddons?

    private var items: [PlaceAction] {
        let hasVia = app.to != nil && app.journeys.features.contains("via_place") && app.journeys.vias.count < JourneyVia.most
        return [end(.from, "From here")] + (hasVia ? [end(.via, "Via here")] : []) + [end(.to, "To here")] + (addons?.actions(pressedAt: place) ?? [])
    }
    private func end(_ end: SearchField, _ title: LocalizedStringKey) -> PlaceAction {
        PlaceAction(id: "\(end)", title: title, icon: .pin(end)) { search.drop(place, as: end) }
    }

    var body: some View {
        let items = items
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
            ForEach(0..<(items.count + 1) / 2, id: \.self) { row in
                GridRow { ForEach(items[(row * 2)..<min(items.count, row * 2 + 2)], content: button) }
            }
        }
        .mapCardLook(width: nil, padding: EdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 5))
    }

    private func button(_ item: PlaceAction) -> some View {
        Button(action: item.run) {
            HStack(spacing: 7) {
                Icon(item.icon, size: 18).frame(width: 14)
                Text(item.title).type(14.5, 600).lineLimit(1).fixedSize()
            }
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(MenuItem())
    }

    private struct MenuItem: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(Look()) }
    }
    private struct Look: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(configuration.isPressed ? Palette.pressed : .clear, in: RoundedRectangle(cornerRadius: 11, style: .circular)).contentShape(Rectangle())
        }
    }
}
