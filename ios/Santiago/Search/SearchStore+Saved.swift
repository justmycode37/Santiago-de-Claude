import CoreLocation
import SwiftUI

/// The places you keep: stars, and Home and Work being set by a search or a tap on the map (src/app/saved-places-ui.ts).
extension SearchStore {
    static var cannotChange: String { String(localized: "Could not change your saved places on this device.") }

    func role(of p: AppPlace) -> SavedRole? { p.historyPlace.flatMap { saved.find($0)?.role } }

    /// Stars a place, or takes the star away. Home and Work are changed with "Set as".
    func toggleStar(_ p: AppPlace) {
        guard let hp = p.historyPlace else { return }
        if let found = saved.find(hp) {
            if found.role == .fav { saved.remove(found.id) }
        } else if !saved.addFav(hp) {
            let full = saved.list.count { $0.role == .fav } >= SavedLog.maxFavs
            flash(full ? String(localized: "You can star up to \(SavedLog.maxFavs) places. Remove one in Settings.") : Self.cannotChange)
        }
    }

    func setRole(_ role: SavedRole, _ p: AppPlace) {
        let hp = p.historyPlace, was = hp.flatMap(saved.find)?.role, name = AppText.string(role.name)
        guard let hp, saved.setRole(role, hp) else { flash(String(localized: "\(name) could not be saved on this device.")); return }
        if let was, was != role, was != .fav {
            flash(String(localized: "\(name) saved. It is no longer your \(KindWord.inSentence(was.name))."), .done)
        } else {
            flash(String(localized: "\(name) saved"), .done)
        }
    }

    /// Forgets a saved place, with a way back.
    func removeSaved(_ s: SavedPlace) {
        saved.remove(s.id)
        flash(String(localized: "“\(s.label)” removed"), .done) { [weak self] in
            guard let self, !saved.restore(s) else { return }
            flash(Self.cannotChange)
        }
    }

    func openTrip(_ t: SavedTrips.Trip) {
        setQuery("")
        page = nil
        app?.showSettings = false
        app?.searching = false
        clearPins()
        savedTrips?.open(t.id)
    }

    func removeTrip(_ t: SavedTrips.Trip) {
        guard let source = savedTrips else { return }
        let back = source.remove(t.id)
        flash(String(localized: "“\(t.title)” removed"), .done, undo: back.map { back in
            { [weak self] in if !back() { self?.flash(SavedJourneyLog.Message.failed) } }
        })
    }

    /// Sets Home or Work, or adds a favourite, from a screen over the sheet: it closes, and the search asks for the place.
    func assignFromPage(_ role: SavedRole) {
        page = nil
        app?.showSettings = false
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500)) // (the keyboard comes only once the screen has gone)
            self?.startAssigning(role)
        }
    }

    func startAssigning(_ role: SavedRole) {
        stopPicking()
        page = nil
        assigning = role
        setQuery("")
        app?.searching = true
    }

    /// The search is put away: nothing is typed or being set any more.
    func leaveSearch() {
        setQuery("")
        cancelAssigning()
        app?.searching = false
    }

    func cancelAssigning() {
        assigning = nil
        stopPicking()
    }

    /// The map waits for no tap any more, and a name still being looked up is not wanted.
    private func stopPicking() {
        pickingOnMap = nil
        if let back = pageBefore { app?.page = back }
        pageBefore = nil
        isNamingSpot = false
        spotTask?.cancel()
        spotTask = nil
    }

    /// Something else takes the map (`AppModel.freeMap`).
    func mapIsTaken(ofList: Bool) {
        if pickingOnMap != nil {
            pageBefore = nil
            cancelAssigning()
        }
        if ofList, list != nil { closeList() }
    }

    /// "Cancel" while the map waits for a tap: back to where it was asked for.
    func leavePicking() {
        cancelAssigning()
        setQuery("")
        app?.searching = false
        app?.detent = .half
    }

    /// "Pick a spot on the map": the next tap on the map is Home, Work or the new favourite. The map comes up, with a low sheet that says so.
    func pickOnMap(_ role: SavedRole) {
        assigning = role
        pickingOnMap = role
        guard let app else { return }
        if app.page != .map { pageBefore = app.page }
        app.page = .map
        app.popToRoot()
        app.searching = false
        app.detent = .peek
    }

    func mapTapped(_ c: CLLocationCoordinate2D) {
        guard let role = pickingOnMap else { return }
        let at = LatLon(c)
        guard at.inSwitzerland else { flash(Self.onlySwitzerland); return }
        // (another tap before the name came: that spot instead)
        spotTask?.cancel()
        isNamingSpot = true
        spotTask = Task { [weak self, places] in
            let name = await Within.seconds(2) { try? await places.reverse(at) }
            guard let self, !Task.isCancelled, pickingOnMap == role else { return }
            assign(role, Self.pin(at, title: name).appPlace)
            app?.detent = .half
        }
    }

    func assign(_ role: SavedRole, _ p: AppPlace) {
        cancelAssigning()
        page = nil
        setQuery("")
        app?.searching = false
        guard role == .fav else { return setRole(role, p) }
        if self.role(of: p) == nil { toggleStar(p) }
        if self.role(of: p) != nil { flash(String(localized: "“\(latest(p).name)” saved"), .done) }
    }
}
