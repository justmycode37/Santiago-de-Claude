import Foundation

/// What a place's card shows beyond its name: open now and the week's hours, phone, website, what it serves, wheelchair
/// access, a photo. Use the local record, leaving unavailable fields empty.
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
    static func from(place: AppPlace) -> PlaceDetails {
        var d = from(info: place.info ?? [:])
        d.category = place.category ?? ""
        d.address = place.info?[PlaceInfo.address] ?? ""
        return d
    }
}
