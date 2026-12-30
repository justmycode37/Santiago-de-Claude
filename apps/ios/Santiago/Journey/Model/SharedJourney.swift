import CoreLocation
import Foundation

// A journey as a link or a saved entry holds it (apps/web/src/shared-journey.ts): both ends, the vias, the time asked for and
// the exact rides, so it can be found again. Standalone records go through `validated()`. Rust checks the records in a saved book.

/// One end of a trip, or its via: what it is called and where it is.
nonisolated struct JourneyEnd: Hashable, Codable, Sendable {
    var title: String
    var subtitle: String?
    var latitude: Double
    var longitude: Double
    /// The engine's id ("st:…" for a station).
    var kanteID: String?
    /// Kept only while planning from fresh results. A saved trip or a link never grants this.
    var isPublicStation = false
    private enum CodingKeys: String, CodingKey { case title, subtitle, latitude, longitude, kanteID }

    private struct StationEvidence: Encodable {
        var id: String, attested: Bool
        let saved = false
        init(_ place: JourneyEnd) {
            id = place.kanteID ?? ""
            attested = place.isPublicStation
        }
    }

    private struct Selection: Encodable {
        let evidence = "station", intent = "select"
        var from: StationEvidence, to: StationEvidence
        let via: [StationEvidence] = []
    }

    func publicStart(to end: JourneyEnd) -> String? {
        let selection = Selection(from: StationEvidence(self), to: StationEvidence(end))
        return Rules.ask(.privacy, ["selection": selection]) == true ? kanteID : nil
    }

    init(title: String, subtitle: String? = nil, latitude: Double, longitude: Double, kanteID: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.latitude = latitude
        self.longitude = longitude
        self.kanteID = kanteID
    }

    init(title: String, subtitle: String? = nil, at c: CLLocationCoordinate2D, kanteID: String? = nil) {
        self.init(title: title, subtitle: subtitle, latitude: c.latitude, longitude: c.longitude, kanteID: kanteID)
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    /// Its station's id, when it is a station.
    var station: String? { kanteID.flatMap { $0.hasPrefix("st:") ? $0 : nil } }

    /// Whether two ends are one place: the same station, the same place of the engine, or less than 25 m apart.
    func isSame(as o: JourneyEnd) -> Bool {
        if let a = station, let b = o.station { return a == b }
        if let id = kanteID, !id.isEmpty, id == o.kanteID { return true }
        return GuidanceMath.distance(coordinate, o.coordinate) < 25
    }

    /// Less than about 10 m apart (`near` of apps/web/src/saved-places.ts).
    func isNear(_ o: JourneyEnd) -> Bool {
        abs(latitude - o.latitude) < 1e-4 && abs(longitude - o.longitude) < 1e-4
    }

    var ref: Kante_V1_PlaceRef {
        var r = Kante_V1_PlaceRef()
        r.pos = Kante_V1_Coord(coordinate)
        if let station { r.id = station }
        return r
    }

    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && latitude.isFinite && longitude.isFinite
            && abs(latitude) <= 90 && abs(longitude) <= 180
    }

    /// The names the app gives an end that is where the traveller is, not a place.
    static let yourLocation = "Your location", mapCentre = "Map centre"
    static let sharedStart = "Shared start", sharedDestination = "Shared destination"
    /// These names are kept and sent in English and shown in the language of the app; a place's own name stays as it is.
    static func shown(_ title: String) -> String {
        switch title {
        case yourLocation, "My location": return String(localized: "Your location")
        case mapCentre: return String(localized: "Map centre")
        case sharedStart: return String(localized: "Shared start")
        case sharedDestination: return String(localized: "Shared destination")
        default: return title
        }
    }
    /// "Your location" is the reader's own in a link.
    var isSenders: Bool { title == Self.yourLocation || title == Self.mapCentre || title == "My location" }
}

