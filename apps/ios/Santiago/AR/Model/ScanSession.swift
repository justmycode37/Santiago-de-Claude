import CoreLocation
import Foundation

/// Where the traveller is, as Scan uses it.
nonisolated struct ScanPosition: Sendable {
    var coordinate: CLLocationCoordinate2D
    var accuracy: Double
    /// Seconds since the fix.
    var age: Double
}

/// The next ride of the journey under way, for "Your 10 to Rüti leaves from …".
nonisolated struct ScanRoute: Hashable, Sendable {
    var uic: Int
    var name: String
    var edge: Int?
    /// The edge is known by its name, not only by its place.
    var exact: Bool
    var line: String
    var to: String?
    var time: Date?
    var key: String { "\(uic)|\(line)|\(time?.timeIntervalSince1970 ?? 0)" }
}

/// A departure at the stop Scan shows.
nonisolated struct ScanDeparture: Identifiable, Sendable {
    var id: String
    var time: Date
    /// Whole minutes late.
    var late: Int
    var line: ShownLine
    var to: String
    /// The stop's edges it leaves from.
    var edges: [Int]
    /// Its line's bare number ("S 7" → "7").
    var number: String { (line.number.isEmpty ? line.name : line.number).replacing(#/^\D+\s/#, with: "") }
}

/// Keeps the camera's local data and applies the shared Sight decisions. All times are seconds.
final class ScanSession {
    final class Candidate {
        let stop: PlatformStop
        var uic: Int { stop.uic }
        var distance: Double
        var nearEdge: Int
        /// In front of the camera; nil: not known.
        var ahead: Bool?
        var aheadEdge: Int?
        var geo = 0.0
        var geoTop = false
        var score = 0.0

        init(stop: PlatformStop, distance: Double = 0, nearEdge: Int = 0) {
            self.stop = stop; self.distance = distance; self.nearEdge = nearEdge
        }
    }

    struct Evidence {
        /// How well its name fits a sign, whether the sign names it and no other, and whether that is enough to say so.
        var ocr: Double?, ocrAt: Double?, ocrNamed = false, ocrSure = false
        var edgeOcr: Int?, edgeOcrAt: Double?, edgeOcrWeak = false
        var edgeDest: Int?, edgeDestAt: Double?, destWhat: String?, edgeDestWeak = false
        var lines = 0, linesAt: Double?
        var vis: Double?, visPhoto: StopPhoto?, visRel = 0.0, visAt: Double?, visStreak = 0
        var departures: [ScanDeparture]?, departuresBusy = false, departuresFailed = false, departuresWhy: KanteDown?
        var departuresAt: Double?, departuresGoodAt: Double?
    }

    enum KanteDown: Sendable { case off, down }

    /// The sign that was read, outlined in the picture.
    struct Highlight {
        enum Kind { case plain, recognised, conflict }
        /// Shares of the picture.
        var box: TextBox
        var name: TextBox
        var label: String
        var note: String
        var at: Double
        /// Where the camera looked when the picture was taken.
        var heading: Double?
        var uic: Int
        var kind: Kind
    }

    struct Conflict { var stop: PlatformStop; var distance: Double; var at: Double }
    struct EdgeGuess: Equatable, Decodable { var index: Int; var why: Why; var maybe = false }

    /// How an edge is known.
    enum Why: String, Decodable, Sendable {
        case platformRead, destinationRead, onlySide
        /// The stop has no other.
        case onlyOne

        func said(destination: String?) -> String {
            switch self {
            case .platformRead: return String(localized: "Platform sign read")
            case .destinationRead: return destination
                .map { String(localized: "Destination read “\($0)”") } ?? String(localized: "Destination read")
            case .onlySide: return String(localized: "Only side in view")
            case .onlyOne: return ""
            }
        }
    }

    struct Standing: Equatable, Decodable { var index: Int?; var other: Int?; var maybe = false; var unsure = false }
    struct RouteLive: Equatable {
        enum State { case approaching, atStop, departed }
        var key: String; var at: Double; var found: Bool; var edge: Int?; var exact =
            false; var state: State?; var etaS: Double?
    }
    enum How: String, Decodable { case sign, photo }

    // MARK: Sheet and sign evidence

    static let photoMin = 0.6, photoFrames = 3
    static let readFreshS = 12.0, conflictFreshS = 15.0

    // MARK: What it needs

    var position: () -> ScanPosition? = { nil }
    /// Something to tell the traveller at once.
    var say: (String) -> Void = { _ in }
    /// The stop's reference photos and the lines of its edges, as far as they have come.
    var photosOf: (Int) -> [StopPhoto]? = { _ in nil }
    var linesOf: (Int) -> [StopLines]? = { _ in nil }
    /// The whole country's stops, for a sign without a position or far from it.
    var pack: PlatformPack?
    /// Where the camera looks and how sure that is; nil: not known now.
    var heading: (degrees: Double, accuracy: Double)?
    /// How much of the world the screen shows across, degrees.
    var fieldOfView = 60.0
    /// A still photo instead of the camera: what is read of it stays true.
    var still = false

    private let matcher: SignMatcher
    private let history = Sight()

    init(matcher: SignMatcher = SignMatcher()) {
        self.matcher = matcher
    }

    // MARK: What it knows

    private(set) var candidates: [Candidate] = []
    private var evidenceOf: [Int: Evidence] = [:]
    private(set) var highlight: Highlight?
    private(set) var conflict: Conflict?
    private(set) var routeLive: RouteLive?
    private var bySign = false
    private weak var previousTop: Candidate?
    private(set) var generation = 0

    func evidence(_ uic: Int) -> Evidence {
        evidenceOf[uic] ?? Evidence()
    }
    func update(_ uic: Int, _ change: (inout Evidence) -> Void) {
        change(&evidenceOf[uic, default: Evidence()])
    }
    /// An answer to something asked in `generation`: nothing changes when the picture's source has changed since.
    func update(_ uic: Int, askedIn asked: Int, _ change: (inout Evidence) -> Void) {
        if asked == generation
        { update(
            uic,
            change
        ) }
    }

    /// Another picture source (a photo, the camera again): what was read before says nothing about it.
    func reset() {
        generation += 1
        history.clearSigns()
        evidenceOf = [:]
        highlight = nil
        conflict = nil
        if here == nil { candidates = [] }
    }

    /// The phone is held another way now: what was read stays true, but its place in the picture does not.
    func turned() {
        highlight = nil
    }

    func fresh(_ at: Double?, _ seconds: Double,
               _ now: Double) -> Bool
    {
        at.map { still || now - $0 < seconds } ?? false
    }

    /// The position, when it is good enough to say something about stops.
    var here: ScanPosition? { position().flatMap { $0.age < 120 && $0.accuracy < 500 ? $0 : nil } }

    /// For what is asked in between, on the main actor: small questions only.
    private static let sight = Sight()

    /// How far away a stop can be while one looks at its sign, metres.
    static func reach(_ accuracy: Double) -> Double {
        let r: Sight.Reach? = sight.ask("reach", Sight.Accuracy(accuracy: accuracy))
        return r?.metres ?? 600 // The nearby stop list also works without the camera library.
    }

    // MARK: Which stops can it be

    func findCandidates() {
        guard let pos = here, let pack else { return clearNearby() }
        let known = Dictionary(candidates.map { ($0.uic, $0) }, uniquingKeysWith: { a, _ in a })
        candidates = pack.stops(near: pos.coordinate, within: Self.reach(pos.accuracy)).prefix(40).map { s in
            guard let c = known[s.stop.uic]
            else { return Candidate(stop: s.stop, distance: s.distance, nearEdge: s.edge) }
            (c.distance, c.nearEdge) = (s.distance, s.edge)
            return c
        }
        bySign = false
    }

    /// Without a position, what was near before is no longer an answer.
    func clearNearby() {
        if !bySign { candidates = [] }
    }

    private struct Viewpoint: Encodable {
        var position: [Double]?, accuracy: Double?, heading: Double?, headingAccuracy: Double?, fov: Double, still: Bool
    }

    private var viewpoint: Viewpoint {
        let pos = here
        return Viewpoint(position: pos.map { [$0.coordinate.longitude, $0.coordinate.latitude] },
                         accuracy: pos?.accuracy, heading: heading?.degrees, headingAccuracy: heading?.accuracy,
                         fov: fieldOfView, still: still)
    }

    func score(_ now: Double) {
        struct Input: Encodable {
            var distance: Double, edges: [[Double]], ocr: Double?, ocrAge: Double?, ocrNamed: Bool
            var lines: Int, linesAge: Double?, relative: Double
        }
        struct Question: Encodable { var view: Viewpoint, candidates: [Input], previous: Int? }
        struct Rank: Decodable {
            var index: Int, ahead: Bool?, aheadEdge: Int?, geo: Double, geoTop: Bool, score: Double
        }
        struct Answer: Decodable { var ranked: [Rank] }
        guard !candidates.isEmpty else { previousTop = nil; return }
        let rows = candidates.map { c in
            let ev = evidence(c.uic)
            return Input(distance: c.distance, edges: c.stop.edges.map { [$0.longitude, $0.latitude] },
                         ocr: ev.ocr, ocrAge: ev.ocrAt.map { now - $0 }, ocrNamed: ev.ocrNamed,
                         lines: ev.lines, linesAge: ev.linesAt.map { now - $0 }, relative: ev.visRel)
        }
        let q = Question(view: viewpoint, candidates: rows, previous: candidates.firstIndex { $0 === previousTop })
        guard let answer: Answer = Self.sight.ask("rank", q) else { return }
        let original = candidates
        candidates = answer.ranked.map { r in
            let c = original[r.index]
            (c.ahead, c.aheadEdge, c.geo, c.geoTop, c.score) = (r.ahead, r.aheadEdge, r.geo, r.geoTop, r.score)
            return c
        }
        previousTop = candidates.first
    }

    // MARK: Reading signs

    /// The stops around as the rules want them, the nearest first, with what leaves there by the timetable and by the live departures.
    private func around(_ near: [Candidate]) -> [Sight.Stop] {
        near.map { c in
            var services = (linesOf(c.uic) ?? []).map { Sight.Service(
                edge: $0.edge,
                lines: $0.lines.sorted(),
                destinations: $0.destinations
            ) }
            var live: [Int?: (lines: Set<String>, to: Set<String>)] = [:]
            for d in evidence(c.uic).departures ?? [] {
                if !d.number.isEmpty { live[d.edges.first, default: ([], [])].lines.insert(d.number) }
                if !d.to.isEmpty { live[d.edges.first, default: ([], [])].to.insert(d.to) }
            }
            for (edge, l) in live.sorted(by: { ($0.key ?? -1) < ($1.key ?? -1) }) {
                services.append(.init(edge: edge, lines: l.lines.sorted(), destinations: l.to.sorted()))
            }
            return .init(name: c.stop.name, distance: c.distance, edges: c.stop.edges.map(\.ref), services: services)
        }
    }

    /// What was read on a picture of so many pixels. `tap`: the traveller pointed at the sign. `shotHeading`: where the camera looked then.
    func useText(_ texts: [SeenText], size: CGSize, tap: Bool, shotHeading: Double?, now: Double) async {
        guard size.height > 0, texts.contains(where: { $0.text.contains(#/[\p{L}\p{N}]{2}|\p{N}/#) }) else {
            if tap { say(String(localized: "No text found there. Move closer to the sign.")) }
            return
        }
        let pos = here, mine = generation, pack = pack
        let near = pos == nil ? [] : stableSorted(candidates) { $0.distance < $1.distance }
        let likely = candidates.first // (while it is read, another one may come to the top)
        let read = await matcher.read(
            .init(texts: texts, aspect: size.width / size.height,
                  position: pos.map { [$0.coordinate.longitude, $0.coordinate.latitude] },
                  likely: near.firstIndex { $0 === likely }),
            stops: pos == nil ? nil : around(near),
            pack: pack
        )
        guard mine == generation, let r = read else { return }
        func candidate(_ h: Sight.SignRead.Hit) -> Candidate? {
            if pos != nil { return near[h.stop] }
            return pack.flatMap { (0 ..< $0.count).contains(h.stop) ? Candidate(stop: $0.stop(at: h.stop)) : nil }
        }
        let name = r.stop.flatMap { h in candidate(h).map { (candidate: $0, hit: h) } }
        let others = r.others.compactMap { h in candidate(h).map { (candidate: $0, hit: h) } }

        let prior = bySign ? candidates : []
        func identified(_ pair: (candidate: Candidate, hit: Sight.SignRead.Hit)) -> Sight.SignFrame.Hit {
            .init(id: String(pair.candidate.uic), score: pair.hit.score)
        }
        let frame = Sight.SignFrame(
            at: now, still: still, name: name.map(identified), others: others.map(identified), sure: r.sure,
            likely: pos == nil ? nil : likely.map { String($0.uic) }, edge: r.edge, conflict: r.elsewhere != nil,
            earlier: pos == nil ? prior.map { String($0.uic) } : nil
        )
        guard let answer: Sight.Accumulated = history.ask("accumulate", frame),
              let changes = answer.updates else { return }
        for change in changes {
            let uic = Int(change.id)!
            let n = change.read
            update(uic) { ($0.ocr, $0.ocrAt, $0.ocrNamed, $0.ocrSure) = (n.score, n.at, n.named, n.sure) }
        }
        if let ids = answer.candidates {
            let known = [name?.candidate].compactMap { $0 } + others.map(\.candidate) + prior
            let byID = Dictionary(known.map { (String($0.uic), $0) }, uniquingKeysWith: { first, _ in first })
            candidates = ids.map { byID[$0]! }
            bySign = true
            if name == nil {
                say(
                    String(
                        localized: "Several stop names fit what was read (signs also list destinations). Turn on location to know which one is here."
                    )
                )
            }
        }

        if let e = r.elsewhere,
           let stop = pack.flatMap({ (0 ..< $0.count).contains(e.hit.stop) ? $0.stop(at: e.hit.stop) : nil })
        {
            // the sign names a stop somewhere else
            conflict = Conflict(stop: stop, distance: e.distance, at: now)
            highlight = Highlight(box: r.plate ?? e.hit.at, name: e.hit.at, label: StopName.short(stop.name),
                                  note: String(localized: " · not here"), at: now, heading: shotHeading,
                                  uic: stop.uic, kind: .conflict)
            return
        }
        if r.sure { conflict = nil }
        if let id = answer.target {
            let uic = Int(id)!
            update(uic) { ($0.lines, $0.linesAt) = (r.lines, now) }
            if answer.acceptEdge == true {
                let e = r.edge!
                update(uic) {
                    if let to = e.destination {
                        ($0.edgeDest, $0.edgeDestAt, $0.destWhat, $0.edgeDestWeak) = (e.edge, now, to, e.maybe)
                    } else { ($0.edgeOcr, $0.edgeOcrAt, $0.edgeOcrWeak) = (e.edge, now, e.maybe) }
                }
            }
        }
        if let (c, h) = name, conflict == nil {
            let ref = edge(c, now).map { c.stop.edges[$0.index].ref } ?? ""
            highlight = Highlight(box: r.plate ?? h.at, name: h.at, label: StopName.short(c.stop.name),
                                  note: ref.isEmpty ? "" : " · \(c.stop.mode.edgeWord) \(ref)", at: now,
                                  heading: shotHeading, uic: c.uic, kind: r.sure ? .recognised : .plain)
        }
        if tap, name == nil, others.isEmpty, conflict == nil {
            let said = SeenText.inReadingOrder(texts).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            say(String(localized: "No stop nearby has the name read on that sign: “\(String(said.prefix(60)))”"))
        }
    }

    // MARK: Photos

    /// A picture's fingerprint against the reference photos of the stops around.
    func comparePhotos(_ q: [Float], now: Double) {
        let with = candidates.compactMap { c in photosOf(c.uic).map { (c, $0) } }
        guard !with.isEmpty else { return }
        struct Photo: Encodable { var id: String, similarity: Double?, provenance: String, heading: Double? }
        struct Album: Encodable { var photos: [Photo], streak: Int }
        struct Question: Encodable { var albums: [Album], still: Bool, heading: Double? }
        struct Match: Decodable { var index: Int, photo: Int, score: Double, relative: Double, streak: Int }
        struct Answer: Decodable { var matches: [Match] }
        let albums = with.map { c, photos in
            Album(photos: photos.map { p in
                Photo(id: p.ref, similarity: p.values.count == q.count ? p.similarity(q) : nil,
                      provenance: p.provenance, heading: p.heading)
            }, streak: evidence(c.uic).visStreak)
        }
        let input = Question(albums: albums, still: still, heading: heading?.degrees)
        guard let answer: Answer = Self.sight.ask("photos", input) else { return }
        for m in answer.matches {
            let (c, photos) = with[m.index]
            update(c.uic) {
                $0.vis = m.score
                $0.visPhoto = photos[m.photo]
                $0.visRel = m.relative
                $0.visAt = now
                $0.visStreak = m.streak
            }
        }
    }

    // MARK: Answers

    struct Inspection: Decodable { var how: How?, edge: EdgeGuess? }

    func inspect(_ c: Candidate, _ now: Double) -> Inspection? {
        struct Read: Encodable { var index: Int, age: Double, maybe: Bool }
        struct Question: Encodable {
            var view: Viewpoint, edges: [[Double]], label: Read?, destination: Read?, sureAge: Double?
            var streak: Int, photoAge: Double?, geoTop: Bool, ahead: Bool?
        }
        func read(_ index: Int?, _ at: Double?, _ maybe: Bool) -> Read? {
            guard let index, let at else { return nil }
            return Read(index: index, age: now - at, maybe: maybe)
        }
        let ev = evidence(c.uic)
        return Self.sight.ask("inspect", Question(
            view: viewpoint, edges: c.stop.edges.map { [$0.longitude, $0.latitude] },
            label: read(ev.edgeOcr, ev.edgeOcrAt, ev.edgeOcrWeak),
            destination: read(ev.edgeDest, ev.edgeDestAt, ev.edgeDestWeak),
            sureAge: ev.ocrSure ? ev.ocrAt.map { now - $0 } : nil, streak: ev.visStreak,
            photoAge: ev.visAt.map { now - $0 }, geoTop: c.geoTop, ahead: c.ahead
        ))
    }

    func recognised(_ c: Candidate, _ now: Double) -> How? {
        inspect(c, now)?.how
    }

    func edge(_ c: Candidate, _ now: Double) -> EdgeGuess? {
        inspect(c, now)?.edge
    }

    func standing(_ c: Candidate, _ seen: EdgeGuess?) -> Standing? {
        struct Edge: Encodable { var ll: [Double], bearing: Double? }
        struct Question: Encodable {
            var position: [Double], accuracy: Double, heading: Double?, road: Bool, edges: [Edge], seen: Int?
        }
        guard let pos = here else { return nil }
        return Self.sight.ask("standing", Question(
            position: [pos.coordinate.longitude, pos.coordinate.latitude], accuracy: pos.accuracy,
            heading: still ? nil : heading?.degrees, road: c.stop.mode == .bus || c.stop.mode == .tram,
            edges: c.stop.edges.map { Edge(ll: [$0.longitude, $0.latitude], bearing: $0.bearing) },
            seen: seen?.maybe == false ? seen?.index : nil
        ))
    }

    /// "Bay B (towards Wabern)", "the stop towards Wabern", "one side of the stop".
    func edgeName(_ c: Candidate, _ i: Int) -> String {
        var to: String?
        if let l = linesOf(c.uic)?.first(where: { $0.edge == i && !$0.destinations.isEmpty }) {
            to = l.destinations.prefix(2).map(StopName.short).joined(separator: ", ")
        } else if let d = evidence(c.uic).departures?
            .first(where: { $0.edges.first == i }) { to = StopName.short(d.to) }
        let ref = c.stop.edges.indices.contains(i) ? c.stop.edges[i].ref : ""
        if !ref
            .isEmpty
        {
            return "\(c.stop.mode.edgeWord) \(ref)" +
                (to.map { " (" + String(localized: "towards \($0)") + ")" } ?? "")
        }
        return to.map { String(localized: "the stop towards \($0)") } ?? String(localized: "one side of the stop")
    }

    // MARK: The next ride, live

    func needsRouteCheck(_ r: ScanRoute,
                         _ now: Double) -> Bool
    {
        !(routeLive.map { $0.key == r.key && now - $0.at < 45 } ?? false)
    }

    /// Which edge the ride leaves from now, by the engine's `Due` (its label, or the way it leaves where edges have none).
    func checkRoute(_ r: ScanRoute, due: Kante_V1_DueResponse?, now: Double) {
        var live = RouteLive(key: r.key, at: now, found: false)
        let running = (due?.due ?? []).filter { $0.hasLine && !$0.cancelled }
        struct Run: Encodable { var line: String, destination: String, key: String, bearing: Double? }
        struct Question: Encodable {
            var line: String, destination: String?, runs: [Run], keys: [String], bearings: [Double?]
        }
        struct Answer: Decodable { var run: Int?, edge: Int? }
        let edges = pack?.stop(uic: r.uic)?.edges ?? []
        let runs = running.map { d in
            Run(line: d.line.name, destination: d.headsign, key: PlatformPack.platformKey(d.quayLabel),
                bearing: d.hasDepartBearing ? Double(d.departBearing) : nil)
        }
        let q = Question(
            line: r.line,
            destination: r.to,
            runs: runs,
            keys: edges.map(\.key),
            bearings: edges.map(\.bearing)
        )
        if let answer: Answer = Self.sight.ask("route", q), let i = answer.run {
            let d = running[i]
            live.found = true
            live.edge = answer.edge
            live.exact = answer.edge != nil
            live.etaS = Double(d.etaS)
            live.state = d.state == .approaching ? .approaching : d.state == .atStop ? .atStop : d
                .state == .departed ? .departed : nil
        }
        routeLive = live
    }

    // MARK: Geometry

    nonisolated static func angle(_ a: Double,
                                  _ b: Double) -> Double
    {
        abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    /// How much of the world is on the screen across: the picture fills it, cut at the sides or above and below.
    nonisolated static func screenField(picture fov: Double, size: CGSize, screen: CGSize) -> Double {
        guard size.width > 0, size.height > 0, screen.height > 0, fov > 0, fov < 170 else { return 60 }
        let cut = min(1, (screen.width / screen.height) / (size.width / size.height))
        return 2 * atan(tan(fov / 2 * .pi / 180) * cut) * 180 / .pi
    }
}

/// Reads signs away from the main actor: to make the country's stops ready takes 50 ms, once.
actor SignMatcher {
    private let sight = Sight()
    private var stops: [Sight.Stop]?
    private weak var pack: PlatformPack?

    /// `stops`: those around, nil without a position; `pack`: the country's.
    func read(_ sign: Sight.Sign, stops: [Sight.Stop]?, pack: PlatformPack?) -> Sight.SignRead? {
        if let stops, stops != self.stops {
            self.stops = stops
            sight.tell("stops", Sight.Stops(stops: stops))
        }
        if let pack, pack !== self.pack {
            self.pack = pack
            sight.tell("country", Sight.Country(
                names: (0 ..< pack.count).map(pack.name(at:)),
                at: pack.first.dropLast().flatMap { [Double(pack.x[$0]) / 1e5, Double(pack.y[$0]) / 1e5] }
            ))
        }
        return sight.ask("sign", sign)
    }
}

nonisolated extension PlatformStop.Mode {
    /// What a stop of its kind is called.
    var stopWord: String {
        switch self {
        case .train: String(localized: "Train station")
        case .tram: String(localized: "Tram stop")
        case .bus: String(localized: "Bus stop")
        case .boat: String(localized: "Boat pier")
        case .cable: String(localized: "Cable car")
        }
    }

    /// What its edges are called.
    var edgeWord: String {
        self == .train || self == .cable ? String(localized: "Platform") : self == .boat ? String(localized: "Pier") :
            String(localized: "Bay")
    }
}
