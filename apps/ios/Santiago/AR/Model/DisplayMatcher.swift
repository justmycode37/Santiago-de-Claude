import Foundation

/// A box in a picture: x, y, width, height, normalised 0–1, top-left origin.
nonisolated struct TextBox: Hashable, Sendable {
    var x: Double, y: Double, w: Double, h: Double

    init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var area: Double { w * h }
    var isEmpty: Bool { !(w > 0 && h > 0) }

    func contains(x px: Double, y py: Double) -> Bool {
        px >= x && px < x + w && py >= y && py < y + h
    }
    func contains(_ i: TextBox) -> Bool {
        !i.isEmpty && i.x >= x && i.y >= y && i.maxX <= maxX && i.maxY <= maxY
    }
    func intersects(_ b: TextBox) -> Bool {
        x < b.maxX && b.x < maxX && y < b.maxY && b.y < maxY
    }

    func union(_ b: TextBox) -> TextBox {
        let x0 = min(x, b.x), y0 = min(y, b.y)
        return TextBox(x0, y0, max(maxX, b.maxX) - x0, max(maxY, b.maxY) - y0)
    }

    func iou(_ b: TextBox) -> Double {
        let x0 = max(x, b.x), y0 = max(y, b.y), x1 = min(maxX, b.maxX), y1 = min(maxY, b.maxY)
        if x1 <= x0 || y1 <= y0 { return 0 }
        let inter = (x1 - x0) * (y1 - y0)
        return inter / max(0.000001, area + b.area - inter)
    }

    /// How much of this box lies inside `b`, 0–1.
    func share(inside b: TextBox) -> Double {
        let ix = max(0, min(maxX, b.maxX) - max(x, b.x)), iy = max(0, min(maxY, b.maxY) - max(y, b.y))
        return ix * iy / max(1e-9, area)
    }

    func offset(dx: Double, dy: Double) -> TextBox {
        TextBox(x + dx, y + dy, w, h)
    }
}

/// One piece of text OCR read: what, where, how sure (0–1).
nonisolated struct SeenText: Hashable, Sendable {
    var text: String
    var box: TextBox
    var score: Double
}

/// Where a vehicle is in the picture; score: the detector's (1 for a box made from the display text itself).
nonisolated struct VehicleDetection: Hashable, Sendable {
    var box: TextBox
    var score: Double
}

/// A service that can stop here soon: the ride you want, or another departure of the stop.
nonisolated struct DisplayCandidate: Hashable, Sendable {
    var line: String
    var destination: String
    var vias: [String] = []
    var isExpected = false
    /// 0–1: how likely it is in view now (its live time). Only ever orders the names of departures the text fits
    /// equally ("not yours"), never accepts or weighs a reading.
    var rank: Double = 0
    /// A name for several departures the text fits equally: the departures themselves.
    var group: [DisplayCandidate]? = nil

    var identity: String {
        if let group { return "group:" + group.map(\.identity).sorted().joined(separator: "+") }
        return DisplayText.lineKey(line) + "|" + DisplayText.canonical(destination)
    }

    /// "9 → Wabern", or for a group "9/19 → Wabern" (one destination) or "7 → A / 9 → B".
    var name: String {
        if let group,
           destination.isEmpty { return group.map { "\($0.line) → \($0.destination)" }.joined(separator: " / ") }
        return "\(line) → \(destination)"
    }

    static func sameDisplay(_ a: DisplayCandidate, _ b: DisplayCandidate) -> Bool {
        DisplayText.lineKey(a.line) == DisplayText.lineKey(b.line) && DisplayText.sameDestination(
            a.destination,
            b.destination
        )
    }
}

/// How the route numeral read relates to a candidate's line.
nonisolated enum LineEvidence: String, Sendable {
    /// As read.
    case exact
    /// Equal after mapping glyphs LED displays confuse.
    case confusable
    /// No numeral read (or one that is part of this line's: a "9" read off a "19").
    case unseen
    /// Another line.
    case contradicted

    var term: Double {
        switch self {
        case .exact: return 0.6
        case .confusable: return 0.45
        case .unseen: return 0
        case .contradicted: return -0.6
        }
    }

    var trust: Double {
        switch self {
        case .exact: return 1
        case .confusable: return 0.85
        case .unseen: return 0.7
        case .contradicted: return 0.3
        }
    }
}