/// A stop on the way: the trip goes through it, and stays at least `stayS` seconds.
nonisolated struct JourneyVia: Hashable, Sendable {
    var place: JourneyEnd
    var stayS: Int
    /// The vias after it, in their order (none of them has its own): whatever passes a via on passes them all.
    private(set) var more: [JourneyVia] = []
    /// As many as the engine takes, and the longest they may be stayed at together.
    static let most = 3, longestStay = 43_200

    init(place: JourneyEnd, stayS: Int) {
        (self.place, self.stayS) = (place, stayS)
    }

    /// These as one, the first with the others after it; nil for none.
    static func chain(_ vias: [JourneyVia]) -> JourneyVia? {
        let bare = vias.map { JourneyVia(place: $0.place, stayS: $0.stayS) }
        guard var first = bare.first else { return nil }
        first.more = Array(bare.dropFirst())
        return first
    }
    /// It and those after it, each with the ones after itself.
    var all: [JourneyVia] {
        var out = [self]
        for i in more.indices {
            var v = more[i]
            v.more = Array(more[(i + 1)...])
            out.append(v)
        }
        return out
    }
    /// Which it is of the trip's, counted from the last (1): it stays that as those behind the traveller go.
    var number: Int { more.count + 1 }
    /// The one of that number.
    func numbered(_ n: Int) -> JourneyVia? {
        (1 ... number).contains(n) ? all[number - n] : nil
    }
    /// It with every name through `named`.
    func renamed(_ named: (JourneyEnd) -> JourneyEnd) -> JourneyVia {
        var v = self
        v.place = named(place)
        v.more = more.map { $0.renamed(named) }
        return v
    }
    /// It without what its places are called: a name makes no other trip.
    var unnamed: JourneyVia { renamed { var end = $0; end.title = ""; end.subtitle = nil; return end } }

    var isValid: Bool {
        let vias = all
        return vias.count <= Self.most && vias
            .allSatisfy { $0.place.isValid && (0 ... Self.longestStay).contains($0.stayS) }
            && vias.reduce(0) { $0 + $1.stayS } <= Self.longestStay
    }

    /// The stays offered, in seconds: none to three hours, and the one of a link where it is another. `room`: what the other vias leave of the
    /// longest there may be in all.
    static func stays(with own: Int? = nil, room: Int = longestStay) -> [Int] {
        let all = [0, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180].map { $0 * 60 }.filter { $0 <= room }
        return own.map { all.contains($0) ? all : (all + [$0]).sorted() } ?? all
    }
    /// "No stay", "30 min"; on the chip "Stay 30 min".
    static func stayText(_ s: Int, chip: Bool = false) -> String {
        let time = SwissTime.shortDuration(s)
        return s <= 0 ? String(localized: "No stay") : chip ? String(localized: "Stay \(time)") : time
    }
}

nonisolated extension JourneyVia: Codable {
    private enum Key: String, CodingKey { case place, stayS, more }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(place: try c.decode(JourneyEnd.self, forKey: .place), stayS: try c.decode(Int.self, forKey: .stayS))
        // (kept by a version that knew one via only: none)
        more = try c.decodeIfPresent([JourneyVia].self, forKey: .more)?.map { JourneyVia(
            place: $0.place,
            stayS: $0.stayS
        ) } ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(place, forKey: .place)
        try c.encode(stayS, forKey: .stayS)
        if !more.isEmpty { try c.encode(more, forKey: .more) }
    }
}

