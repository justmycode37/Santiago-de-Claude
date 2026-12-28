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
/// on signs, GPS, the compass and reference photos. A port of the web app's apps/web/src/stopvision.ts, rules and numbers alike; it says
/// "Recognised" only from a read, distinctive name. No camera and no views in here; times are seconds.
final class ScanSession {
    final class Candidate {
        let stop: PlatformStop
        var uic: Int { stop.uic }
        var distance: Double
        var nearEdge: Int
        let variants: [String]
        /// In front of the camera; nil: not known.
        var ahead: Bool?
        var aheadEdge: Int?
        var geo = 0.0
        var geoTop = false
        var score = 0.0

        init(stop: PlatformStop, distance: Double = 0, nearEdge: Int = 0, variants: [String]? = nil) {
            self.stop = stop; self.distance = distance; self.nearEdge = nearEdge
            self.variants = variants ?? SignText.nameVariants(stop.name)
        }
    }

    struct Evidence {
        var ocr: Double?, ocrAt: Double?, ocrWhat = "", ocrUnique = false, ocrStrong = false
        var edgeOcr: Int?, edgeOcrAt: Double?
        var edgeDest: Int?, edgeDestAt: Double?, destWhat: String?, edgeDestWeak = false
        var lines = 0, linesAt: Double?
        var vis: Double?, visPhoto: StopPhoto?, visRel = 0.0, visAt: Double?, visStreak = 0
        var departures: [ScanDeparture]?, departuresBusy = false, departuresFailed = false, departuresWhy: KanteDown?
        var departuresAt: Double?, departuresGoodAt: Double?
    }

    enum KanteDown: Sendable { case off, down }

    struct NameHit {
        var candidate: Candidate
        var score: Double
        var what: String
        var box: PixelBox?
        var height: Double
    }

    /// The sign that was read, outlined in the picture.
    struct Highlight {
        enum Kind { case plain, recognised, conflict }
        var box: PixelBox
        var name: PixelBox?
        var label: String
        var note: String
        var at: Double
        /// Where the camera looked when the picture was taken.
        var heading: Double?
        var uic: Int
        var kind: Kind
    }

    struct Conflict { var stop: PlatformStop; var what: String; var distance: Double; var at: Double }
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

    static func radius(_ accuracy: Double) -> Double {
        min(600, max(150, 3 * accuracy + 60))
    }

    // MARK: Which stops can it be