nonisolated struct CandidateScore: Sendable {
    var candidate: DisplayCandidate
    /// 0–1: how well the best display row fits the destination (or a via).
    var destination: Double
    var line: LineEvidence
    /// The text that gave `destination`.
    var observed: String
    var ocrScore: Double
    /// 0–1 from live vehicle positions; 0 when unknown.
    var position: Double = 0

    var total: Double { destination + line.term + position * DisplayMatcher.positionWeight }
}

/// One frame's display text compared with every candidate service.
nonisolated struct BoardMatch: Sendable {
    enum Outcome: String, Sendable {
        /// One service explains the text clearly better than every other.
        case matched
        /// Readable, fits a service, but another fits almost as well.
        case ambiguous
        /// Readable text that fits no listed service.
        case unlisted
        /// Too little text.
        case unreadable
    }

    var outcome: Outcome
    var best: CandidateScore?
    var runnerUp: CandidateScore?
    var margin: Double
    /// How far this one frame can be trusted, 0–1.
    var confidence: Double
    /// The text fits several other departures about equally and the rider's display clearly not: the one to name and
    /// how far to trust it. Whichever it is, it is not the rider's.
    var notYours: (candidate: DisplayCandidate, confidence: Double)?

    static let unreadable = BoardMatch(
        outcome: .unreadable,
        best: nil,
        runnerUp: nil,
        margin: 0,
        confidence: 0,
        notYours: nil
    )
}

