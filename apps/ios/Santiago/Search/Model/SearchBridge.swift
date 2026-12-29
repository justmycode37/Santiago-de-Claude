import Foundation

/// The search's results, the app's shared `AppPlace` and what the history keeps of a place, turned into one another.

extension SearchResult {
    /// The result as the place the rest of the app (journeys, departures, the map) shares.
    var appPlace: AppPlace {
        var info = self.info
        info[PlaceInfo.kind] = kind.rawValue
        info[PlaceInfo.origin] = origin.rawValue
        if let osmID { info[PlaceInfo.osmID] = osmID }
        if let a = address, !a.isEmpty { info[PlaceInfo.address] = a }
        if let photo { info[PlaceInfo.image] = photo; if photoIsLogo { info[PlaceInfo.photoIsLogo] = "1" } }
        let appKind: AppPlace.Kind
        if origin == .pin { appKind = .pin }
        else if kind == .station || (kanteID?.hasPrefix("st:") ?? false) { appKind = .stop }
        else if [.address, .city, .postcode].contains(kind) { appKind = .address }
        else { appKind = .poi }
        var place = AppPlace(
            id: id,
            name: title,
            ownName: ownName,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            coordinate: coordinate,
            kind: appKind,
            kanteID: kanteID,
            symbol: icon.symbol,
            category: category,
            info: info
        )
        place.isPublicStation = isPublicStation && appKind == .stop && info[PlaceInfo.kept] == nil
        return place
    }

    /// A place of the app as a row again (a pin on the map, an entry of the history).
    init(place p: AppPlace) {
        let kind = SearchKind(rawValue: p.info?[PlaceInfo.kind] ?? "") ??
            (p.kind == .stop ? .station : p.kind == .poi ? .other : .address)
        let origin = SearchOrigin(rawValue: p.info?[PlaceInfo.origin] ?? "") ??
            (p.kind == .pin ? .pin : p.kanteID != nil ? .kante : .place)
        self.init(
            id: p.id,
            title: p.name,
            ownName: p.ownName,
            subtitle: p.subtitle ?? "",
            kind: kind,
            origin: origin,
            position: LatLon(p.coordinate),
            kanteID: p.kanteID,
            osmID: p.info?[PlaceInfo.osmID]
        )
        info = (p.info ?? [:]).filter { ![
            PlaceInfo.kind,
            PlaceInfo.origin,
            PlaceInfo.osmID,
            PlaceInfo.address,
            PlaceInfo.photoIsLogo
        ].contains($0.key) }
        category = p.category
        address = p.info?[PlaceInfo.address]
        photo = p.info?[PlaceInfo.image]
        photoIsLogo = p.info?[PlaceInfo.photoIsLogo] == "1"
        iconOverride = p.origin == .pin ? SearchIcon(symbol: "mappin") : p.symbol.map { SearchIcon(symbol: $0) }
    }
}

nonisolated extension SearchResult {
    /// What the history keeps of the result.
    var historyPlace: HistoryPlace {
        HistoryPlace(
            title: title,
            ownName: ownName,
            sub: subtitle,
            kind: kind.rawValue,
            origin: origin.rawValue,
            lat: position.lat,
            lon: position.lon,
            kanteID: kanteID
        )
    }
}

extension AppPlace {
    /// Whether it is where the other is, too: a trip needs two different ends (apps/web/src/geo.ts `sameEnds`).
    func isSameEnd(as o: AppPlace?) -> Bool {
        guard let o else { return false }
        if let a = kanteID, let b = o.kanteID, a == b || (a.hasPrefix("st:") && b.hasPrefix("st:")) { return a == b }
        return LatLon(coordinate).metres(to: LatLon(o.coordinate)) < 25
    }

    var origin: SearchOrigin? { SearchOrigin(rawValue: info?[PlaceInfo.origin] ?? "") }

    /// What the history and the saved places keep of it; nil for the current position.
    var historyPlace: HistoryPlace? {
        guard kind != .currentLocation, kind != .event else { return nil }
        let k = info?[PlaceInfo.kind] ?? (kind == .stop ? "station" : kind == .poi ? "other" : "address")
        let o = info?[PlaceInfo.origin] ?? (kind == .pin ? "pin" : kanteID != nil ? "kante" : "place")
        return HistoryPlace(
            title: name,
            ownName: ownName,
            sub: subtitle ?? "",
            kind: k,
            origin: o,
            lat: latitude,
            lon: longitude,
            kanteID: kanteID
        )
    }

    /// Its icon: the symbol it carries, or that of its kind.
    var searchIcon: SearchIcon {
        let kind = SearchKind(rawValue: info?[PlaceInfo.kind] ?? "") ?? .other
        return SearchIcon(symbol: symbol ?? kind.icon.symbol)
    }

    var photoURL: URL? { info?[PlaceInfo.image].flatMap(URL.init(string:)) }
}

nonisolated extension HistoryPlace {
    /// A kept place as a row, to open again.
    var searchResult: SearchResult {
        var r = SearchResult(title: title, ownName: ownName, subtitle: sub, kind: SearchKind(rawValue: kind) ?? .other,
                             origin: SearchOrigin(rawValue: origin) ?? .gazetteer, position: position, kanteID: kanteID)
        if r.origin == .pin { r.iconOverride = SearchIcon(symbol: "mappin") }
        r.info[PlaceInfo.kept] = "1"
        return r
    }
}