    func findCandidates() {
        guard let pos = here, let pack else { return clearNearby() }
        let known = Dictionary(candidates.map { ($0.uic, $0) }, uniquingKeysWith: { a, _ in a })
        candidates = pack.stops(near: pos.coordinate, within: Self.radius(pos.accuracy)).prefix(40).map { s in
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
               ocr >= 0.72 { s += (ev.ocrUnique ? 6 : 1.5) * (ocr - 0.6) / 0.4 }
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

    nonisolated private struct Name: Sendable {
        var index: Int; var score: Double; var what: String; var box: PixelBox?; var height: Double
    }

    /// How well each name fits what was read: the best of its renderings, where at least 0.72.
    nonisolated private static func hits(_ names: [[String]], tokens: [String], layout: SignLayout?,
                                         located: Bool) -> [Name]
    {
        var out: [Name] = []
        for (i, variants) in names.enumerated() {
            var best = Name(index: i, score: 0, what: "", box: nil, height: 0)
            for v in variants {
                let loc = layout
                    .map { $0.words.isEmpty ? .init(score: SignText.matchIn(tokens, v)) : SignText.locateName(
                        $0,
                        v
                    ) }
                    ?? SignText.Located(score: SignText.matchIn(tokens, v))
                var m = loc.score * (SignText.distinctive(v) ? 1 : 0.85)
                // without a position "Rathaus" fits dozens of towns: the town has to be on the sign too
                if !located, v != variants[0] {
                    let town = variants[0].dropLast(v.count).trimmingCharacters(in: .whitespaces)
                    m = m * 0.8 + 0.2 * SignText.matchIn(tokens, town.isEmpty ? v : town)
                }
                if m > best.score { best = Name(index: i, score: m, what: v, box: loc.box, height: loc.height) }
            }
            if best.score >= 0.72 { out.append(best) }
        }
        return out
    }

    /// Against the stops around, off the main actor.
    private func nearby(_ tokens: [String], _ layout: SignLayout?) async -> [NameHit] {
        let pool = candidates
        return await Self.compare(pool.map(\.variants), tokens, layout)
            .map { NameHit(candidate: pool[$0.index], score: $0.score, what: $0.what, box: $0.box, height: $0.height) }
    }

    @concurrent nonisolated private static func compare(_ names: [[String]], _ tokens: [String],
                                                        _ layout: SignLayout?) async -> [Name]
    {
        hits(names, tokens: tokens, layout: layout, located: true)
    }

    /// Every stop of the country with a name that starts like one of the words, off the main actor.
    private func everywhere(_ look: [String], _ tokens: [String], _ layout: SignLayout?) async -> [NameHit] {
        guard let pack else { return [] }
        let found = await Self.search(pack, look, tokens, layout)
        return found.map { NameHit(
            candidate: Candidate(stop: pack.stop(at: $0.index)),
            score: $0.score,
            what: $0.what,
            box: $0.box,
            height: $0.height
        ) }
    }

    @concurrent nonisolated private static func search(
        _ pack: PlatformPack,
        _ look: [String],
        _ tokens: [String],
        _ layout: SignLayout?
    ) async -> [Name] {
        let names = StopNames.of(pack)
        let pool = names.starting(Set(look.filter { $0.count >= 4 }.map { String($0.prefix(3)) }))
        return hits(pool.map { names.variants[$0] }, tokens: tokens, layout: layout, located: false).map { n in
            var n = n
            n.index = pool[n.index]
            return n
        }
    }

    /// What was read on a picture. `tap`: the traveller pointed at the sign. `shotHeading`: where the camera looked then.
    func useText(_ text: String, tap: Bool, layout: SignLayout?, shotHeading: Double?, now: Double) async {
        let all = SignText.norm(text).split(separator: " ").map(String.init)
        let tokens = all.filter { $0.count >= 2 || $0.first!.isASCIIDigit }
        guard !tokens.isEmpty else {
            if tap { say(String(localized: "No text found there. Move closer to the sign.")) }
            return
        }
        let located = here != nil, mine = generation
        var hits = located ? await nearby(tokens, layout) : await everywhere(tokens, tokens, layout)
        guard mine == generation else { return }
        for h in hits {
            let ev = evidence(h.candidate.uic)
            if ev.ocrAt == nil || now - ev.ocrAt! > Self.readFreshS || h.score >= (ev.ocr ?? 0) {
                update(h.candidate.uic) {
                    ($0.ocr, $0.ocrAt, $0.ocrWhat, $0.ocrUnique, $0.ocrStrong) = (
                        h.score,
                        now,
                        h.what,
                        true,
                        SignText.distinctive(h.what)
                    )
                }
            }
        }
        // the stop's name is the biggest text on its sign, destinations are smaller
        let bySize = stableSorted(hits.filter { $0.height > 0 }) { $0.height > $1.height }
        let sizeWin = bySize.count > 1 && bySize[0].height >= 1.25 * bySize[1].height ? bySize[0] : nil
        var name: NameHit?
        if hits.count == 1 { name = hits[0] } else if let sizeWin { name = sizeWin } else if hits.count > 1 {
            if located {
                name = hits.dropFirst().reduce(hits[0]) { $1.candidate.distance < $0.candidate.distance ? $1 : $0 }
            } else {
                hits = stableSorted(hits) { $0.score > $1.score }
                if hits[0].score - hits[1].score >= 0.1 { name = hits[0] }
            }
        }
        for h in hits where h.candidate !== name?.candidate { update(h.candidate.uic) { $0.ocrUnique = false } }
        if let n = name {
            let small = layout.map { $0.confident >= 4 && n.height > 0 && n.height < 1.15 * $0.medianHeight } ?? false
            update(n.candidate.uic) { if small && sizeWin == nil { $0.ocrUnique = false } else { (
                $0.ocrUnique,
                $0.ocrAt
            ) = (true, now) } }
        }
        if !located, !hits.isEmpty {
            let top = name?.candidate
            hits = stableSorted(hits) { a, b in
                let x = a.candidate === top, y = b.candidate === top
                return x != y ? x : a.score > b.score
            }
            let found = hits.prefix(8).map { $0.candidate }, all = Set(hits.map { $0.candidate.uic })
            let earlier = bySign ? candidates.filter { c in !all.contains(c.uic) && fresh(
                evidence(c.uic).ocrAt,
                Self.readFreshS,
                now
            ) } : []
            candidates = Array((found + earlier).prefix(12))
            bySign = true
            if name ==
                nil
            {
                say(
                    String(
                        localized: "Several stop names fit what was read (signs also list destinations). Turn on location to know which one is here."
                    )
                )
            }
        }
        let region = name.flatMap { n in layout.flatMap { l in n.box.map { SignText.signRegion(
            l,
            name: $0,
            height: n.height
        ) } } }
        let signWords: [String]
        if let region, let layout {
            // (the words come line by line, left to right)
            signWords = layout.words.filter { region.contains($0.box) }.flatMap { $0.tokens }
        } else { signWords = all }
        if let target = name?.candidate ?? (located && hits.isEmpty ? candidates.first : nil) {
            edgeFromSign(
                target,
                signWords,
                tokens: region != nil ? signWords : tokens,
                now: now,
                weak: name == nil || region == nil
            )
        }
        let strongLocal = name.map { $0.score >= 0.8 && SignText.distinctive($0.what) } ?? false
        func header(_ h: Double) -> Bool {
            layout
                .map { $0.medianHeight == 0 || h >= 1.25 * $0.medianHeight || h >= 0.85 * $0.maxHeight } ?? true
        }
        let prominent = layout?.words.filter { w in
            w.letters.count >= 4 && ((name?.height ?? 0) > 0 ? w.height >= 1.25 * name!.height : header(w.height))
        }.map(\.letters) ?? []
        if strongLocal && prominent.isEmpty { conflict = nil }
        if located, !strongLocal || !prominent.isEmpty {
            // does the sign name a stop somewhere else?
            let look = !prominent.isEmpty || layout != nil ? prominent : tokens
            let far = look.isEmpty ? [] : await everywhere(look, tokens, layout)
            guard mine == generation else { return }
            let pos = here
            func metres(_ st: PlatformStop) -> Double {
                pos.map { GuidanceMath.distance(
                    $0.coordinate,
                    st.edges[0].coordinate
                ) } ?? 0
            }
            func isElsewhere(_ h: NameHit) -> Bool {
                guard h.score >= 0.88, SignText.distinctive(h.what),
                      h.height == 0 || header(h.height) else { return false }
                return metres(h.candidate.stop) > 1500
            }
            func clearer(_ a: NameHit,
                         _ b: NameHit) -> Bool
            {
                a.score != b.score ? a.score > b.score : a.height > b.height
            }
            let elsewhere: [NameHit] = stableSorted(far.filter(isElsewhere), by: clearer)
            if let h = elsewhere.first,
               elsewhere.count == 1 || h.score - elsewhere[1].score >= 0.05 || h.height >= 1.25 * elsewhere[1].height,
               (name?.height ?? 0) == 0 || h.height >= 1.25 * name!.height || !strongLocal
            {
                if let n = name { update(n.candidate.uic) { $0.ocrUnique = false } }
                name = nil
                conflict = Conflict(stop: h.candidate.stop, what: h.what, distance: metres(h.candidate.stop), at: now)
                if let box = h.box, let layout {
                    highlight = Highlight(box: SignText.signRegion(layout, name: box, height: h.height), name: box,
                                          label: SignText.shortName(h.candidate.stop.name),
                                          note: String(localized: " · not here"), at: now, heading: shotHeading,
                                          uic: h.candidate.uic, kind: .conflict)
                }
            }
        }
        if let n = name, let region, conflict == nil {
            let e = edge(n.candidate, now), ref = e.map { n.candidate.stop.edges[$0.index].ref } ?? "",
                ev = evidence(n.candidate.uic)
            highlight = Highlight(box: region, name: n.box, label: SignText.shortName(n.candidate.stop.name),
                                  note: ref.isEmpty ? "" : " · \(n.candidate.stop.mode.edgeWord) \(ref)", at: now,
                                  heading: shotHeading,
                                  uic: n.candidate.uic,
                                  kind: ev.ocrUnique && ev.ocrStrong && n.score >= 0.8 ? .recognised : .plain)
        }
        if tap, hits.isEmpty, conflict == nil {
            let read = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
            say(String(localized: "No stop nearby has the name read on that sign: “\(read)”"))
        }
    }

    /// Which edge the sign belongs to: a platform it names, or destinations only one edge serves.
    private func edgeFromSign(_ c: Candidate, _ words: [String], tokens: [String], now: Double, weak: Bool) {
        let parsed = SignText.parse(words.joined(separator: " ")),
            refs = parsed.platformWord ? parsed.platforms.map { $0.uppercased() } : []
        if !refs.isEmpty, !weak, let e = c.stop.edges.firstIndex(where: { !$0.key.isEmpty && refs.contains($0.key) }) {
            update(c.uic) { ($0.edgeOcr, $0.edgeOcrAt) = (e, now) }
        }
        var lines = Set<String>(), order: [String] = [], dests: [String: Set<Int?>] = [:]
        func add(_ to: String, _ edge: Int?) {
            let k = SignText.norm(SignText.shortName(to))
            if dests[k] == nil { order.append(k) }
            dests[k, default: []].insert(edge)
        }
        for l in linesOf(c.uic) ?? [] {
            lines.formUnion(l.lines)
            l.destinations.forEach { add($0, l.edge) }
        }
        for d in evidence(c.uic).departures ?? [] {
            if !d.number.isEmpty { lines.insert(SignText.norm(d.number)) }
            if !d.to.isEmpty { add(d.to, d.edges.first) }
        }
        guard !lines.isEmpty || !dests.isEmpty else { return }
        let hit = Set(tokens.filter { lines.contains($0) && $0.wholeMatch(of: #/[0-9]{1,3}[a-z]?/#) != nil })
        update(c.uic) { ($0.lines, $0.linesAt) = (hit.count >= 2 ? hit.count : 0, now) }
        var votes: [(edge: Int, what: [String])] = []
        for dest in order {
            guard let edges = dests[dest], edges.count == 1, let edge = edges.first!,
                  c.stop.edges.indices.contains(edge) else { continue }
            let ws = dest.split(separator: " ").map(String.init)
                .filter { $0.count >= 4 && !SignText.generic.contains($0) }
            guard !ws.isEmpty,
                  ws.allSatisfy({ w in tokens.contains { SignText.ratio($0, w) >= 0.85 } }) else { continue }
            if let i = votes.firstIndex(where: { $0.edge == edge }) { votes[i].what.append(dest) } else { votes.append((
                edge,
                [dest]
            )) }
        }
        let ranked = stableSorted(votes) { $0.what.count > $1.what.count }
        if let top = ranked.first, ranked.count == 1 || top.what.count > ranked[1].what.count,
           !weak || top.what.count >= 2
        {
            update(c.uic) { ($0.edgeDest, $0.edgeDestAt, $0.destWhat, $0.edgeDestWeak) = (
                top.edge,
                now,
                top.what[0],
                weak
            ) }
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
        if fresh(ev.ocrAt, Self.readFreshS, now), let ocr = ev.ocr, ocr >= 0.8, ev.ocrUnique,
           ev.ocrStrong { return .sign }
        if ev.visStreak >= Self.photoFrames, let at = ev.visAt, now - at < 6, c.geoTop, c.ahead != false,
           here != nil { return .photo }
        return nil
    }

    /// Which edge the camera looks at.
    func edge(_ c: Candidate, _ now: Double) -> EdgeGuess? {
        let ev = evidence(c.uic)
        if let e = ev.edgeOcr,
           fresh(ev.edgeOcrAt, Self.edgeFreshS, now) { return EdgeGuess(index: e, why: .platformRead) }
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
            to = l.destinations.prefix(2).map(SignText.shortName).joined(separator: ", ")
        } else if let d = evidence(c.uic).departures?
            .first(where: { $0.edges.first == i }) { to = SignText.shortName(d.to) }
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
        let want = SignText.norm(r.line), to = SignText.norm(SignText.shortName(r.to))
        if let d = due?.due.first(where: { x in
            x.hasLine && SignText.norm(x.line.name) == want && !x.cancelled
                && (to.isEmpty || SignText.ratio(SignText.norm(SignText.shortName(x.headsign)), to) >= 0.8)
        }) {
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

/// The names of every stop as signs show them, by how their words start. Made once per pack.
nonisolated final class StopNames: Sendable {
    let variants: [[String]]
    private let byStart: [String: [Int]]

    private init(_ pack: PlatformPack) {
        variants = (0 ..< pack.count).map { SignText.nameVariants(pack.name(at: $0)) }
        var starts: [String: [Int]] = [:]
        for (i, vs) in variants.enumerated() {
            for s in Set(vs.flatMap { $0.split(separator: " ").map { String($0.prefix(3)) } }) {
                starts[s, default: []].append(i)
            }
        }
        byStart = starts
    }

    func starting(_ starts: Set<String>) -> [Int] {
        Set(starts.flatMap { byStart[$0] ?? [] }).sorted()
    }

    private static let kept = Kept()
    private final class Kept: @unchecked Sendable {
        let lock = NSLock()
        var names: (pack: PlatformPack, names: StopNames)?
    }

    static func of(_ pack: PlatformPack) -> StopNames {
        kept.lock.withLock {
            if let k = kept.names, k.pack === pack { return k.names }
            let n = StopNames(pack)
            kept.names = (pack, n)
            return n
        }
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
