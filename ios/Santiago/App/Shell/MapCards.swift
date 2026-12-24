import CoreLocation
import SwiftUI

/// The card that stands at a place of the map and moves with it (the web's `.pf-pop`): a stop's departures, a place of the map, what a long
/// press offers. There is one at a time, the last of `AppModel.path`; a tap on the map beside it puts it away.
struct MapCardHost: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let route = app.mapCard, let place = route.mapCard {
            MapCard(at: place.coordinate, gap: route.isPinMenu ? 10 : 16, foot: route.isPinMenu ? 8 : 30) { SheetDestination(route: route) }.id(route)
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
        content
            .frame(maxHeight: max(200, free.height), alignment: .top)
            .fixedSize(horizontal: true, vertical: false)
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
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .surface(in: RoundedRectangle(cornerRadius: 16))
    }
}

/// What scrolls in a card of the map where it is higher than there is room.
struct MapCardScroll<Content: View>: View {
    /// The most it is high.
    let most: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .frame(maxHeight: min(most, height))
    }
}

/// What a long press on the map offers (`openPinMenu` in src/app/pins.ts): to start there, to go there, or by way of it.
struct PinMenu: View {
    let place: AppPlace
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search

    private var ends: [(SearchField, LocalizedStringKey)] {
        let hasVia = app.to != nil && app.journeys.features.contains("via_place") && app.journeys.vias.count < JourneyVia.most
        return [(.from, "From here")] + (hasVia ? [(.via, "Via here")] : []) + [(.to, "To here")]
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
            ForEach(0..<(ends.count + 1) / 2, id: \.self) { row in
                GridRow { ForEach(ends[(row * 2)..<min(ends.count, row * 2 + 2)], id: \.0) { end, title in button(end, title) } }
            }
        }
        .mapCardLook(width: nil, padding: EdgeInsets(top: 5, leading: 5, bottom: 5, trailing: 5))
    }

    private func button(_ end: SearchField, _ title: LocalizedStringKey) -> some View {
        Button { search.drop(place, as: end) } label: {
            HStack(spacing: 7) {
                Icon(.pin(end), size: 18).frame(width: 14)
                Text(title).type(14.5, 600).lineLimit(1).fixedSize()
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
            configuration.label.background(configuration.isPressed ? Palette.pressed : .clear, in: RoundedRectangle(cornerRadius: 11)).contentShape(Rectangle())
        }
    }
}
