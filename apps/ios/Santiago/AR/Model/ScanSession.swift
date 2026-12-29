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

/// Scan: which stop the camera looks at, which of its edges, and on which side of the road the traveller is, from the words read
/// on signs, GPS, the compass and reference photos. Which stop a sign names is matched by the shared rules (`Sight`); the rest is a port of the web app's
/// apps/web/src/stopvision.ts, rules and numbers alike. "Recognised" only from a name that is surely read. No camera and no views in here; times are seconds.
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
    struct EdgeGuess: Equatable { var index: Int; var why: Why; var maybe = false }

    /// How an edge is known.
    enum Why: Sendable {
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

    struct Side { var mine: Int; var other: Int; var confidence: Double; var across: Double; var near: Double }
    struct Standing: Equatable { var index: Int?; var other: Int?; var maybe = false; var unsure = false }
    struct RouteLive: Equatable {
        enum State { case approaching, atStop, departed }
        var key: String; var at: Double; var found: Bool; var edge: Int?; var exact =
            false; var state: State?; var etaS: Double?
    }
    enum How { case sign, photo }

    // MARK: Constants (apps/web/src/stopvision.ts)

    static let photoMin = 0.6, photoMargin = 0.05, photoFrames = 3
    static let readFreshS = 12.0, edgeFreshS = 20.0, conflictFreshS = 15.0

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
        return r?.metres ?? 600 // (without the library no sign is read, but what is near is still shown)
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

    func score(_ now: Double) {
        let pos = here, look = still ? nil : heading
        for c in candidates {
            let ev = evidence(c.uic)
            var s = -c.distance / (40 + (pos?.accuracy ?? 50))
            c.ahead = nil
            if let pos, let look {
                let slack = fieldOfView / 2 + min(40, look.accuracy)
                let offs = c.stop.edges.map { Self.angle(
                    GuidanceMath.bearing(pos.coordinate, $0.coordinate),
                    look.degrees
                ) }
                let best = offs.min() ?? 180
                if best < 180 { c.aheadEdge = offs.firstIndex(of: best) }
                c.ahead = best <= slack
                s += best <= slack ? 0.8 : -min(1.5, (best - slack) / 40)
            }
            c.geo = s
            if fresh(ev.ocrAt, Self.readFreshS, now), let ocr = ev.ocr,
               ocr >= 0.72 { s += (ev.ocrNamed ? 6 : 1.5) * (ocr - 0.6) / 0.4 }
            if ev.lines > 0, fresh(ev.linesAt, Self.readFreshS, now) { s += min(1, 0.4 * Double(ev.lines)) }
            if ev.vis != nil { s += max(-0.5, min(1.5, ev.visRel * 12)) }
            c.score = s
        }
        let byGeo = stableSorted(candidates) { $0.geo > $1.geo }
        for c in candidates { c.geoTop = c === byGeo[0] && (byGeo.count < 2 || byGeo[0].geo - byGeo[1].geo > 0.15) }
        candidates = stableSorted(candidates) { $0.score > $1.score }
        // the one on show stays until another is clearly better
        if let prev = previousTop, let i = candidates.firstIndex(where: { $0 === prev }), i > 0,
           candidates[0].score - prev.score < 0.3
        {
            candidates.insert(candidates.remove(at: i), at: 0)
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
        guard mine == generation else { return }
        let r = read ?? .init()
        func candidate(_ h: Sight.SignRead.Hit) -> Candidate? {
            if pos != nil { return near.indices.contains(h.stop) ? near[h.stop] : nil }
            return pack.flatMap { h.stop < $0.count ? Candidate(stop: $0.stop(at: h.stop)) : nil }
        }
        let name = r.stop.flatMap { h in candidate(h).map { (candidate: $0, hit: h) } }
        let others = r.others.compactMap { h in candidate(h).map { (candidate: $0, hit: h) } }

        for (c, h) in others {
            update(c.uic) {
                if !fresh($0.ocrAt, Self.readFreshS, now) || h.score >= ($0.ocr ?? 0) { ($0.ocr, $0.ocrAt) = (
                    h.score,
                    now
                ) }
                ($0.ocrNamed, $0.ocrSure) = (false, false)
            }
        }
        if let (c, h) = name {
            update(c.uic) {
                // (what was surely read stands for its time, whatever a worse picture says of the same stop)
                if r.sure || !$0.ocrSure || !fresh($0.ocrAt, Self.readFreshS, now) {
                    ($0.ocr, $0.ocrAt, $0.ocrNamed, $0.ocrSure) = (h.score, now, true, r.sure)
                }
            }
        }
        if pos == nil, name != nil || !others.isEmpty {
            let found = ([name].compactMap(\.self) + others).prefix(8).map(\.candidate), all = Set(found.map(\.uic))
            let earlier = bySign ? candidates.filter { c in
                !all.contains(c.uic) && fresh(evidence(c.uic).ocrAt, Self.readFreshS, now)
            } : []
            candidates = Array((found + earlier).prefix(12))
            bySign = true
            if name == nil {
                say(
                    String(
                        localized: "Several stop names fit what was read (signs also list destinations). Turn on location to know which one is here."
                    )
                )
            }
        }

        if let e = r.elsewhere, let stop = pack.flatMap({ e.hit.stop < $0.count ? $0.stop(at: e.hit.stop) : nil }) {
            // the sign names a stop somewhere else
            conflict = Conflict(stop: stop, distance: e.distance, at: now)
            highlight = Highlight(box: r.plate ?? e.hit.at, name: e.hit.at, label: StopName.short(stop.name),
                                  note: String(localized: " · not here"), at: now, heading: shotHeading,
                                  uic: stop.uic, kind: .conflict)
            return
        }
        if r.sure { conflict = nil }
        if let c = name?.candidate ?? (pos != nil && others.isEmpty ? likely : nil) {
            update(c.uic) { ($0.lines, $0.linesAt) = (r.lines, now) }
            if let e = r.edge, c.stop.edges.indices.contains(e.edge) {
                update(c.uic) {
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
        var shared: [String: Int] = [:]
        for (_, ps) in with { for p in ps { shared[p.ref, default: 0] += 1 } }
        var best: [(candidate: Candidate, score: Double, photo: StopPhoto)] = []
        for (c, ps) in with {
            var top: (Double, StopPhoto)?
            for p in ps where shared[p.ref] == 1 && p.values.count == q.count {
                var s = p.similarity(q)
                if p.provenance == "geo" { s -= 0.02 }
                if let h = p.heading, let look = heading, !still, Self.angle(h, look.degrees) < 45 { s += 0.02 }
                if s > top?.0 ?? -1 { top = (s, p) }
            }
            if let top { best.append((c, top.0, top.1)) }
        }
        guard !best.isEmpty else { return }
        best = stableSorted(best) { $0.score > $1.score }
        let median = best[best.count >> 1].score
        for (i, b) in best.enumerated() {
            let clear = !still && i == 0 && b.score >= Self.photoMin && best.count > 1 && b.score - best[1]
                .score >= Self.photoMargin
            update(b.candidate.uic) {
                $0.vis = b.score
                $0.visPhoto = b.photo
                $0.visRel = b.score >= Self.photoMin && best.count > 1 ? b.score - median : 0
                $0.visAt = now
                $0.visStreak = clear ? $0.visStreak + 1 : 0
            }
        }
    }

    // MARK: Answers

    func recognised(_ c: Candidate, _ now: Double) -> How? {
        let ev = evidence(c.uic)
        if ev.ocrSure, fresh(ev.ocrAt, Self.readFreshS, now) { return .sign }
        if ev.visStreak >= Self.photoFrames, let at = ev.visAt, now - at < 6, c.geoTop, c.ahead != false,
           here != nil { return .photo }
        return nil
    }

    /// Which edge the camera looks at.
    func edge(_ c: Candidate, _ now: Double) -> EdgeGuess? {
        let ev = evidence(c.uic)
        if let e = ev.edgeOcr,
           fresh(ev.edgeOcrAt, Self.edgeFreshS, now)
        { return EdgeGuess(
            index: e,
            why: .platformRead,
            maybe: ev.edgeOcrWeak
        ) }
        if let e = ev.edgeDest, fresh(ev.edgeDestAt, Self.edgeFreshS, now) { return EdgeGuess(
            index: e,
            why: .destinationRead,
            maybe: ev.edgeDestWeak
        ) }
        if c.stop.edges.count == 1 { return EdgeGuess(index: 0, why: .onlyOne) }
        if let look = heading, let pos = here, look.accuracy <= 30 {
            let half = fieldOfView / 2, offs = c.stop.edges.map { Self.angle(
                GuidanceMath.bearing(pos.coordinate, $0.coordinate),
                look.degrees
            ) }
            let seen = offs.indices.filter { offs[$0] <= half }
            if seen.count == 1, offs.indices.allSatisfy({ $0 == seen[0] || offs[$0] > half + 25 }) { return EdgeGuess(
                index: seen[0],
                why: .onlySide,
                maybe: true
            ) }
        }
        return nil
    }

    /// Which of two edges facing each other across one road the traveller is at, from GPS; nil where that cannot be told.
    func side(_ c: Candidate) -> Side? {
        guard let pos = here, c.stop.mode == .bus || c.stop.mode == .tram else { return nil }
        let edges = c.stop.edges, rad = Double.pi / 180, k = cos(pos.coordinate.latitude * rad)
        func xy(_ e: PlatformEdge) -> (Double, Double) {
            ((e.longitude - pos.coordinate.longitude) * 111_195 * k, (e.latitude - pos.coordinate.latitude) * 111_195)
        }
        var pairs: [Side] = []
        for i in edges.indices {
            for j in edges.indices where i != j {
                guard let bi = edges[i].bearing, let bj = edges[j].bearing, Self.angle(bi, bj) >= 150 else { continue }
                let b = bi * rad, t = (sin(b), cos(b)), r = (cos(b), -sin(b)), p = xy(edges[i]), q = xy(edges[j])
                let across = (p.0 - q.0) * r.0 + (p.1 - q.1) * r.1, along = abs((p.0 - q.0) * t.0 + (p.1 - q.1) * t.1)
                let mid = ((p.0 + q.0) / 2, (p.1 + q.1) / 2), u = -(mid.0 * r.0 + mid.1 * r.1), near = hypot(
                    mid.0,
                    mid.1
                )
                if across >= 3, across <= 40, along <= 80, near <= 35 + pos.accuracy {
                    pairs.append(Side(
                        mine: u > 0 ? i : j,
                        other: u > 0 ? j : i,
                        confidence: abs(u) / max(3, pos.accuracy),
                        across: across,
                        near: near
                    ))
                }
            }
        }
        guard let best = stableSorted(pairs, by: { $0.near < $1.near }).first else { return nil }
        let ambiguous = pairs.contains { q in
            q.near <= best
                .near + 10 && (q.mine != best.mine || q.other != best.other) &&
                !(q.mine == best.other && q.other == best.mine)
        }
        return ambiguous ? nil : best
    }

    /// Which side of the road the traveller is on.
    func standing(_ c: Candidate, _ seen: EdgeGuess?) -> Standing? {
        guard let sd = side(c) else { return c.stop.edges.count == 1 ? Standing(index: 0) : nil }
        if sd.confidence >= 1.5 { return Standing(index: sd.mine, other: sd.other) }
        if let seen, !seen.maybe, seen.index == sd.mine || seen.index == sd.other, let look = heading, !still,
           let pos = here
        {
            let o = c.stop.edges[seen.index]
            if let b = o.bearing, Self.angle(look.degrees, (b + 90).truncatingRemainder(dividingBy: 360)) < 40,
               GuidanceMath.distance(pos.coordinate, o.coordinate) > max(sd.across * 0.6, pos.accuracy)
            {
                return Standing(index: seen.index == sd.mine ? sd.other : sd.mine, other: seen.index, maybe: true)
            }
        }
        return sd.confidence >= 0.8 ? Standing(index: sd.mine, other: sd.other, maybe: true) : Standing(unsure: true)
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
        // (the one whose vehicle shows the same as the ride's; by its line alone where nobody knows where it goes)
        let said: Sight.Displays? = r.to?.isEmpty ?? true ? nil : Self.sight.ask("departures", Sight.Departures(
            departures: [.init(line: r.line, destination: r.to!)] + running
                .map { .init(line: $0.line.name, destination: $0.headsign) }, wanted: 0
        ))
        let own = said?.displays.first ?? nil
        if let d = zip(running, said?.displays.dropFirst().map(\.self) ?? running.map { _ in nil }).first(where: {
            r.to?.isEmpty ?? true ? $0.line.name == r.line : own != nil && $1 == own
        })?.0 {
            live.found = true
            live.etaS = Double(d.etaS)
            live.state = d.state == .approaching ? .approaching : d.state == .atStop ? .atStop : d
                .state == .departed ? .departed : nil
            if let st = pack?.stop(uic: r.uic) {
                let k = PlatformPack.platformKey(d.quayLabel)
                if !k.isEmpty,
                   let i = st.edges.firstIndex(where: { $0.key == k }) { (live.edge, live.exact) = (i, true) }
                else if d.hasDepartBearing {
                    let fit = stableSorted(st.edges.enumerated().map { (
                        off: $1.bearing.map { Self.angle($0, Double(d.departBearing)) } ?? 180,
                        i: $0
                    ) }) { $0.off < $1.off }
                    if let first = fit.first, first.off <= 35, fit.count < 2 || fit[1].off > 60 { (
                        live.edge,
                        live.exact
                    ) = (first.i, true) }
                }
            }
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
