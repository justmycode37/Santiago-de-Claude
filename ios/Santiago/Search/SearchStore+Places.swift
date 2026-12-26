import CoreLocation
import MapKit
import SwiftUI

/// Places shown on the map as a list with pins: a category's best ones, the places a typed search found, one place's card, and
/// a spot pressed on the map (src/app/categories.ts, search-pins.ts, pins.ts).
extension SearchStore {
    // MARK: The pin of a card

    /// The card of `r` is on show: its pin is the one lifted, and the only one unless a list is open.
    func cardOpened(_ r: SearchResult) {
        selectedID = r.id
        if let l = list, l.places.contains(where: { $0.id == r.id }) { pins = l.places } else { pins = [r] }
    }

    func cardClosed(id: String) {
        guard selectedID == id else { return }
        clearPins()
    }

    func clearPins() {
        selectedID = nil
        pins = list?.places ?? []
        startPlaces = nil
    }

    /// The pins as the map shows them: those to choose the trip's start from while they are there, else none while a trip has it, so that they do not lie on its route; they are back with the list.
    var mapPins: [SearchResult] {
        if let startPlaces { return startPlaces.places }
        for route in app?.path.reversed() ?? [] {
            switch route {
            case .place: return pins
            case .journeys, .journeyDetail, .tracking, .station3DWalk: return []
            default: continue
            }
        }
        return pins
    }

    // MARK: Lists

    /// A category: its best places in the part of the map in view, with their pins.
    func open(_ c: SearchCategory) {
        history.record(.category(HistoryCategory(key: c.key, label: c.label, query: c.key.hasPrefix("q:") ? c.query : nil)))
        setQuery("")
        page = nil
        if c.opensEvents { app?.open(.languageCourses); return }
        if c.opensHikes { return ofAddon(isOn: offersHikes, keepsPlan: true) { _ in app?.open(.outdoor(.hikes)) } }
        if c.opensSkiDay { return ofAddon(isOn: openSkiDay != nil) { openSkiDay?($0) } }
        load(c)
    }

    /// A list of an add-on's, in place of the trip that is open; while the add-on is off, where it is switched on.
    /// - Parameter keepsPlan: the trip's start, vias and time are for what is found there (`JourneyStore.putAside`)
    private func ofAddon(isOn: Bool, keepsPlan: Bool = false, _ open: (_ from: AppPlace?) -> Void) {
        guard let app, isOn else { app?.openSettings(at: .addons); return }
        let from = app.from
        if app.isTripOpen, !keepsPlan { app.closeTrip() }
        app.popToRoot()
        open(from)
    }

    /// The category's places around the middle of the map, or (`inView`) only those in the part of it in view (`loadCategory`). Until they are
    /// found, the map stays as it is.
    func load(_ c: SearchCategory, inView: Bool = false) {
        guard c.query != nil else { return }
        if !inView {
            closeList()
            app?.popToRoot()
            app?.searching = false
        }
        let id = startList(), search = makeSession(.to)
        finding = c
        flash(PlaceList.finding(c), .hint, seconds: 8)
        listTask = Task { [weak self] in
            let answer = await search.best(of: c, inView: inView)
            guard let self, id == listID else { return }
            (finding, listTask) = (nil, nil)
            if answer.places.isEmpty { return flash(PlaceList.nothing(of: c, answered: answer.answered, isOnline: isOnline)) }
            closeNotice()
            show(PlaceList(title: c.label, text: c.query ?? "", category: c, places: answer.places, openNow: answer.openNow), fit: !inView)
            if let better = await search.better(answer, of: c), id == listID { update(better) }
        }
    }

    /// What the row over the results says that shows their places on the map; nil without one.
    var showPlacesText: String? {
        assigning != nil || typedCategory != nil ? nil : PlaceList.rowText(results: session.results, category: session.placeCategory, field: field)
    }

    /// The typed search's places on the map: as a list, or for the trip's start as pins alone, one of which is it (`showPlacesOnMap`).
    func showPlaces() {
        let q = typed, found = session.places
        guard !found.isEmpty else { return }
        if field == .from {
            leaveSearch()
            startPlaces = StartPlaces(text: q, places: found)
            return
        }
        let l = PlaceList(title: session.placeCategory ?? "“\(q)”", text: q, places: found, openNow: PlaceSearch.splitOpenNow(q).openNow)
        setQuery("")
        show(l, id: startList())
    }

    /// A pin of `startPlaces` is tapped: the trip starts there. (Refused where it ends there: they stay, for another.)
    func pickStart(_ r: SearchResult) {
        guard set(.from, to: r.appPlace) else { return }
        clearPins()
        app?.planTripAgain()
        showStart(r.appPlace)
    }

    /// The map was moved by hand.
    func mapMovedByHand() { if list != nil || startPlaces != nil, !areaOffered { areaOffered = true } }

    /// "Search this area": what the list or the pins show, in the part of the map in view now.
    func searchArea() {
        areaOffered = false
        let isStart = startPlaces != nil
        if !isStart, let c = list?.category { return load(c, inView: true) }
        guard let text = startPlaces?.text ?? list?.text else { return }
        let id = startList(), search = makeSession(isStart ? .from : .to)
        listTask = Task { [weak self] in
            let found = await search.searchArea(text)
            guard let self, id == listID else { return }
            listTask = nil
            guard isStart == (startPlaces != nil) else { return }
            guard let found, !found.places.isEmpty else { return flash(PlaceList.nothingInArea(text)) }
            if isStart { startPlaces?.places = found.places; return }
            show(PlaceList(title: search.placeCategory ?? "“\(text)”", text: text, places: found.places, openNow: found.openNow), fit: false, id: id)
        }
    }

