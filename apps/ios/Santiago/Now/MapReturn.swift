import CoreLocation

/// The map as it was before a departure's vehicle was opened: back from it the camera returns there, unless the traveller has moved
/// the map themselves meanwhile (the web's `keepUnder()` in apps/web/src/app/platforms.ts and `S.previous` in apps/web/src/app/home.ts).
final class MapReturn {
    private let map: MapModel
    private var kept: (vehicle: String, view: MapViewport, follows: MapFollows)?

    init(map: MapModel) {
        self.map = map
        map.onUserGesture(self) { [weak self] in if $0 == .pan { self?.kept = nil } }
    }

    /// The view to go back to; nil when there is none, or the map was panned.
    var view: MapViewport? { kept?.view }

    func keep(for vehicle: String) {
        kept = map.viewport.map { (vehicle, $0, map.follows) }
    }

    /// The sheet went from one screen to another. Back from the vehicle's card, `willReturn` is called and the map goes back; when
    /// something else took its place, the map stays where it is.
    func moved(from old: [SheetRoute], to path: [SheetRoute], willReturn: () -> Void) {
        guard let k = kept, !path.contains(.vehicle(k.vehicle)) else { return }
        kept = nil
        guard old.last == .vehicle(k.vehicle), path == Array(old.dropLast()) else { return }
        willReturn()
        if !k.follows.isHere { map.setCamera(
            center: k.view.center,
            zoom: k.view.zoom,
            heading: k.view.heading,
            pitch: k.view.pitch
        ) } else { map.goAlong(k.follows == .here ? .here : .facing) }
    }
}
