import Foundation

/// What one picture shows on one vehicle. `at`: seconds.
nonisolated struct DisplayReading: Sendable {
    var frameID: String
    var at: Double
    var line: String?
    var destination: String?
    var outOfService: Bool
    var ambiguous: Bool
    var raw: [String]
    var observed: [SeenText]
    /// 0.56–1: how far a reading from this picture can be trusted on image grounds.
    var frameQuality: Double
}

/// The ride you want and what else can stop here (the board), for the vehicle decision.
nonisolated struct RideExpectation: Sendable {
    var line: String
    var destination: String
    var vias: [String] = []
    /// Other services due at the stop: a misread is then not taken for a wrong vehicle, and a wrong one can be named.
    var board: [DisplayCandidate] = []
    /// The ride's stops before where you get off: the same line showing one of them is a short working.
    var stopsBefore: [String] = []
}

nonisolated struct VehicleDecision: Sendable {
    enum State: String, Sendable { case unknown, wrong, match }
    enum Basis: String, Sendable { case consensus, bestSingleFrame }

    var state: State
    var reason: String
    /// The other service the display shows (state `.wrong`).
    var other: DisplayCandidate?
    var observed: String?
    var basis: Basis?
    var confidence: Double?
    /// How many distinct pictures back this answer.
    var frames: Int?

    init(_ state: State, _ reason: String, other: DisplayCandidate? = nil, observed: String? = nil, basis: Basis? = nil,
         confidence: Double? = nil, frames: Int? = nil)
    {
        self.state = state; self.reason = reason; self.other = other; self.observed = observed
        self.basis = basis; self.confidence = confidence; self.frames = frames
    }
}