nonisolated struct SharedJourney: Hashable, Sendable {
    var from: JourneyEnd
    var to: JourneyEnd
    var arriveBy: Bool
    /// The time asked for, Unix seconds.
    var at: Int
    /// `Journey.ridesKey`; "" on foot.
    var rides: String
    var rideKeys: [String] { rides.split(separator: " ").map(String.init) }
    var description: String?
    /// The first via, with those after it.
    var via: JourneyVia?

    /// The latest time taken: 2100, long before the engine's times end (a search goes on from it).
    private static let latest = 4_102_444_800

    /// It as the app takes it, or nil when it is no journey (or its rides are named as they were before December 2026); the distances of the sender's search are left out.
    func validated() -> SharedJourney? {
        guard from.isValid, to.isValid, (0 ... Self.latest).contains(at), via?.isValid != false,
              rideKeys.allSatisfy({ $0.hasPrefix("st:") }) else { return nil }
        func clean(_ e: JourneyEnd) -> JourneyEnd {
            var e = e; e.subtitle = Self.withoutDistance(e.subtitle); return e
        }
        var s = self
        s.from = clean(from)
        s.to = clean(to)
        s.via = via?.renamed(clean)
        if s.description?.isEmpty == true { s.description = nil }
        return s
    }

    /// "Restaurant · 620 m · Spitalgasse 4" → "Restaurant · Spitalgasse 4": how far it was from the sender.
    static func withoutDistance(_ sub: String?) -> String? {
        guard let sub else { return nil }
        let kept = sub.components(separatedBy: " · ")
            .filter { $0.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/\d+(?:[.,']\d+)*\s?k?m/#) == nil }
        let out = kept.joined(separator: " · ")
        return out.isEmpty ? nil : out
    }

    /// It for whoever opens it, to whom "Your location" is their own: the stop it boards or gets off at instead.
    func namedForAll(board: JourneyEnd? = nil, alight: JourneyEnd? = nil) -> SharedJourney {
        var s = self
        if from.isSenders { s.from = board ?? { var e = from; e.title = JourneyEnd.sharedStart; return e }() }
        if to.isSenders { s.to = alight ?? { var e = to; e.title = JourneyEnd.sharedDestination; return e }() }
        return s
    }

    /// The time to plan for, to the whole minute that keeps it.
    var query: JourneyTimeQuery {
        let t = Double(at) / 60
        return JourneyTimeQuery(
            arriveBy: arriveBy,
            date: Date(timeIntervalSince1970: (arriveBy ? t.rounded(.up) : t.rounded(.down)) * 60)
        )
    }

    // MARK: Links

    static let webApp = SharedPlace.webApp

    /// A preview path only on our engine. A fragment carries the complete trip when there are points on the map.
    static func previewKey(_ url: URL) -> String? {
        Rules.ask(.incoming, ["preview": ["url": url.absoluteString, "server": OwnServer.address]])
    }

    static func isLink(_ url: URL) -> Bool {
        IncomingLink.read(url)?.kind == "journey"
    }

    /// The short link, made on this device. A walk between pins stays in the website's fragment.
    var link: URL? {
        Rules.ask(.share, ["send": ["trip": LinkTrip(self)]], as: String.self)
            .flatMap { URL(string: ($0.hasPrefix("/") ? OwnServer.address : Self.webApp) + $0) }
    }
}

/// What a link says of a journey (docs/shared-trips.md), as the rules have it: no names but in an old one.
nonisolated struct LinkTrip: Codable, Hashable, Sendable {
    struct End: Codable, Hashable, Sendable {
        var id: String?, lat: Double?, lon: Double?, title: String?
        /// Of a via, in seconds.
        var stay: Int?
    }
    var from: End, to: End, via: [End]
    /// nil: an old link does not say which.
    var rides: String?
    var at: Int, arriveBy: Bool

    private enum CodingKeys: String, CodingKey { case from, to, via, rides, at, arriveBy = "arrive_by" }

    init(_ s: SharedJourney) {
        func end(_ e: JourneyEnd, stay: Int? = nil) -> End {
            e.station.map { End(id: $0, stay: stay) } ?? End(lat: e.latitude, lon: e.longitude, stay: stay)
        }
        (from, to, via) = (end(s.from), end(s.to), (s.via?.all ?? []).map { end($0.place, stay: $0.stayS) })
        (rides, at, arriveBy) = (s.rides, s.at, s.arriveBy)
    }

    /// nil where it cannot be read.
    init?(link url: URL, now: Date) {
        struct Read: Encodable { var link: String, now: UInt32 }
        guard let target = IncomingLink.read(url), target.kind == "journey", let link = target.id,
              let trip = Rules.ask(
                  .share,
                  ["read": Read(link: link, now: now.kanteSeconds)],
                  as: LinkTrip.self
              ) else { return nil }
        self = trip
    }

    /// The journey, with the names its places have by now: all asked for side by side.
    func journey(_ reverse: @escaping @Sendable (Kante_V1_ReverseRequest) async throws -> Kante_V1_Place) async throws
        -> SharedJourney?
    {
        async let from = from.place(or: JourneyEnd.sharedStart, reverse),
                  to = to.place(or: JourneyEnd.sharedDestination, reverse)
        let vias = try await withThrowingTaskGroup(of: (Int, JourneyVia).self) { group in
            for (i, v) in via.enumerated() { group.addTask {
                (i, JourneyVia(place: try await v.place(or: OwnName.pin.english, reverse), stayS: v.stay ?? 0))
            } }
            return try await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return SharedJourney(
            from: try await from,
            to: try await to,
            arriveBy: arriveBy,
            at: at,
            rides: rides ?? "",
            via: .chain(vias)
        ).validated()?.namedForAll()
    }
}

nonisolated extension LinkTrip.End {
    /// - Parameter name: for a point where nothing is known to stand
    fileprivate func place(
        or name: String,
        _ reverse: @Sendable (Kante_V1_ReverseRequest) async throws -> Kante_V1_Place
    ) async throws -> JourneyEnd {
        let point = CLLocationCoordinate2D(latitude: lat ?? 0, longitude: lon ?? 0)
        if let title { return JourneyEnd(title: title, at: point, kanteID: id) }
        if let id {
            let p = try await reverse(.with { $0.station = id })
            return JourneyEnd(title: p.name, at: p.pos.coordinate, kanteID: id)
        }
        // A point already has its position. Its label may be missing from the phone.
        let p = try? await reverse(.with { $0.pos = Kante_V1_Coord(point) })
        try Task.checkCancellation()
        return JourneyEnd(title: p?.nameAtPoint ?? name, at: point)
    }
}

// MARK: - On the device

nonisolated extension SharedJourney: Codable {
    private enum Key: String, CodingKey { case from, to, arriveBy, at, rides, description, via }

    static func decodeFields(_ decoder: Decoder) throws -> SharedJourney {
        let c = try decoder.container(keyedBy: Key.self)
        return SharedJourney(
            from: try c.decode(JourneyEnd.self, forKey: .from),
            to: try c.decode(JourneyEnd.self, forKey: .to),
            arriveBy: try c.decode(Bool.self, forKey: .arriveBy),
            at: try c.decode(Int.self, forKey: .at),
            rides: try c.decode(String.self, forKey: .rides),
            description: try c.decodeIfPresent(String.self, forKey: .description),
            via: try c.decodeIfPresent(JourneyVia.self, forKey: .via)
        )
    }

    init(from decoder: Decoder) throws {
        let s = try Self.decodeFields(decoder)
        guard let v = s.validated() else { throw DecodingError.dataCorrupted(.init(
            codingPath: decoder.codingPath,
            debugDescription: "no journey"
        )) }
        self = v
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(from, forKey: .from)
        try c.encode(to, forKey: .to)
        try c.encode(arriveBy, forKey: .arriveBy)
        try c.encode(at, forKey: .at)
        try c.encode(rides, forKey: .rides)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(via, forKey: .via)
    }
}
