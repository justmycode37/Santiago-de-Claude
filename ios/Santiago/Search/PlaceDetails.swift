import Foundation

/// What a place's card shows beyond its name: open now and the week's hours, phone, website, what it serves, wheelchair
/// access, a photo. From what the row already knows, then from OpenStreetMap's tags and Wikidata (the web's osmDetails()
/// in src/places.ts; the optional Google source is not ported). Every part may be empty: the card leaves those out.
nonisolated struct PlaceDetails: Sendable, Equatable {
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

    static let wheelchairWords = ["yes": "Wheelchair accessible", "limited": "Partly wheelchair accessible", "no": "Not wheelchair accessible"]

    /// The details from what the place's own info says, without a request.
    static func from(info: [String: String], now: OpeningHours.WallClock = .init(Date())) -> PlaceDetails {
        let hours = info[PlaceInfo.openingHours]
        let lines = OpeningHours.weekLines(hours)
        var d = PlaceDetails()
        d.open = OpeningHours.openState(hours, now: now)
        d.weekLines = lines
        d.hoursText = lines.isEmpty ? (hours ?? "") : ""
        d.phone = info[PlaceInfo.phone] ?? ""
        let site = info[PlaceInfo.website] ?? ""
        d.website = site.isEmpty ? "" : (site.hasPrefix("http://") || site.hasPrefix("https://") ? site : "https://" + site)
        if let c = info[PlaceInfo.cuisine], !c.isEmpty {
            d.summary = c.prefix(1).uppercased() + c.dropFirst()
        } else if let diet = info[PlaceInfo.diet], !diet.isEmpty {
            d.summary = diet
        }
        d.wheelchair = wheelchairWords[info[PlaceInfo.wheelchair] ?? ""] ?? ""
        d.photo = info[PlaceInfo.image].flatMap { $0.isEmpty ? nil : $0 }
        d.photoIsLogo = d.photo != nil && info[PlaceInfo.photoIsLogo] == "1"
        return d
    }

    /// The details once OpenStreetMap's tags (a place found by name) or Wikidata's photo (the engine's places) are in.
    @concurrent static func load(info known: [String: String]) async -> PlaceDetails {
        var info = known
        if let id = info[PlaceInfo.osmID], PlaceEnrichment.osmParts(id) != nil {
            let tags = await PlaceEnrichment.tags(for: [id])
            if let t = tags[id] {
                // what the row knew stays; the tags fill what it did not
                var row = SearchResult(title: "", kind: .other, origin: .place, position: LatLon(lat: 0, lon: 0), osmID: id)
                row.info = info
                let found = PlaceEnrichment.apply(t, to: row)
                for (k, v) in found.info where info[k] == nil || info[k]!.isEmpty { info[k] = v }
                if info[PlaceInfo.image] == nil, let photo = found.photo { info[PlaceInfo.image] = photo }
            }
        } else if info[PlaceInfo.image] == nil, let q = info[PlaceInfo.wikidata] {
            if let url = await PlaceEnrichment.wikidataImages([(q, "P18")])["\(q):P18"] { info[PlaceInfo.image] = url; info[PlaceInfo.photoIsLogo] = nil }
        }
        return from(info: info)
    }
}
