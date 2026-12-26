import CoreLocation
import SwiftUI

/// The map as it was before a departure's vehicle was opened: back from it the camera returns there, unless the traveller has moved
/// the map themselves meanwhile (the web's `keepUnder()` in src/app/platforms.ts). And as the home sheet had it: there it goes after a
/// trip (`S.previous` in src/app/home.ts).
final class MapReturn {
    private let map: MapModel
    private var kept: (vehicle: String, view: MapViewport, follow: MapFollow)?
    private var home: (view: MapViewport, isNearMe: Bool)?
    /// The stop's board the map was sent to, as long as it is open.
    private var board: SheetRoute?
    /// Where it was last sent, and the middle it had then: until it has come to rest that is what `MapModel.center` says.
    private var goal: (to: CLLocationCoordinate2D, from: CLLocationCoordinate2D)?

    init(map: MapModel) {
        self.map = map
        map.onUserGesture(self) { [weak self] in if $0 == .pan { self?.kept = nil } }
    }

    /// The view to go back to; nil when there is none, or the map was panned.
    var view: MapViewport? { kept?.view }

    /// Whether a board that is there has just been opened; else it is back from under a vehicle or the search, and the map stays where it is.
    func isNew(board new: SheetRoute) -> Bool {
        defer { board = new }
        return board != new
    }

    func keep(for vehicle: String) { kept = map.viewport.map { (vehicle, $0, map.follow) } }

    /// The sheet went from one screen to another. Back from the vehicle's card, `willReturn` is called and the map goes back; when
    /// something else took its place, the map stays where it is.
    func moved(from old: [SheetRoute], to path: [SheetRoute], willReturn: () -> Void) {
        if let board, !path.contains(board) { self.board = nil }
        guard let k = kept, !path.contains(.vehicle(k.vehicle)) else { return }
        kept = nil
        guard old.last == .vehicle(k.vehicle), path == Array(old.dropLast()) else { return }
        willReturn()
        if k.follow == .none { map.setCamera(center: k.view.center, zoom: k.view.zoom, heading: k.view.heading, pitch: k.view.pitch, duration: 0.55, curve: .flight()) } else { map.follow = k.follow }
    }

    // MARK: Home

    /// Something else has the map from now on.
    func leftHome(me: CLLocationCoordinate2D?) {
        home = map.viewport.map { v in (v, me.map { LatLon($0).metres(to: LatLon(v.center)) < 100 } ?? false) }
    }

    /// Where the map goes after a trip: to you where it was at your place, else to where it was.
    func middleOfHome(me: CLLocationCoordinate2D?) -> CLLocationCoordinate2D? { (home?.isNearMe ?? true ? me : nil) ?? home?.view.center }

    /// The middle of the map; on its way home already that of there, so that the home sheet does not ask for the departures of the trip's middle.
    var middle: CLLocationCoordinate2D { goal.flatMap { LatLon($0.from) == LatLon(map.center) ? $0.to : nil } ?? map.center }

    /// Back from a trip that is over.
    func cameHome(me: CLLocationCoordinate2D?) {
        guard let center = middleOfHome(me: me) else { return }
        goal = (center, map.center)
        map.setCamera(center: center, zoom: home?.view.zoom ?? 15, heading: home?.view.heading ?? 0, pitch: home?.view.pitch ?? 0, duration: 0.55, curve: .flight())
    }
}

/// Tells `MapReturn` what is open.
struct MapReturns: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LiveVehiclesStore.self) private var vehicles

    private struct Open: Equatable {
        var path: [SheetRoute], isHome: Bool
        var isTrip: Bool { path.contains { if case .tracking = $0 { true } else { $0.isTrip } } }
    }

    func body(content: Content) -> some View {
        content.onChange(of: Open(path: app.path, isHome: app.isHomeOpen(search))) { was, now in
            guard let back = search.mapReturn else { return }
            let me = app.location.location?.coordinate
            back.moved(from: was.path, to: now.path, willReturn: vehicles.stopFollowing)
            if was.isHome, !now.isHome { back.leftHome(me: me) }
            if now.isHome, was.isTrip, app.to == nil { back.cameHome(me: me) }
        }
    }
}
