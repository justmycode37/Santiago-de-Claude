import Foundation

/// What a place's card shows beyond its name: open now and the week's hours, phone, website, what it serves, wheelchair
/// access, a photo. From what the row already knows, then from OpenStreetMap's tags and Wikidata (the web's details()
/// in apps/web/src/places.ts). Every part may be empty: the card leaves those out.
nonisolated struct PlaceDetails: Sendable, Equatable {
    /// What it is and where, when the engine told it of a place kept by its name only.
    var category = ""
    var address = ""
    var open: OpeningHours.State?
    /// "Monday: 08:00–18:30", … and after them the public holidays where the place names them.
    var weekLines: [String] = []
    /// The hours as mapped, when `weekLines` could not be written from them.
    var hoursText = ""
    var phone = ""
    var website = ""
    var summary = ""
    var wheelchair = ""
    var photo: String?
    var photoIsLogo = false
    /// What the places on the map say besides: "Free", "Eurokey", "Baby changing"; and what has a row of its own.
    var facts: [String] = []
    var fee = "", floor = "", about = "", runBy = "", source = ""

    static let wheelchairWords = [
        "yes": "Wheelchair accessible",
        "limited": "Partly wheelchair accessible",
        "no": "Not wheelchair accessible"
    ]

    /// The details from what the place's own info says, without a request.
    static func from(info: [String: String], now: OpeningHours.WallClock = .init(AppClock.now)) -> PlaceDetails {
        let hours = info[PlaceInfo.openingHours]
        let lines = OpeningHours.weekLines(hours)
        var d = PlaceDetails()
        d.open = OpeningHours.openState(hours, now: now)
        d.weekLines = lines
        d.hoursText = lines.isEmpty ? (hours ?? "") : ""
        d.phone = ContactText.first(info[PlaceInfo.phone])
        d.website = ContactText.withScheme(ContactText.first(info[PlaceInfo.website]))
        if let c = info[PlaceInfo.cuisine], !c.isEmpty { d.summary = c.prefix(1).uppercased() + c.dropFirst() }
        d.wheelchair = wheelchairWords[info[PlaceInfo.wheelchair] ?? ""] ?? ""
        d.facts = (info[PlaceInfo.facts] ?? "").split(separator: "\n").map(String.init)
        (d.fee, d.floor, d.about) = (
            info[PlaceInfo.fee] ?? "",
            PlaceNotes.floors(info[PlaceInfo.floor] ?? ""),
            info[PlaceInfo.about] ?? ""
        )
        if !lines.isEmpty { d.about = PlaceNotes.withoutHours(d.about) }
        (d.runBy, d.source) = (info[PlaceInfo.runBy] ?? "", info[PlaceInfo.source] ?? "")
        if let photo = info[PlaceInfo.image],
           !photo.isEmpty { d.photo = photo; d.photoIsLogo = info[PlaceInfo.photoIsLogo] == "1" }
        else if let logo = info[PlaceInfo.logo], !logo.isEmpty { d.photo = logo; d.photoIsLogo = true }
        return d
    }

    /// Nothing was found out about the place.
    var isBare: Bool { phone.isEmpty && website.isEmpty && hoursText.isEmpty && weekLines.isEmpty && photo == nil }
}

nonisolated extension PlaceSearch {
    static let samePlaceM = 150.0

    /// A place of the history or the saved ones is kept by its name, its point and perhaps its engine id only; the engine may
    /// also give a row without its record. A place of the map or online has what is known of it, also when that is nothing.
    static func isKeptByName(_ p: AppPlace) -> Bool {
        guard p.kind == .poi else { return false }
        let info = p.info ?? [:]
        if info[PlaceInfo.kept] != nil { return true }
        guard info[PlaceInfo.origin].map({ $0 == SearchOrigin.kante.rawValue }) ?? true else { return false }
        let about: Set<String> = [PlaceInfo.kind, PlaceInfo.origin, PlaceInfo.address]
        return info.keys.allSatisfy { about.contains($0) }
    }

    /// The engine's record of such a place: by its id, else the nearest of its name.
    private func lookUp(_ p: AppPlace) async -> SearchResult? {
        guard engine.isAvailable else { return nil }
        let at = LatLon(lat: p.latitude, lon: p.longitude)
        let area = SearchArea(west: at.lon - 0.003, south: at.lat - 0.002, east: at.lon + 0.003, north: at.lat + 0.002)
        guard let near = try? await engineByName(p.ownName?.english ?? p.name, center: at, origin: at, area: area)
        else { return nil }
        if let id = p.kanteID, let same = near.first(where: { $0.kanteID == id }) { return same }
        let name = Folding.fold(p.name)
        return Self.nearestFirst(
            near.filter { Folding.fold($0.title) == name && at.metres(to: $0.position) < Self.samePlaceM },
            from: at
        ).first
    }

    /// What the card shows of a place, with what the engine, OpenStreetMap and Wikidata add.
    @concurrent func details(of p: AppPlace) async -> PlaceDetails {
        var info = p.info ?? [:], category = p.category ?? "", address = info[PlaceInfo.address] ?? ""
        let kept = Self.isKeptByName(p) ? await lookUp(p) : nil
        if let kept {
            info.merge(kept.info) { _, new in new }
            info[PlaceInfo.image] = kept.photo
            if let c = kept.category, !c.isEmpty { category = c }
            if address.isEmpty { address = kept.address ?? "" }
        }
        if let id = info[PlaceInfo.osmID], PlaceEnrichment.osmParts(id) != nil {
            // what the row knew stays; the tags fill what it did not
            let row = SearchResult(
                title: p.name,
                ownName: p.ownName,
                kind: .other,
                origin: .place,
                position: LatLon(lat: p.latitude, lon: p.longitude),
                osmID: id
            )
            if let found = await enrich([row]).first {
                for key in [
                    PlaceInfo.openingHours,
                    PlaceInfo.website,
                    PlaceInfo.phone,
                    PlaceInfo.wheelchair,
                    PlaceInfo.image
                ] where (info[key] ?? "").isEmpty {
                    info[key] = found.info[key]
                }
            }
        } else if (info[PlaceInfo.image] ?? "").isEmpty, !engine.hasPictures {
            if let q = info[PlaceInfo.wikidata], let url = await wikidataImages([(q, "P18")])["\(q):P18"] {
                info[PlaceInfo.image] = url
                info[PlaceInfo.photoIsLogo] = nil
            } else if kept != nil, (info[PlaceInfo.logo] ?? "").isEmpty, let q = info[PlaceInfo.brandWikidata] {
                info[PlaceInfo.logo] = await wikidataImages([(q, "P154")])["\(q):P154"]
            }
        }
        var d = PlaceDetails.from(info: info)
        d.category = category
        d.address = address
        return d
    }

    /// `details`, and once more when the engine is ready, for a place to look up that it could not answer for yet.
    func showDetails(of p: AppPlace, show: @MainActor (PlaceDetails) -> Void) async {
        let early = Self.isKeptByName(p) && engine.knownMeta == nil
        let d = await details(of: p)
        await show(d)
        guard early, d.isBare else { return }
        while !Task.isCancelled, await engine.ready() == nil { try? await Within.sleep(KanteClient.retryS) }
        if !Task.isCancelled { await show(await details(of: p)) }
    }
}