/// Closed-set reading of a vehicle's display: the text is compared with the services that can actually stop here, and a
/// service only wins when it explains the glyphs clearly better than every other one (apps/web/src/arcore.ts `match`).
nonisolated enum DisplayMatcher {
    static let destinationAccept = 0.8
    static let destinationAcceptWithLine = 0.7
    static let marginAccept = 0.25
    static let unlistedBelow = 0.5
    /// "Not yours" names at most this many departures the text fits equally.
    static let notYoursMax = 3
    static let positionWeight = 0.3

    static let ignored: Set<String> = [
        "bernmobil",
        "hybrid",
        "postauto",
        "sbb",
        "bls",
        "vbz",
        "bvb",
        "tpg",
        "tl",
        "rbs",
        "linie",
        "line",
        "ligne"
    ]
    static let via: Set<String> = ["via", "uber", "ia", "vla", "vio", "va", "ria", "wia"]

    // MARK: Rows

    struct Row {
        var words: [String]
        var routeTokens: [String]
        var destinationWords: [String]
        var weight: Double
        var score: Double
        var isVia: Bool
        var letterCount: Int
    }

    static func rows(_ texts: [SeenText]) -> [Row] {
        let usable = stableSorted(texts.filter { $0.score.isFinite && $0.score >= 0.3 && !$0.box.isEmpty }) {
            $0.box.midY < $1.box.midY
        }
        let tallest = usable.filter { DisplayText.hasLetter($0.text) }.map(\.box.h).max() ?? 0
        var groups: [[SeenText]] = []
        for t in usable {
            if let i = groups.firstIndex(where: { grp in
                let r = grp[0], h = max(r.box.h, t.box.h), ratio = t.box.h / max(r.box.h, 0.000001)
                return abs(r.box.midY - t.box.midY) <= h * 0.35 && ratio <= 2.2 && ratio >= 0.45
            }) {
                groups[i].append(t)
            } else {
                groups.append([t])
            }
        }
        var rows: [Row] = []
        var seen = Set<String>()
        func add(_ value: String, height: Double, score: Double) {
            let ws = DisplayText.words(value).filter { !ignored.contains($0) }
            let key = ws.joined(separator: " ")
            guard !ws.isEmpty, !seen.contains(key) else { return }
            seen.insert(key)
            let routes = ws.filter { w in
                DisplayText.isRouteToken(w) && !w.drop(while: \.isASCIILetter).hasPrefix("0")
            }.map(DisplayText.lineKey)
            let dest = ws.filter { !DisplayText.isRouteToken($0) }
            rows.append(Row(words: ws, routeTokens: routes, destinationWords: dest,
                            weight: tallest > 0 ? (height >= tallest * 0.75 ? 1 : 0.8) : 1, score: score,
                            isVia: ws.count > 1 && via.contains(ws[0]),
                            letterCount: dest.joined().filter(\.isASCIILetter).count))
        }
        for g in groups {
            if g.count > 1 {
                add(stableSorted(g) { $0.box.x < $1.box.x }.map(\.text).joined(separator: " "),
                    height: g.map(\.box.h).max()!, score: g.map(\.score).min()!)
            }
            for t in g { add(t.text, height: t.box.h, score: t.score) }
        }
        return rows
    }

    struct Window {
        var bytes: [Int]
        var text: String
        var weight: Double
        var score: Double
    }

    static func windows(_ rows: [Row]) -> [Window] {
        var out: [Window] = []
        var index: [String: Int] = [:]
        for row in rows {
            let ws = row.isVia ? Array(row.destinationWords.dropFirst()) : row.destinationWords
            let weight = (row.isVia ? 0.7 : 1) * row.weight
            for s in ws.indices {
                var str = ""
                for e in s ..< min(ws.count, s + 6) {
                    str += ws[e]
                    if str.count > 48 { break }
                    let w = Window(
                        bytes: DisplayText.bytes(str),
                        text: ws[s ... e].joined(separator: " "),
                        weight: weight,
                        score: row.score
                    )
                    if let at = index[str] {
                        if out[at]
                            .weight < weight || (out[at].weight == weight && out[at].score < row.score) { out[at] = w }
                    } else {
                        index[str] = out.count
                        out.append(w)
                    }
                }
            }
        }
        return out
    }

    static func score(_ c: DisplayCandidate, windows wins: [Window], routeTokens: [String]) -> CandidateScore {
        var vs = DisplayText.weightedVariants(c.destination)
        for v in c.vias.prefix(4).flatMap(DisplayText.weightedVariants) {
            vs.append(DisplayText.Variant(words: v.words, weight: v.weight * 0.9))
        }
        var best = 0.0, bestText = "", bestScore = 1.0
        for v in vs {
            let target = DisplayText.bytes(v.words.joined())
            if target.isEmpty { continue }
            for w in wins {
                let weight = v.weight * w.weight, a = w.bytes.count, b = target.count
                if a > b * 2 + 4 { continue }
                if Double(min(a, b)) / Double(max(a, b)) * weight <= best { continue }
                let sim = DisplayText.similarity(bytes: target, w.bytes) * weight
                if sim > best { best = sim; bestText = w.text; bestScore = w.score }
            }
        }
        let key = DisplayText.lineKey(c.line)
        let line: LineEvidence
        if routeTokens.isEmpty { line = .unseen }
        else if routeTokens.contains(key) { line = .exact }
        else if routeTokens
            .contains(where: { DisplayText.confusionKey($0) == DisplayText.confusionKey(key) }) { line = .confusable }
        else if routeTokens
            .contains(where: { $0.count < key.count && (key.hasSuffix($0) || key.hasPrefix($0)) }) { line = .unseen }
        else { line = .contradicted }
        return CandidateScore(candidate: c, destination: best, line: line, observed: bestText, ocrScore: bestScore)
    }

    static func accepted(_ s: CandidateScore) -> Bool {
        s.destination >= destinationAccept
            || (s.destination >= destinationAcceptWithLine && (s.line == .exact || s.line == .confusable))
    }

    // MARK: Matching

    /// Compare one frame's display text with every candidate. positions: likelihoods per identity (0–1).
    static func match(_ texts: [SeenText], candidates: [DisplayCandidate], positions: [String: Double] = [:],
                      notYoursRule: Bool = true) -> BoardMatch
    {
        let rows = rows(texts)
        let routeTokens = rows.flatMap(\.routeTokens)
        if candidates.isEmpty || !(rows.contains { $0.letterCount >= 3 } || !routeTokens.isEmpty) { return .unreadable }
        // one per display; the rider's own wins a tie, the likeliest in view keeps its rank
        var order: [String] = []
        var byID: [String: DisplayCandidate] = [:]
        for c in candidates where !c.line.isEmpty && !c.destination.isEmpty {
            let k = c.identity
            if let old = byID[k] {
                if c.isExpected && !old.isExpected {
                    var n = c
                    n.rank = max(c.rank, old.rank)
                    byID[k] = n
                } else if c.rank > old.rank {
                    byID[k]!.rank = c.rank
                }
            } else {
                byID[k] = c
                order.append(k)
            }
        }
        let wins = windows(rows)
        let scores = stableSorted(order.map { k -> CandidateScore in
            var s = score(byID[k]!, windows: wins, routeTokens: routeTokens)
            s.position = positions[k] ?? 0
            return s
        }) { $0.total > $1.total }
        guard let best = scores.first else { return .unreadable }
        let runnerUp = scores.dropFirst().first { !DisplayCandidate.sameDisplay($0.candidate, best.candidate) }
        let margin = best.total - (runnerUp?.total ?? 0)
        let readable = rows.contains { $0.letterCount >= 4 }
        let outcome: BoardMatch.Outcome
        if accepted(best) && best.line != .contradicted { outcome = margin >= marginAccept ? .matched : .ambiguous }
        else if readable && best.destination < unlistedBelow { outcome = .unlisted }
        else { outcome = readable ? .ambiguous : .unreadable }
        return BoardMatch(outcome: outcome, best: best, runnerUp: runnerUp, margin: margin,
                          confidence: confidence(outcome, best, margin),
                          notYours: outcome == .ambiguous && notYoursRule ? notYours(scores, best: best) : nil)
    }

    /// The text fits other departures (all about equally, none the rider's) and the rider's display clearly not.
    static func notYours(_ scores: [CandidateScore],
                         best: CandidateScore) -> (candidate: DisplayCandidate, confidence: Double)?
    {
        guard let own = scores.first(where: { $0.candidate.isExpected }),
              !best.candidate.isExpected,
              !DisplayCandidate.sameDisplay(best.candidate, own.candidate) else { return nil }
        // as clear a read as one the matcher accepts on its own
        if best.line == .contradicted || !accepted(best) { return nil }
        if own.destination >= unlistedBelow || own.line == .exact || own.line == .confusable || best.total - own
            .total < marginAccept { return nil }
        let close = scores.filter { best.total - $0.total < marginAccept }
        if close
            .contains(where: { $0.candidate.isExpected || DisplayCandidate.sameDisplay($0.candidate, own.candidate) })
        {
            return nil
        }
        let conf = min(1, best.destination) * best.line.trust * (0.6 + 0.4 * min(1, max(0, best.ocrScore)))
        var kinds: [DisplayCandidate] = []
        for x in close
            where !kinds
            .contains(where: { DisplayCandidate.sameDisplay($0, x.candidate) }) { kinds.append(x.candidate) }
        if kinds.count > notYoursMax { return nil }
        if kinds.count == 1 { return (kinds[0], conf) }
        return (groupName(kinds), conf)
    }

    /// One name for several departures, the likeliest in view first; one destination when they all go there.
    static func groupName(_ cs: [DisplayCandidate]) -> DisplayCandidate {
        let sorted = stableSorted(cs) { a, b in
            if a.rank != b.rank { return a.rank > b.rank }
            return DisplayText.lineKey(a.line)
                .compare(DisplayText.lineKey(b.line), options: .numeric) == .orderedAscending
        }
        var lines: [String] = []
        for c in sorted where !lines.contains(c.line) { lines.append(c.line) }
        let same = sorted.allSatisfy { DisplayText.sameDestination($0.destination, sorted[0].destination) }
        return DisplayCandidate(
            line: lines.joined(separator: "/"),
            destination: same ? sorted[0].destination : "",
            group: sorted
        )
    }

    /// How far one frame's reading can be trusted (0–1): destination fit × numeral × margin × the OCR's own score.
    static func confidence(_ outcome: BoardMatch.Outcome, _ best: CandidateScore?, _ margin: Double) -> Double {
        guard outcome != .unreadable, let best else { return 0 }
        let m = 0.5 + 0.5 * min(1, max(0, margin) / 0.5)
        return min(1, best.destination) * best.line.trust * m * (0.6 + 0.4 * min(1, max(0, best.ocrScore)))
    }
}

/// A sort that keeps equal elements in their order (as JavaScript's), which the matcher's ties rely on.
nonisolated func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
    items.enumerated().sorted { a, b in
        if less(a.element, b.element) { return true }
        if less(b.element, a.element) { return false }
        return a.offset < b.offset
    }.map(\.element)
}
