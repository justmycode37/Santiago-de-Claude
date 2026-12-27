import CoreLocation
import SwiftUI

/// What a tap on the map is for ("Pick a spot on the map").
enum MapPick: Equatable {
    case saved(SavedRole), trip(TripEnd)
    /// One more stop on the way of the trip that is followed.
    case underWay
}

/// The places you keep: stars, and Home and Work being set by a search or a tap on the map (src/app/saved-places-ui.ts).
extension SearchStore {
    static var cannotChange: String { String(localized: "Could not change your saved places on this device.") }

    func role(of p: AppPlace) -> SavedRole? { p.historyPlace.flatMap { saved.find($0)?.role } }

    /// Stars a place, or takes the star away. Home and Work are changed with "Set as".
    func toggleStar(_ p: AppPlace) {
        guard let hp = p.historyPlace else { return }
        if let found = saved.find(hp) {
            if found.role == .fav { saved.remove(found.id); Haptics.play(.toggle(false)) }
        } else if saved.addFav(hp) {
            Haptics.play(.toggle(true))
        } else {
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

    /// Forgets a saved place, with a way back. `isBack`: told once it is there again.
    func removeSaved(_ s: SavedPlace, isBack: @escaping () -> Void = {}) {
        saved.remove(s.id)
        flash(String(localized: "“\(s.label)” removed"), .done) { [weak self] in
            guard let self else { return }
            // (saved again meanwhile as what it was: it is back already)
            if saved.restore(s) || saved.find(s.p)?.role == s.role { isBack() } else { flash(Self.cannotChange) }
        }
    }

    /// Takes a recent search out of the history, with a way back.
    func removeRecent(_ e: HistoryEntry) {
        let gone = history.remove(e.id)
        flash(String(localized: "“\(e.item.title)” removed"), .done) { [history] in history.restore(gone) }
    }

    /// Takes a place out of the history with every trip from and to it, with a way back.
    func removeRecent(place: HistoryPlace, isBack: @escaping () -> Void = {}) {
        let gone = history.remove(place: place)
        flash(String(localized: "“\(place.title)” removed"), .done) { [history] in history.restore(gone); isBack() }
    }

    func openTrip(_ t: SavedTrips.Trip) {
        setQuery("")
        page = nil
        app?.showSettings = false
        app?.searching = false
        clearPins()
        savedTrips?.open(t.id)
    }

    /// Forgets a saved journey, with a way back. `place`: what the history has of it goes too, and comes back with "Undo".
    func removeTrip(_ t: SavedTrips.Trip, andRecent place: HistoryPlace? = nil, isBack: @escaping () -> Void = {}) {
        guard let source = savedTrips else { return }
        let back = source.remove(t.id), gone = place.map { history.remove(place: $0) } ?? []
        flash(String(localized: "“\(t.title)” removed"), .done, undo: back.map { back in
            { [weak self] in
                self?.history.restore(gone)
                let isThere = back()
                isBack() // (also where the journey is over by now: what the history has of the place is back)
                if !isThere { self?.flash(SavedJourneyLog.Message.failed) }
            }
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
        // (the trip was ended while the map waited: its guide does not come back)
        if pickingOnMap == .underWay, app?.journeys.followedID == nil { mapBefore.removeAll { if case .tracking = $0 { true } else { false } } }
        (pickingOnMap, spotPicked) = (nil, nil)
        if let back = pageBefore { app?.page = back }
        pageBefore = nil
        if !mapBefore.isEmpty { app?.putBack(mapBefore, tripFrom: tripBefore) }
        (mapBefore, tripBefore) = ([], nil)
        app?.tripWaits = false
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

    /// The traveller went elsewhere while the map waited for a tap: to another page, into the search, or something was opened over the map.
    var hasLeftPick: Bool {
        guard pickingOnMap != nil, let app else { return false }
        return app.page != .map || app.searching || !app.mapPath.isEmpty
    }

    /// (they stay where they went)
    func dropPick() {
        pageBefore = nil
        cancelAssigning()
        if app?.detent == .peek { app?.detent = .half }
    }

    /// "Pick a spot on the map": the next tap on the map is Home, Work or the new favourite, or a place of the trip. The map comes up,
    /// with a low sheet that says so. A trip that is open over the map makes way until then.
    /// - Parameter picked: told the spot, for the trip that is followed
    func pickOnMap(_ pick: MapPick, picked: ((AppPlace) -> Void)? = nil) {
        stopPicking()
        spotPicked = picked
        if case .saved(let role) = pick { assigning = role }
        pickingOnMap = pick
        guard let app else { return }
        if case .saved = pick {} else { (mapBefore, tripBefore) = (app.mapPath, app.tripCameFrom) }
        app.tripWaits = mapBefore.contains(where: \.isTrip)
        if app.page != .map { pageBefore = app.page }
        app.page = .map
        app.popToRoot()
        app.searching = false
        app.detent = .peek
    }

    func mapTapped(_ c: CLLocationCoordinate2D) {
        guard let pick = pickingOnMap else { return }
        let at = LatLon(c)
        guard at.inSwitzerland else { flash(Self.onlySwitzerland); return }
        // (another tap before the name came: that spot instead)
        spotTask?.cancel()
        isNamingSpot = true
        spotTask = Task { [weak self, places] in
            let asked = Task { try? await places.reverse(at) }
            let name = await Within.seconds(2) { await asked.value }
            guard let self, !Task.isCancelled, pickingOnMap == pick else { return asked.cancel() }
            let pin = Self.pin(at, title: name), place = pin.appPlace
            // (a slow network: it is set already, and called by its name once that is there)
            if name == nil { Task { [weak self] in if let name = await asked.value { self?.rename(pin, title: name) } } }
            switch pick {
            case .saved(let role): assign(role, place)
            case .trip(let end):
                // (both ends at one spot: that was said, and the map waits for another tap)
                guard set(end, to: place) else { return isNamingSpot = false }
                stopPicking()
                app?.planTripAgain()
            case .underWay:
                let picked = spotPicked
                stopPicking()
                picked?(place)
            }
            app?.detent = .half
        }
    }

    /// A place of the trip that was picked; nil is where you are, and no stop on the way. False, and said so, where both ends would be
    /// one spot.
    func set(_ end: TripEnd, to place: AppPlace?) -> Bool {
        guard let app else { return false }
        switch end {
        case .from:
            if let place { guard fill(start: true, with: place) else { return false } } else { app.from = nil }
            app.journeys.startPicked()
        case .to: guard let place, fill(start: false, with: place) else { return false }
        case .via(let i): if let place { app.journeys.vias.put(JourneyEnd(place), at: i) } else { app.journeys.vias.drop(at: i) }
        }
        return true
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
