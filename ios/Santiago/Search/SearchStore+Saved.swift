import CoreLocation
import SwiftUI

/// The places you keep: stars, and Home and Work being set by a search or a tap on the map (src/app/saved-places-ui.ts).
extension SearchStore {
    static let cannotChange = "Could not change your saved places on this device."

    func role(of p: AppPlace) -> SavedRole? { p.historyPlace.flatMap { saved.find($0)?.role } }

    /// Stars a place, or takes the star away. Home and Work are changed with "Set as".
    func toggleStar(_ p: AppPlace) {
        guard let hp = p.historyPlace else { return }
        if let found = saved.find(hp) {
            if found.role == .fav { saved.remove(found.id) }
        } else if !saved.addFav(hp) {
            let full = saved.list.count { $0.role == .fav } >= SavedLog.maxFavs
            flash(full ? "You can star up to \(SavedLog.maxFavs) places. Remove one in Settings." : Self.cannotChange)
        }
    }

    func setRole(_ role: SavedRole, _ p: AppPlace) {
        let hp = p.historyPlace, was = hp.flatMap(saved.find)?.role
        guard let hp, saved.setRole(role, hp) else { flash("\(role.name) could not be saved on this device."); return }
        if let was, was != role, was != .fav {
            flash("\(role.name) saved. It is no longer your \(was.rawValue).")
        } else {
            flash("\(role.name) saved")
        }
    }

    func startAssigning(_ role: SavedRole) {
        assigning = role
        pickingOnMap = nil
        setQuery("")
    }

    func cancelAssigning() {
        assigning = nil
        pickingOnMap = nil
    }

    /// "Pick a spot on the map": the next tap on the map is Home or Work.
    func pickOnMap(_ role: SavedRole) {
        pickingOnMap = role
        app?.detent = .peek
    }

    func mapTapped(_ c: CLLocationCoordinate2D) {
        guard let role = pickingOnMap else { return }
        let at = LatLon(c)
        guard at.inSwitzerland else { flash(Self.onlySwitzerland); return }
        pickingOnMap = nil
        Task { [weak self, places] in
            let name = try? await places.reverse(at)
            self?.assign(role, Self.pin(at, title: name).appPlace)
            self?.app?.detent = .half
        }
    }

    func assign(_ role: SavedRole, _ p: AppPlace) {
        assigning = nil
        setQuery("")
        setRole(role, p)
    }
}