    /// What is open in the sheet, as the search bar says it (`openPanel`): the category, what was typed for the list, or the place that was found.
    var openName: String? {
        if let c = list?.category ?? finding { return SearchWords.string(c.label) }
        if let list { return list.text }
        if case .place(let p) = app?.inSheet { return p.name }
        if app?.showsCourses == true { return String(localized: "Language courses") }
        if app?.path.contains(where: { $0 == .outdoor(.hikes) || $0.isHike }) == true { return String(localized: "Hikes") }
        return nil
    }

    /// The list this is one of.
    func list(with place: AppPlace) -> PlaceList? { list.flatMap { l in l.places.contains { $0.id == place.id } ? l : nil } }

    func closeList() {
        startList()
        list = nil
        areaOffered = false
        clearPins()
    }

    /// Another list, or none, is wanted from now on: not the one that is still being looked for.
    @discardableResult
    func startList() -> Int {
        listTask?.cancel()
        listTask = nil
        listID += 1
        if finding != nil { finding = nil; closeNotice() }
        return listID
    }

    /// Shows a list and its pins; with an `id`, photos and hours its places lack are looked up and join it.
    private func show(_ l: PlaceList, fit shouldFit: Bool = true, id: Int? = nil) {
        let found = l.found
        list = l
        areaOffered = false
        clearPins()
        if let app { app.path = app.pages } // (a page opened meanwhile stays over it)
        app?.searching = false
        app?.detent = .mid
        if shouldFit { fit(PlaceList.toFit(l.places, view: context.view)) }
        guard let id, places.wantsDetails(found) else { return }
        Task { [weak self, places] in
            let more = await places.enrich(found)
            if let self, id == listID { update(PlaceList.adding(more, to: found)) }
        }
    }

    private func update(_ found: [SearchResult]) {
        guard var l = list else { return }
        let was = Set(l.places.map(\.id))
        l.update(found)
        list = l
        // (an open card keeps its pin, also when it is not one of the list's)
        if selectedID.map(was.contains) ?? true { pins = l.places }
    }

    /// "Open now" of the list, switched on or off; the pins go with the rows.
    func showOpenOnly(_ on: Bool) {
        guard list != nil else { return }
        list?.openNow = on
        if selectedID == nil { pins = list?.places ?? [] }
    }

    // MARK: The map

    /// Moves the map to a place, only when it is not in the part you see with the card over its pin (src/app/place-sheet.ts `reveal`).
    func reveal(_ at: LatLon) {
        app?.map.reveal(at.coordinate, zoom: 15.5)
    }

    /// "Departures": the board of the stop nearest to you, or to the middle of the map while the app does not know where you are.
    func openNearestDepartures() {
        guard let app, let stops = app.stops else { return }
        let me = app.location.location?.coordinate
        Task { [weak self] in
            guard let near = await stops.nearestStops(to: me ?? app.map.center, count: 1).first else {
                self?.flash(me == nil ? String(localized: "No stop within 1 km of the map’s centre.") : String(localized: "No stop within 1 km of you."))
                return
            }
            self?.openDepartures(near.place)
        }
    }

    func openDepartures(_ stop: AppPlace) {
        app?.open(.departures(stop))
    }

    /// A departure's vehicle: its card, from which the map comes back to where it is now.
    func openVehicle(_ key: String) {
        mapReturn?.keep(for: key)
        app?.open(.vehicle(key), overCard: true)
    }

    /// Shows the places: the camera takes them all in.
    func fit(_ places: [SearchResult]) { if !places.isEmpty { app?.map.fit(places.map(\.coordinate), maxZoom: 16) } }

    static var onlySwitzerland: String { String(localized: "Pins can only be placed in Switzerland.") }

    /// What a pin is called until what stands there is known.
    static var pinName: String { String(localized: "Dropped pin") }

    static func pin(_ at: LatLon, title: String? = nil) -> SearchResult {
        SearchResult(id: String(format: "pin:%.5f,%.5f", at.lat, at.lon), title: title ?? "", ownName: title == nil ? .pin : nil, kind: .address, origin: .pin, position: at)
    }

    /// Long-press on the map: what can be done with that spot.
    func pressed(at c: CLLocationCoordinate2D) {
        let at = LatLon(c)
        guard at.inSwitzerland, pickingOnMap == nil else { return }
        app?.open(.pinMenu(Self.pin(at).appPlace))
    }

    /// The spot is where the trip starts, where it goes, or a stop on the way: at once, and named by what stands there once that is known
    /// (`dropPin` in src/app/pins.ts).
    func drop(_ pin: AppPlace, as end: SearchField) {
        app?.closeMapCard()
        isMoreVia = end == .via
        guard set(end, to: pin) else { return }
        clearPins()
        if app?.isTripOpen == true { app?.planTripAgain() } else { app?.open(.journeys) }
        Task { [weak self, places] in
            if let name = try? await places.reverse(LatLon(pin.coordinate)) { self?.rename(pin, title: name) }
        }
    }

    private func rename(_ pin: AppPlace, title: String) {
        guard let app else { return }
        if app.to?.id == pin.id { app.to?.name = title }
        if app.from?.id == pin.id { app.from?.name = title }
        if let i = app.journeys.vias.firstIndex(where: { $0.place == JourneyEnd(pin) }) { app.journeys.vias[i].place.title = title }
    }
}
