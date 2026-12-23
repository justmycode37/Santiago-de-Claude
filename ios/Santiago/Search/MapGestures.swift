import MapKit
import SwiftUI

/// What the search needs of the map's touches: a long press drops a pin (named by what stands there), and while Home or
/// Work waits for a spot, a tap picks it. Wraps the map in a `MapReader`; MapScreen applies it with `.searchGestures()`.
struct MapSearchGestures: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(PlacesStore.self) private var places
    /// Where the finger went down, while it is down; reset when the gesture ends or is cancelled (a pan or pinch of
    /// the map taking over), so a later long press never uses an old start.
    @GestureState private var touch: CGPoint?

    func body(content: Content) -> some View {
        MapReader { proxy in
            content
                .onAppear {
                    search.attach(app)
                    search.use(places)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 0)
                    .updating($touch) { value, state, _ in if state == nil { state = value.startLocation } }
                    .onEnded { if hypot($0.translation.width, $0.translation.height) > 12 { search.mapMovedByHand() } })
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 12)
                    .onEnded { _ in
                        if let touch, let c = proxy.convert(touch, from: .local) { search.dropPin(at: c) }
                    })
                .simultaneousGesture(SpatialTapGesture()
                    .onEnded { tap in
                        if search.pickingOnMap != nil, let c = proxy.convert(tap.location, from: .local) { search.mapTapped(c) }
                    })
        }
    }
}

extension View {
    /// The search's long press and tap on the map.
    func searchGestures() -> some View { modifier(MapSearchGestures()) }
}