/// One vehicle's display in one picture, and the decision over the last two seconds of pictures: VehicleTextRules and
/// VehicleServiceMatcher of apps/web/src/arcore.ts (`read`, `decide`).
nonisolated enum VehicleReader {
    static let closed = ["ausser betrieb", "außer betrieb", "nicht einsteigen", "dienstfahrt", "extrafahrt",
                         "out of service", "not in service", "depot", "garage"].map(DisplayText.normalize)

    // /^[A-Za-z]{0,2}\s?\d{1,3}$/, the pair "9 Wabern" and the suffix form "Wabern 9"
    static let route = try! NSRegularExpression(pattern: "^[A-Za-z]{0,2}\\s?[0-9]{1,3}$")
    static let pair = try! NSRegularExpression(pattern: "^\\s*([A-Za-z]{0,2}\\s?[0-9]{1,3}|[A-Za-z])\\s+(.+?)\\s*$")
    static let suffix = try! NSRegularExpression(pattern: "^\\s*(.+?)\\s+([A-Za-z]{0,2}\\s?[0-9]{1,3})\\s*$")

    static func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1 ..< m.numberOfRanges)
            .map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        groups(re, s) != nil
    }

    static func inDisplayBand(_ t: SeenText, _ d: VehicleDetection) -> Bool {
        t.box.midY < d.box.y + d.box.h * 0.65
    }

    /// A text belongs to the vehicle when its box lies inside the vehicle's and in no other vehicle.
    static func associated(_ t: SeenText, _ d: VehicleDetection, _ others: [TextBox]) -> Bool {
        !t.box.isEmpty && d.box.contains(t.box) && !others.contains { $0.intersects(t.box) }
    }

    static func adjacentDestination(_ text: SeenText, route: SeenText, eitherSide: Bool) -> Bool {
        let h = max(text.box.h, route.box.h)
        guard h > 0, route.box.h > 0, abs(text.box.midY - route.box.midY) <= h * 0.3 else { return false }
        let r = text.box.h / route.box.h
        if r < 0.5 || r > 1.8 || !DisplayText.hasLetter(text.text) { return false }
        let right = text.box.x >= route.box.maxX && text.box.x - route.box.maxX <= h * 2
        let left = text.box.maxX <= route.box.x && route.box.x - text.box.maxX <= h * 2
        return right || (eitherSide && left)
    }

    /// Display-zone text for closed-set matching: score ≥ 0.3, centred in the vehicle's upper 65 %, not in another vehicle.
    static func displayEvidence(_ texts: [SeenText], _ d: VehicleDetection, _ others: [TextBox]) -> [SeenText] {
        var out: [SeenText] = []
        for t in texts {
            guard t.score.isFinite, t.score >= 0.3, !t.box.isEmpty else { continue }
            let cx = t.box.midX, cy = t.box.midY
            if !d.box.contains(x: cx, y: cy) || !inDisplayBand(t, d) || others.contains(where: { $0.contains(
                x: cx,
                y: cy
            ) }) { continue }
            if let i = out.firstIndex(where: { $0.text == t.text && $0.box.iou(t.box) > 0.5 }) {
                if t.score > out[i].score { out[i] = t }
            } else {
                out.append(t)
            }
        }
        return Array(out.prefix(24))
    }

    /// What one picture shows on one vehicle. Expected journey words are never put into it. eitherSide: the route
    /// number may stand right of the destination.
    static func read(_ texts: [SeenText], detection d: VehicleDetection, others: [TextBox], at: Double, frameID: String,
                     eitherSide: Bool = true) -> DisplayReading
    {
        let assoc = texts.filter { $0.score >= 0.7 && associated($0, d, others) }
        let raw = assoc.map(\.text)
        let isClosed = raw.contains { v in closed.contains { DisplayText.normalize(v).contains($0) } }
        var rows = assoc.filter { inDisplayBand($0, d) }
        let routes = rows.filter { matches(route, $0.text) }
        for r in routes {
            let cands = rows.filter { adjacentDestination($0, route: r, eitherSide: eitherSide) }
            var neighbours: [SeenText] = []
            for c in cands {
                if !eitherSide || !neighbours
                    .contains(where: {
                        DisplayText.normalize($0.text) == DisplayText.normalize(c.text) && $0.box.iou(c.box) > 0.5
                    })
                {
                    neighbours.append(c)
                }
            }
            if neighbours.count == 1 {
                let n = neighbours[0]
                rows.append(SeenText(
                    text: r.text + " " + n.text,
                    box: r.box.union(n.box),
                    score: min(r.score, n.score)
                ))
            }
        }
        var pairs: [(String, String)] = []
        for item in rows where inDisplayBand(item, d) {
            guard let m = groups(pair, item.text), DisplayText.hasLetter(m[1]) else { continue }
            pairs.append((
                DisplayText.normalize(m[0]).replacingOccurrences(of: " ", with: ""),
                DisplayText.normalize(m[1])
            ))
        }
        if eitherSide {
            for item in rows where matches(pair, item.text) {
                guard let m = groups(suffix, item.text), DisplayText.hasLetter(m[0]) else { continue }
                pairs.append((
                    DisplayText.normalize(m[1]).replacingOccurrences(of: " ", with: ""),
                    DisplayText.normalize(m[0])
                ))
            }
        }
        let unique = Set(pairs.map { $0.0 + "|" + $0.1 })
        let one = unique.count == 1
        let score = max(0, d.score), height = max(0, d.box.h)
        return DisplayReading(
            frameID: frameID,
            at: at,
            line: one ? pairs[0].0 : nil,
            destination: one ? pairs[0].1 : nil,
            outOfService: isClosed,
            ambiguous: unique.count > 1,
            raw: raw,
            observed: displayEvidence(texts, d, others),
            frameQuality: (0.7 + 0.3 * min(1, score / 0.6)) * (0.8 + 0.2 * min(1, height / 0.3))
        )
    }

    // MARK: The decision over the last 2 s

    static let rankedFrames = 3, consensusMin = 0.35, singleFrameMin = 0.6

    /// A reading that really says something else, not a misread or a short form of the expected display.
    static func credibleContradiction(_ r: DisplayReading, expected: RideExpectation) -> Bool {
        let expectedLine = DisplayText.lineKey(expected.line)
        if let l = r.line {
            let key = DisplayText.lineKey(l)
            if !DisplayText.isRouteToken(key) || !key.contains(where: \.isASCIIDigit) || key
                .drop(while: \.isASCIILetter).hasPrefix("0") { return false }
        }
        guard let dest = r.destination else { return r.line != nil }
        let ws = DisplayText.words(dest)
        if ws.joined().filter(\.isASCIILetter).count < 3 || ws.first == "via" || ws.first == "uber" { return false }
        let sameLine = r.line.map { DisplayText.lineKey($0) == expectedLine
            || DisplayText.confusionKey(DisplayText.lineKey($0)) == DisplayText.confusionKey(expectedLine)
        } ?? true
        if sameLine {
            if DisplayText.destinationSimilarity(dest, expected.destination) >= 0.6 { return false }
            let observed = ws.joined()
            if observed.count >= 4 && DisplayText.variants(expected.destination)
                .contains(where: { $0.joined().hasPrefix(observed) }) { return false }
        }
        return true
    }

    /// `DisplayMatcher.match`, memoised per picture: every picture is judged again while it stays in the 2 s window.
    /// A candidate's rank orders a group's name, so it is part of the key (a newer board's times are not served stale).
    static func matchFrame(_ frameID: String, _ texts: [SeenText], _ candidates: [DisplayCandidate],
                           _ positions: [String: Double], _ notYoursRule: Bool) -> BoardMatch
    {
        var key = frameID + "|" + candidates.map { $0.identity + "@" + String(Int(($0.rank * 10).rounded())) }
            .joined(separator: ";")
        key += "|" + positions.keys.sorted().map { "\($0)=\(Int(positions[$0]! * 100))" }
            .joined(separator: ";") + (notYoursRule ? "" : "|plain")
        if let hit = matchCache.get(key) { return hit }
        let m = DisplayMatcher.match(texts, candidates: candidates, positions: positions, notYoursRule: notYoursRule)
        matchCache.put(key, m)
        return m
    }

    private static let matchCache = BoundedCache<BoardMatch>(limit: 64)

    struct BoardEvidence {
        var expectedFrames: [Double] = []
        var other: DisplayCandidate?
        var split = false
        var acceptedExpected = false
        var basis: VehicleDecision.Basis?
        var confidence: Double?
        var frames = 0
    }

    static func boardEvidence(
        _ readings: [DisplayReading],
        expected: RideExpectation,
        positions: [String: Double] = [:],
        notYoursRule: Bool = true
    ) -> BoardEvidence {
        let own = DisplayCandidate(
            line: expected.line,
            destination: expected.destination,
            vias: expected.vias,
            isExpected: true
        )
        let alternatives = expected.board.filter { !$0.isExpected && !DisplayCandidate.sameDisplay($0, own) }
        let candidates = [own] + alternatives
        var ev = BoardEvidence()
        var scored: [(candidate: DisplayCandidate, confidence: Double)] = []
        var seen = Set<String>()
        for r in readings {
            if r.observed.isEmpty || seen.contains(r.frameID) { continue }
            seen.insert(r.frameID)
            let texts = alternatives.isEmpty ? r.observed.filter { $0.score >= 0.7 } : r.observed
            if texts.isEmpty { continue }
            let m = matchFrame(r.frameID, texts, candidates, positions, notYoursRule)
            guard let best = m.best else { continue }
            if alternatives.isEmpty {
                if m.outcome == .matched && best.line == .exact && best
                    .destination >= 0.85 { ev.expectedFrames.append(r.at) }
                continue
            }
            if m.outcome == .ambiguous, let ny = m.notYours {
                scored.append((ny.candidate, ny.confidence * r.frameQuality))
                continue
            }
            if m.outcome != .matched { continue }
            scored.append((best.candidate, m.confidence * r.frameQuality))
        }
        if alternatives.isEmpty || scored.isEmpty { return ev }
        let top = Array(stableSorted(scored) { $0.confidence > $1.confidence }.prefix(rankedFrames))
        struct Vote { var candidate: DisplayCandidate; var count: Int; var best: Double; var least: Double }
        var order: [String] = []
        var votes: [String: Vote] = [:]
        for t in top {
            let k = t.candidate.identity
            var v = votes[k] ?? { order.append(k); return Vote(candidate: t.candidate, count: 0, best: 0, least: 1) }()
            v.count += 1
            v.best = max(v.best, t.confidence)
            v.least = min(v.least, t.confidence)
            votes[k] = v
        }
        var leader: Vote?
        for k in order {
            let v = votes[k]!
            if leader == nil || v.count > leader!
                .count || (v.count == leader!.count && v.best > leader!.best) { leader = v }
        }
        let l = leader!
        let rival = top.filter { $0.candidate.identity != l.candidate.identity }.map(\.confidence).max() ?? 0
        func settle(_ c: DisplayCandidate, _ basis: VehicleDecision.Basis, _ confidence: Double) {
            if c.isExpected { ev.acceptedExpected = true } else { ev.other = c }
            ev.basis = basis
            ev.confidence = confidence
            ev.frames = scored.filter { $0.candidate.identity == c.identity }.count
        }
        if l.count >= 2 && l.least >= consensusMin {
            if rival >= l.best * 0.8 { ev.split = true } else { settle(l.candidate, .consensus, l.best) }
        } else if let first = top.first, first.confidence >= singleFrameMin {
            let contradiction = scored
                .contains {
                    $0.candidate.identity != first.candidate.identity && $0.confidence >= first.confidence * 0.5
                }
            if contradiction { ev.split = true } else { settle(first.candidate, .bestSingleFrame, first.confidence) }
        }
        return ev
    }

    /// Is the vehicle whose readings these are the ride you want? now / lastSeen in seconds. Never stronger than
    /// `.match`: binding a vehicle to a trip is a separate check.
    static func decide(_ readingsIn: [DisplayReading], lastSeen: Double, expected: RideExpectation?, now: Double,
                       positions: [String: Double] = [:], notYoursRule: Bool = true) -> VehicleDecision
    {
        guard let expected, !expected.line.isEmpty, !expected.destination.isEmpty else { return VehicleDecision(
            .unknown,
            "missing_journey_display"
        ) }
        guard now >= lastSeen && now - lastSeen < 0.8 else { return VehicleDecision(.unknown, "track_stale") }
        let readings = readingsIn.filter { $0.at <= now && now - $0.at <= 2 }
        guard let latest = readings.last,
              now - latest.at < 0.8 else { return VehicleDecision(.unknown, "display_stale") }
        if readings.contains(where: \.outOfService) {
            return VehicleDecision(
                .wrong,
                "out_of_service",
                frames: Set(readings.filter(\.outOfService).map(\.frameID)).count
            )
        }
        if readings.contains(where: \.ambiguous) { return VehicleDecision(.unknown, "ambiguous_display") }
        let line = DisplayText.normalize(expected.line).replacingOccurrences(of: " ", with: "")
        let destination = DisplayText.normalize(expected.destination)
        let board = boardEvidence(readings, expected: expected, positions: positions, notYoursRule: notYoursRule)
        func withBasis(_ d: VehicleDecision) -> VehicleDecision {
            guard let basis = board.basis else { return d }
            var d = d
            d.basis = basis; d.confidence = board.confidence; d.frames = board.frames
            return d
        }
        if let o = board.other {
            let service = "\(o.line) \(o.destination)"
            if o.group == nil && DisplayText.lineKey(o.line) == DisplayText.lineKey(expected.line)
                && expected.stopsBefore.contains(where: { DisplayText.sameDestination($0, o.destination) })
            {
                return withBasis(VehicleDecision(
                    .wrong,
                    "display_short_turn_before_alighting",
                    other: o,
                    observed: service
                ))
            }
            return withBasis(VehicleDecision(.wrong, "display_matches_other_departure", other: o, observed: service))
        }
        if board.split { return VehicleDecision(.unknown, "display_matches_several_departures") }
        if board.acceptedExpected { return withBasis(VehicleDecision(.match, "display_matches")) }
        let ef = board.expectedFrames
        if ef.count >= 3, latest.at - ef[0] >= 0.8, ef.last == latest.at { return VehicleDecision(
            .match,
            "display_matches",
            frames: ef.count
        ) }
        let differing = readings
            .filter { ($0.line != nil && $0.line != line) || ($0.destination != nil && $0.destination != destination) }
        if !differing.isEmpty {
            if !ef.isEmpty { return VehicleDecision(.unknown, "insufficient_temporal_evidence") }
            let credible = differing.filter { credibleContradiction($0, expected: expected) }
            let frames = Set(credible.map(\.frameID)).count
            if frames < 2 { return VehicleDecision(.unknown, "display_conflict_unconfirmed") }
            let stops = expected.stopsBefore.map(DisplayText.normalize)
            let turning = Set(credible.filter { $0.line == line && $0.destination.map(stops.contains) == true }
                .map(\.frameID)).count
            if turning >= 2 { return VehicleDecision(.wrong, "display_short_turn_before_alighting", frames: turning) }
            return VehicleDecision(.wrong, "wrong_line_destination_or_short_working", frames: frames)
        }
        if latest.line == nil || latest.destination == nil {
            return VehicleDecision(.unknown, ef.isEmpty ? "display_unreadable" : "insufficient_temporal_evidence")
        }
        let complete = readings.filter { $0.line == line && $0.destination == destination }
        let completeFrames = Set(complete.map(\.frameID)).count
        if completeFrames < 3 || latest.at - complete[0].at < 0.8 { return VehicleDecision(
            .unknown,
            "insufficient_temporal_evidence"
        ) }
        return VehicleDecision(.match, "display_matches", frames: completeFrames)
    }
}

/// A small first-in-first-out cache, safe to share between threads.
nonisolated final class BoundedCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Value] = [:]
    private var order: [String] = []
    private let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    func get(_ key: String) -> Value? {
        lock.withLock { values[key] }
    }

    func put(_ key: String, _ value: Value) {
        lock.withLock {
            if values.updateValue(value, forKey: key) == nil { order.append(key) }
            if order.count > limit { values[order.removeFirst()] = nil }
        }
    }
}
