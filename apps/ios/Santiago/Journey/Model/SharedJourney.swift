import CoreLocation
import Foundation

// A journey as a link or a saved entry holds it (apps/web/src/shared-journey.ts): both ends, the vias, the time asked for and
// the exact rides, so it can be found again. Everything read from outside goes through `validated()`.

/// One end of a trip, or its via: what it is called and where it is.
nonisolated struct JourneyEnd: Hashable, Codable, Sendable {
    var title: String
    var subtitle: String?
    var latitude: Double
    var longitude: Double
    /// The engine's id ("st:…" for a station).
    var kanteID: String?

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
        return OutsideModel.distanceM(coordinate, o.coordinate) < 25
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
    var unnamed: JourneyVia { renamed { JourneyEnd(
        title: "",
        latitude: $0.latitude,
        longitude: $0.longitude,
        kanteID: $0.kanteID
    ) } }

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
    /// The rides as `Journey.ridesKey`, or (from a "#r=" link) their short key; "" on foot.
    var rides: String
    var description: String?
    var options: Kante_V1_PlanOptions?
    /// The rides without the local ones to and from them (`Journey.coreKey`).
    var core: String?
    /// The first via, with those after it.
    var via: JourneyVia?

    /// The latest time taken: 2100, long before the engine's times end (a search goes on from it).
    private static let latest = 4_102_444_800

    /// It as the app takes it, or nil when it is no journey; the distances of the sender's search are left out.
    func validated() -> SharedJourney? {
        guard from.isValid, to.isValid, (0 ... Self.latest).contains(at), via?.isValid != false else { return nil }
        func clean(_ e: JourneyEnd) -> JourneyEnd {
            var e = e; e.subtitle = Self.withoutDistance(e.subtitle); return e
        }
        var s = self
        s.from = clean(from)
        s.to = clean(to)
        s.via = via?.renamed(clean)
        if s.description?.isEmpty == true { s.description = nil }
        if s.core?.isEmpty == true { s.core = nil }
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

    /// The time to plan for, `shiftMin` earlier (leaving) or later (arriving), to the whole minute that keeps it.
    func query(shiftMin: Int = 0) -> JourneyTimeQuery {
        let t = Double(at + (arriveBy ? 1 : -1) * shiftMin * 60) / 60
        return JourneyTimeQuery(
            arriveBy: arriveBy,
            date: Date(timeIntervalSince1970: (arriveBy ? t.rounded(.up) : t.rounded(.down)) * 60)
        )
    }

    // MARK: Rides

    /// A short key of the rides (FNV-1a), for the link that holds everything itself.
    static func ridesKey(_ rides: String) -> String {
        if rides.isEmpty { return "" }
        var h: UInt32 = 0x811c9dc5
        for u in rides.utf16 { h = (h ^ UInt32(u)) &* 0x0100_0193 }
        return String(h, radix: 36)
    }

    static func sameRides(_ rides: String,
                          _ shared: String) -> Bool
    {
        shared.contains("|") ? rides == shared : ridesKey(rides) == shared
    }

    /// Whether `rides` has every one of `shared` in order (with others before, between or after them).
    static func makesRides(_ rides: String, _ shared: String) -> Bool {
        if sameRides(rides, shared) { return true }
        guard shared.contains("|") else { return false }
        var have = rides.split(separator: " ")[...]
        for r in shared.split(separator: " ") {
            guard let at = have.firstIndex(of: r) else { return false }
            have = have[(at + 1)...]
        }
        return true
    }
}

// MARK: - The engine's record ("/s/" links)

nonisolated extension SharedJourney {
    private static func end(_ e: JourneyEnd) -> Kante_V1_ShareEnd {
        var r = Kante_V1_ShareEnd()
        r.title = e.title
        if let s = e.subtitle { r.subtitle = s }
        if let id = e.kanteID { r.kanteID = id }
        r.pos = Kante_V1_Coord(e.coordinate)
        return r
    }

    private static func end(_ r: Kante_V1_ShareEnd) -> JourneyEnd {
        JourneyEnd(
            title: r.title,
            subtitle: r.hasSubtitle ? r.subtitle : nil,
            at: r.pos.coordinate,
            kanteID: r.hasKanteID ? r.kanteID : nil
        )
    }

    /// The engine's record holds one via: with several the link holds the journey itself, so that none is left out.
    var fitsRecord: Bool { (via?.number ?? 0) <= 1 }

    var record: Kante_V1_SharedJourney {
        var r = Kante_V1_SharedJourney()
        r.from = Self.end(from)
        r.to = Self.end(to)
        r.mode = arriveBy ? .arrive : .depart
        r.at = UInt32(clamping: at)
        r.rides = rides
        r.description_p = description ?? ""
        if let sent = options.flatMap(Self.sent) { r.options = sent }
        if let core, !core.isEmpty { r.core = core }
        if let via {
            r.via = Self.end(via.place)
            r.viaStayS = UInt32(clamping: via.stayS)
        }
        return r
    }

    /// What a link says of its sender's settings: the pace and the modes, which are all that opening it asks for
    /// (`JourneyPlanner.pace`). Wheelchair, steps, escalators and hills are nobody else's business and stay here.
    static func sent(_ o: Kante_V1_PlanOptions) -> Kante_V1_PlanOptions? {
        var out = Kante_V1_PlanOptions()
        if o.hasWalkSpeed { out.walkSpeed = o.walkSpeed }
        if o.hasMaxWalkMin { out.maxWalkMin = o.maxWalkMin }
        if o.hasTransferMarginS { out.transferMarginS = o.transferMarginS }
        out.modes = o.modes
        return out == Kante_V1_PlanOptions() ? nil : out
    }

    init?(record r: Kante_V1_SharedJourney) {
        guard r.hasFrom, r.hasTo, r.mode == .arrive || r.mode == .depart else { return nil }
        let s = SharedJourney(
            from: Self.end(r.from),
            to: Self.end(r.to),
            arriveBy: r.mode == .arrive,
            at: Int(r.at),
            rides: r.rides,
            description: r.description_p,
            options: r.hasOptions ? r.options : nil,
            core: r.hasCore ? r.core : nil,
            via: r.hasVia ? JourneyVia(place: Self.end(r.via), stayS: Int(r.viaStayS)) : nil
        )
        guard let v = s.validated() else { return nil }
        self = v
    }
}

// MARK: - Links

nonisolated extension SharedJourney {
    /// The web app a link opens in where the engine kept nothing (or the app is not installed).
    static let webApp = "https://justmycode37.github.io/Santiago-de-Claude/"

    /// The id of a short link: "#s=Ab3dE6fG9h" of the web app, or the engine's page "…/s/Ab3dE6fG9h".
    static func shareID(_ url: URL) -> String? {
        if let f = url.fragment(percentEncoded: true),
           f.hasPrefix("s=") { return isID(String(f.dropFirst(2))) ? String(f.dropFirst(2)) : nil }
        let path = url.path(percentEncoded: true).split(separator: "/")
        guard path.count >= 2, path[path.count - 2] == "s", let id = path.last.map(String.init) else { return nil }
        return isID(id) ? id : nil
    }

    static func isID(_ s: String) -> Bool {
        s.count == 10 && s
            .allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Whether a link is to a shared journey, readable or not (a damaged one is said to be).
    static func isLink(_ url: URL) -> Bool {
        let f = url.fragment(percentEncoded: true) ?? ""
        return f.hasPrefix("r=") || f.hasPrefix("s=") || f.hasPrefix("journey=") || shareID(url) != nil
    }

    private static let unreserved =
        CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!*'(),:/ ")

    private static func enc(_ s: String?) -> String {
        ((s ?? "").addingPercentEncoding(withAllowedCharacters: unreserved) ?? "").replacingOccurrences(
            of: " ",
            with: "+"
        )
    }
    private static func dec(_ s: String) -> String? {
        s.replacingOccurrences(of: "+", with: " ")
            .removingPercentEncoding
    }

    /// A degree with at most six decimals, as JavaScript writes the number.
    private static func coord(_ n: Double) -> String {
        let micro = Int((n * 1e6 + 0.5).rounded(.down)), a = abs(micro)
        var out = "\(a / 1_000_000)"
        if a % 1_000_000 != 0 {
            var d = String(format: "%06d", a % 1_000_000)
            while d.hasSuffix("0") { d.removeLast() }
            out += "." + d
        }
        return (micro < 0 ? "-" : "") + out
    }
    private static func rounded(_ e: JourneyEnd) -> JourneyEnd {
        var e = e
        e.latitude = Double(coord(e.latitude)) ?? e.latitude
        e.longitude = Double(coord(e.longitude)) ?? e.longitude
        return e
    }

    /// The link that holds the whole journey itself ("#r=…"), for when the engine cannot keep it.
    func link(page: String = webApp) -> URL? {
        let vias = via?.all ?? [], sent = Self.rounded(from), bare = { var e = sent; e.kanteID = nil; return e }()
        // (a start that would be taken for the end or the via beside it says which station it is)
        let needsID = from.station != nil && ([to] + vias.map(\.place))
            .contains { !Self.rounded($0).isSame(as: sent) && Self.rounded($0).isSame(as: bare) }
        var f = [
            (arriveBy ? "a" : "d") + String(at, radix: 36),
            Self.enc(rides.contains("|") ? Self.ridesKey(rides) : rides),
            Self.enc(from.title),
            Self.enc(Self.withoutDistance(from.subtitle)),
            Self.enc(to.title),
            Self.enc(Self.withoutDistance(to.subtitle)),
            Self.enc(to.station)
        ]
        if needsID { f.append(Self.enc(from.station)) }
        f += [from.longitude, from.latitude, to.longitude, to.latitude].map(Self.coord)
        for v in vias { f += [
            Self.enc(v.place.title),
            Self.enc(v.place.station),
            String(v.stayS, radix: 36),
            Self.coord(v.place.longitude),
            Self.coord(v.place.latitude)
        ] }
        let base = page.prefix { $0 != "?" && $0 != "#" }
        return URL(string: base + "#r=" + f.joined(separator: "~"))
    }

    /// The journey a link holds itself ("#r=…", the old "#journey=…"); nil when it cannot be read.
    init?(link url: URL) {
        guard let hash = url.fragment(percentEncoded: true) else { return nil }
        self.init(fragment: hash)
    }

    init?(fragment hash: String) {
        let s: SharedJourney?
        if hash.hasPrefix("r=") { s = Self.short(String(hash.dropFirst(2))) }
        else if hash.hasPrefix("journey="),
                let json = String(hash.dropFirst(8)).removingPercentEncoding { s = Self.legacy(Data(json.utf8)) }
        else { s = nil }
        guard let v = s?.validated() else { return nil }
        self = v
    }

    private static func short(_ body: String) -> SharedJourney? {
        // (some messengers write "~" as "%7E")
        let whole = body.contains("~") ? body : body.replacingOccurrences(
            of: "%7E",
            with: "~",
            options: .caseInsensitive
        )
        var f = whole.components(separatedBy: "~"), fromID: String?
        // (eleven fields and five a via; one more is the start's station)
        if f.count % 5 == 2, f.count >= 12 {
            guard let id = dec(f.remove(at: 7)), id.hasPrefix("st:") else { return nil }
            fromID = id
        }
        func base36(_ s: some StringProtocol) -> Int? {
            !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLowercase) } ? Int(s, radix: 36) : nil
        }
        guard f.count % 5 == 1, (11 ... (11 + 5 * JourneyVia.most)).contains(f.count), let mode = f[0].first,
              mode == "a" || mode == "d", let at = base36(f[0].dropFirst()),
              f[1].allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLowercase) }) else { return nil }
        func degrees(_ s: String) -> Double? {
            s.wholeMatch(of: #/-?[0-9]+(\.[0-9]+)?/#) == nil ? nil : Double(s)
        }
        func end(_ title: String, _ sub: String, _ id: String?, _ lng: String, _ lat: String) -> JourneyEnd? {
            guard let title = dec(title), let sub = dec(sub), let x = degrees(lng),
                  let y = degrees(lat) else { return nil }
            return JourneyEnd(title: title, subtitle: sub.isEmpty ? nil : sub, latitude: y, longitude: x, kanteID: id)
        }
        guard let toID = dec(f[6]), let from = end(f[2], f[3], fromID, f[7], f[8]),
              let to = end(f[4], f[5], toID.isEmpty ? nil : toID, f[9], f[10]) else { return nil }
        var vias: [JourneyVia] = []
        for i in stride(from: 11, to: f.count, by: 5) {
            guard let id = dec(f[i + 1]), let stay = base36(f[i + 2]), let p = end(
                f[i],
                "",
                id.isEmpty ? nil : id,
                f[i + 3],
                f[i + 4]
            ) else { return nil }
            vias.append(JourneyVia(place: p, stayS: stay))
        }
        return SharedJourney(from: from, to: to, arriveBy: mode == "a", at: at, rides: f[1], via: .chain(vias))
    }

    /// The links of the web app's first versions: the journey as JSON.
    private static func legacy(_ data: Data) -> SharedJourney? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func string(_ v: Any?) -> String?? {
            v == nil ? .some(nil) : (v as? String).map { .some($0) }
        }
        func end(_ v: Any?) -> JourneyEnd? {
            guard let e = v as? [String: Any], let title = e["title"] as? String, let ll = e["lngLat"] as? [Double],
                  ll.count == 2,
                  let sub = string(e["subtitle"]), let id = string(e["kanteId"]) else { return nil }
            return JourneyEnd(title: title, subtitle: sub, latitude: ll[1], longitude: ll[0], kanteID: id)
        }
        guard let from = end(o["from"]), let to = end(o["to"]), let mode = o["mode"] as? String,
              mode == "arr" || mode == "dep",
              let at = o["at"] as? Double, let whole = Int(exactly: at), let rides = o["rides"] as? String,
              let text = string(o["description"]) else { return nil }
        var via: JourneyVia?
        if let v = o["via"] {
            guard let place = end(v), let stay = (v as? [String: Any])?["stayS"] as? Double,
                  let s = Int(exactly: stay) else { return nil }
            via = JourneyVia(place: place, stayS: s)
        }
        return SharedJourney(
            from: from,
            to: to,
            arriveBy: mode == "arr",
            at: whole,
            rides: rides,
            description: text,
            via: via
        )
    }
}

// MARK: - On the device

nonisolated extension SharedJourney: Codable {
    private enum Key: String, CodingKey { case from, to, arriveBy, at, rides, description, options, core, via }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let options = try c.decodeIfPresent(Data.self, forKey: .options)
            .map { try Kante_V1_PlanOptions(serializedBytes: $0) }
        let s = SharedJourney(
            from: try c.decode(JourneyEnd.self, forKey: .from),
            to: try c.decode(JourneyEnd.self, forKey: .to),
            arriveBy: try c.decode(Bool.self, forKey: .arriveBy),
            at: try c.decode(Int.self, forKey: .at),
            rides: try c.decode(String.self, forKey: .rides),
            description: try c.decodeIfPresent(String.self, forKey: .description),
            options: options,
            core: try c.decodeIfPresent(String.self, forKey: .core),
            via: try c.decodeIfPresent(JourneyVia.self, forKey: .via)
        )
        guard let v = s.validated() else { throw DecodingError.dataCorrupted(.init(
            codingPath: c.codingPath,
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
        try c.encodeIfPresent(options?.serializedData(), forKey: .options)
        try c.encodeIfPresent(core, forKey: .core)
        try c.encodeIfPresent(via, forKey: .via)
    }
}
