import Foundation

/// One departure on the Kante board (`Due`).
nonisolated struct BoardEntry: Sendable {
    enum State: Sendable { case approaching, atStop, departed }

    var tripID: String?
    var serviceDate: String?
    var line: String
    var headsign: String
    var vias: [String] = []
    var quayID: String?
    var quayLabel: String?
    var state: State?
    /// Seconds from the board's `t` to its arrival here (departure where it starts here).
    var etaS: Double?
    /// Nil: it only sets down here (no departure).
    var dep: Double?
    /// False: riders may not board it here.
    var pickup = true
    var cancelled = false
    /// Does it call at the rider's stop after this one? Nil: not told.
    var servesTo: Bool?
    /// Its time is live, not only the timetable's.
    var live = false
}

nonisolated struct VehicleBoard: Sendable {
    /// When the phone got it (seconds).
    var at: Double
    var entries: [BoardEntry]
    /// The engine says nothing is missing. Without it there is no green.
    var complete: Bool
}

/// The ride the rider wants to board here.
nonisolated struct RideToBoard: Sendable, Equatable {
    var line: String
    var destination: String
    var vias: [String] = []
    /// "bus", "tram" …
    var mode: String?
    /// The planned trip: the board's entry with this trip and day is the rider's run.
    var tripID: String?
    var serviceDate: String?
    var quayID: String?
    var quayLabel: String?
    /// The ride's stops before where the rider gets off: the same line showing one of them is a short turn.
    var stopsBefore: [String] = []
    /// Planned departure here, unix seconds.
    var dep: Double?
}

/// What a vehicle on screen may carry.
nonisolated struct VehicleLabel: Sendable, Equatable {
    enum Kind: String, Sendable { case none, neutral, green, red }
    var track: Int
    var box: TextBox
    var kind: Kind
    var text: String
    var reason: String
}

/// The limits of apps/web/src/artrack.ts (`AR_LIMITS`).
nonisolated struct TrackLimits: Sendable {
    var iouMatch = 0.2
    var ambiguousRatio = 0.7
    var blipHits = 2
    var holdsMin = 0.05
    var jumpW: [(Double, Double)] = [(0.2, 1.66), (0.4, 1.76), (0.6, 1.99), (0.8, 2.37), (1.0, 2.78)]
    var jumpH: [(Double, Double)] = [(0.2, 1.31), (0.4, 1.42), (0.6, 1.61), (0.8, 1.77), (1.0, 2.0)]
    var iouCrossing = 0.3
    var lostS = 1.2
    var sameFrameS = 0.12
    var shownS = 0.6
    var panMax = 0.25
    var historyS = 6.0
    var historyGapS = 0.8
    var lateS = 4.0
    var holdS = 8.0
    var boardStaleS = 40.0
    var boardMatchS = 300.0
    var redFrames = 2
    var latchFrames = 2
    var latchS = 6.0
    var memoryS = 20.0
    var pictureMin = 0.35
    var latchSingleMin = 0.8
    var forgetFrames = 2
    var splitGap = 0.12
    var recheckS = 1.5
}

/// Which box on screen is which vehicle, which display read belongs to which vehicle, and what label each may carry:
/// a port of the web app's apps/web/src/artrack.ts. Safety is in structural rules, not tuned numbers:
/// - Every vehicle is a track; a read goes to the track whose box held its text when the picture was taken. A track
///   whose identity may have swapped (crossing, ambiguous match, fast pan) loses its reads and label.
/// - Green only when the display matcher accepts the track's own reads, the board is fresh and complete, and every run
///   due here with that display boards here and serves the rider's stop.
/// - Red only from text naming something (another departure, a short turn, out of service), in two distinct pictures,
///   on a fresh board. Timing never paints a vehicle.
/// Times are seconds.
nonisolated final class VehicleSession {
    final class Track {
        let id: Int
        var box: TextBox
        var score: Double
        let born: Double
        var lastSeen: Double
        var hits = 1
        var history: [(at: Double, box: TextBox)]
        var readings: [DisplayReading] = []
        var decision: VehicleDecision?
        var decidedAt = -Double.infinity
        var contestedAt = -Double.infinity
        var memory: Memory?
        var twoAt = -Double.infinity
        var named: [Named] = []
        var against: [(at: Double, frame: String)] = []
        var lastRead = -Double.infinity

        init(id: Int, box: TextBox, score: Double, at: Double) {
            self.id = id; self.box = box; self.score = score; born = at; lastSeen = at
            history = [(at, box)]
        }
    }

    struct Memory {
        var key: String
        var decision: VehicleDecision
        var since: Double
        var lastSupport: Double
        var frames: Int
        var support: [DisplayReading]
        var board: String
    }

    struct Named {
        var key: String
        var at: Double
        var frame: String
        var decision: VehicleDecision
        var reading: DisplayReading
    }

    struct Says {
        var key: String
        var decision: VehicleDecision
        var strength: Double
    }

    let ride: RideToBoard
    let limits: TrackLimits
    private(set) var tracks: [Track] = []
    private var gone: [Track] = []
    private var nextID = 1
    private(set) var board: VehicleBoard?
    private(set) var lastDetections = -Double.infinity
    private var derot = (on: false, better: 0, worse: 0)
    private var readTurn = 0
    private static var frameSeq = 0
    private static let frameLock = NSLock()

    init(ride: RideToBoard, limits: TrackLimits = TrackLimits()) {
        self.ride = ride
        self.limits = limits
    }

    var gyroShiftInUse: Bool { derot.on }

    private func contest(_ t: Track, _ at: Double) {
        t.contestedAt = at; t.readings = []; t.decision = nil; t.memory = nil; t.named = []; t.against = []
    }

    /// Identity in some doubt (its box jumped in size): a remembered display is hidden until a later picture says it
    /// again; a track with nothing remembered is revoked.
    private func doubt(_ t: Track, _ at: Double, _ why: String) {
        guard t.memory != nil else { contest(t, at); return }
        if !t.against.contains(where: { $0.frame == why && $0.at == at }) { t.against.append((at, why)) }
        if t.against.count >= limits.forgetFrames { contest(t, at) }
    }

    private static func jumpLimit(_ table: [(Double, Double)], _ dt: Double) -> Double {
        if dt <= table[0].0 { return table[0].1 }
        for i in 1 ..< table.count {
            let (t1, v1) = table[i], (t0, v0) = table[i - 1]
            if dt <= t1 { return v0 + (v1 - v0) * (dt - t0) / (t1 - t0) }
        }
        return table[table.count - 1].1
    }

    // MARK: Detections

    /// A new set of vehicle boxes (one picture, taken at `at`). shift: how far the phone's turn moved the picture since
    /// the last one, as a fraction of its width and height; pan: how far it turned (default: the shift's length).
    func detections(_ dets: [VehicleDetection], at: Double, shift: (dx: Double, dy: Double)? = nil,
                    pan: Double? = nil)
    {
        let L = limits
        guard at > lastDetections else { return }
        let live = tracks.filter { at - $0.lastSeen <= L.lostS }
        let use = derot.on ? shift : nil
        let turned = pan ?? shift.map { hypot($0.dx, $0.dy) } ?? 0
        if turned > L.panMax { for t in live { contest(t, at) } }
        func shifted(_ b: TextBox,
                     _ s: (dx: Double, dy: Double)?) -> TextBox
        {
            s.map { b.offset(dx: $0.dx, dy: $0.dy) } ?? b
        }
        let pred = live.map { shifted($0.box, use) }
        // learn whether the gyro shift helps, with one vehicle and one box in view only
        if let shift, hypot(shift.dx, shift.dy) > 0.03, live.count == 1, dets.count == 1 {
            for t in live {
                let raw = dets.map { t.box.iou($0.box) }.max() ?? 0
                let moved = dets.map { shifted(t.box, shift).iou($0.box) }.max() ?? 0
                if max(raw, moved) >= L.iouMatch { if moved >= raw { derot.better += 1 } else { derot.worse += 1 } }
            }
            if !derot.on && derot.better >= 8 && derot.better >= 4 * derot.worse { derot.on = true }
            if derot.on && derot.worse * 2 > derot.better { derot.on = false }
        }
        let m = live.indices.map { i in dets.map { pred[i].iou($0.box) } }
        var pairs: [(Int, Int, Double)] = []
        for (i, row) in m
            .enumerated() { for (j, v) in row.enumerated() where v >= L.iouMatch { pairs.append((i, j, v)) } }
        pairs = stableSorted(pairs) { $0.2 > $1.2 }
        var tUsed = Set<Int>(), dUsed = Set<Int>()
        var matched: [(Int, Int)] = []
        var jumped = Set<Int>()
        /// A box seen in one detection only, smaller than half of a remembered vehicle's box that did not jump: flicker
        /// on a part of that vehicle, not a second vehicle.
        func flicker(_ hits: Int, _ box: TextBox, _ of: Track) -> Bool {
            let was = (of.history.count >= 2 ? of.history[of.history.count - 2] : of.history[of.history.count - 1]).box
            return hits < L.blipHits && of.memory != nil && !jumped.contains(of.id) && box.area < 0.5 * min(
                was.area,
                of.box.area
            )
        }
        for (i, j, v) in pairs {
            if tUsed.contains(i) || dUsed.contains(j) { continue }
            tUsed.insert(i); dUsed.insert(j); matched.append((i, j))
            let t = live[i]
            let rivalDet = m[i].enumerated().contains { k, w in k != j && w >= L.iouMatch && w >= v * L.ambiguousRatio }
            let rivalTracks = live.indices
                .filter { k in k != i && m[k][j] >= L.iouMatch && m[k][j] >= v * L.ambiguousRatio }.map { live[$0] }
            if rivalDet || !rivalTracks.isEmpty {
                contest(t, at)
                rivalTracks.forEach { contest($0, at) }
            }
            if let shift, hypot(shift.dx, shift.dy) > 0.03 {
                let other = use != nil ? t.box : shifted(t.box, shift)
                var bestK = -1, bestV = L.iouMatch
                for (k2, dd) in dets.enumerated() {
                    let w = other.iou(dd.box)
                    if w >= bestV { bestV = w; bestK = k2 }
                }
                if bestK >= 0 && bestK != j { contest(t, at) }
            }
            let d = dets[j]
            let wr = max(d.box.w / t.box.w, t.box.w / d.box.w), hr = max(d.box.h / t.box.h, t.box.h / d.box.h)
            let dt = at - t.lastSeen
            if wr > Self.jumpLimit(L.jumpW, dt) || hr > Self.jumpLimit(L.jumpH, dt) { jumped.insert(t.id) }
            t.box = d.box; t.score = d.score; t.lastSeen = at; t.hits += 1
            t.history.append((at, d.box))
            t.history.removeAll { $0.at < at - L.historyS }
        }
        // a vehicle that vanished where another track's box now is: the track that took that box is in doubt
        for (i, u) in live.enumerated() where !tUsed.contains(i) {
            for (k, j) in matched {
                let p = pred[i], b = dets[j].box
                if p.iou(b) > 0.05 || p.share(inside: b) > 0.3 {
                    if !flicker(u.hits, p, live[k]) { contest(live[k], at) }
                }
            }
        }
        for (j, d) in dets.enumerated() where !dUsed.contains(j) {
            tracks.append(Track(id: nextID, box: d.box, score: d.score, at: at))
            nextID += 1
        }
        for t in tracks where jumped.contains(t.id) && (t.memory != nil || t.decision != nil || !t.readings.isEmpty) {
            doubt(t, at, "box_jump")
        }
        // crossings: two vehicles overlapping heavily, or swapping sides while they overlap
        let seen = tracks.filter { $0.lastSeen == at }
        for a in seen.indices {
            for b in seen.indices where b > a {
                let A = seen[a], B = seen[b], o = A.box.iou(B.box)
                var crossed = o >= L.iouCrossing
                if !crossed && o > 0 && A.history.count > 1 && B.history.count > 1 {
                    let pa = A.history[A.history.count - 2].box, pb = B.history[B.history.count - 2].box
                    crossed = Self.sign(pa.midX - pb.midX) != Self.sign(A.box.midX - B.box.midX)
                }
                if crossed && !flicker(B.hits, B.box, A) &&
                    !flicker(A.hits, A.box, B) { contest(A, at); contest(B, at) }
                else if crossed { for T in [A, B] where T.memory == nil { contest(T, at) } }
            }
        }
        for t in tracks where t.lastSeen != at { gone.append(t) }
        tracks = tracks.filter { $0.lastSeen == at }
        gone = gone.filter { at - $0.lastSeen <= L.historyS }
        lastDetections = at
    }

    /// The phone is held another way now: nothing lies where it was seen, so every vehicle is a new one until its display is read again.
    func turned() {
        (tracks, gone) = ([], [])
    }

    /// Where track t was at `when`, from its history (nil when that moment is not covered closely enough).
    func boxAt(_ t: Track, _ when: Double) -> TextBox? {
        var before: (at: Double, box: TextBox)?, after: (at: Double, box: TextBox)?
        for s in t.history {
            if s.at <= when { before = s } else { after = s; break }
        }
        if let before, abs(when - before.at) < 1e-6 { return before.box }
        if let before, let after, after.at - before.at <= limits.historyGapS {
            let f = (when - before.at) / (after.at - before.at)
            let a = before.box, b = after.box
            return TextBox(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, a.w + (b.w - a.w) * f, a.h + (b.h - a.h) * f)
        }
        if let before, after == nil, when - before.at <= limits.historyGapS / 2 { return before.box }
        return nil
    }

    // MARK: The board

    func boardFresh(_ now: Double) -> Bool {
        board.map { now - $0.at <= limits.boardStaleS } ?? false
    }

    /// How likely a departure is in view now, from its live time; only orders "not yours" names.
    func inView(_ e: BoardEntry, _ now: Double) -> Double {
        guard e.live, let etaS = e.etaS, let board else { return 0.3 }
        let eta = etaS - (now - board.at)
        if e.state == .atStop { return 1 }
        if e.state == .departed || eta < -60 { return eta > -120 ? 0.3 : 0.1 }
        return eta <= 60 ? 0.9 : eta <= 180 ? 0.6 : eta <= 300 ? 0.3 : 0.1
    }

    /// What the matcher compares with: the departures due here. A stale board still tells displays apart for the
    /// neutral text for a while; it never makes a label green or red.
    func expectation(_ now: Double) -> RideExpectation {
        var cands: [DisplayCandidate] = []
        if let board, now - board.at <= limits.boardMatchS {
            cands = board.entries.filter { !$0.line.isEmpty && !$0.headsign.isEmpty && !$0.cancelled }
                .map { DisplayCandidate(line: $0.line, destination: $0.headsign, vias: $0.vias, rank: inView($0, now)) }
        }
        return RideExpectation(
            line: ride.line,
            destination: ride.destination,
            vias: ride.vias,
            board: cands,
            stopsBefore: ride.stopsBefore
        )
    }

    /// A new board (Kante Due).
    func setBoard(_ b: VehicleBoard) {
        board = b
        for t in tracks where !t.readings.isEmpty || t.memory != nil { decideTrack(t, b.at) }
    }

    // MARK: Reads

    /// Display text read on the picture captured at `capturedAt`, arriving at `now`. Each track gets the text that lay
    /// on its own box at that moment.
    func words(_ texts: [SeenText], capturedAt: Double, now: Double) {
        let L = limits
        let f: String = Self.frameLock.withLock { Self.frameSeq += 1; return "ar\(Self.frameSeq)" }
        if now - capturedAt > L.lateS || capturedAt > now + 0.05 { return }
        let placed = tracks.map { (t: $0, box: boxAt($0, capturedAt), owner: $0.contestedAt < capturedAt) }
            + gone.map { (t: $0, box: boxAt($0, capturedAt), owner: false) }
        for p in placed {
            guard let box = p.box, p.owner else { continue }
            let t = p.t
            let others = placed.filter { $0.t !== t }.compactMap(\.box)
            var read = VehicleReader.read(texts, detection: VehicleDetection(box: box, score: t.score), others: others,
                                          at: capturedAt, frameID: "\(f):\(t.id)")
            if read.raw.isEmpty && read.observed.isEmpty { continue }
            if !read.ambiguous && twoDisplays(read.observed, box, now) { read.ambiguous = true; t.twoAt = max(
                t.twoAt,
                capturedAt
            ) }
            let twinIndex = t.readings.firstIndex { abs($0.at - capturedAt) <= L.sameFrameS }
            var r = twinIndex.map { Self.join(t.readings[$0], read, "\(f):\(t.id)") } ?? read
            if twinIndex != nil && !r
                .ambiguous && twoDisplays(r.observed, box, now)
            { r.ambiguous = true; t.twoAt = max(
                t.twoAt,
                capturedAt
            ) }
            if let twinIndex { t.readings.remove(at: twinIndex) }
            t.readings.append(r)
            t.readings = stableSorted(t.readings) { $0.at < $1.at }
            let newest = t.readings.last!.at
            t.readings = t.readings.filter { newest - $0.at <= 2 }
            let kept = t.readings.contains { $0.frameID == r.frameID && $0.at == r.at }
            decideTrack(t, now, fresh: kept ? r : nil)
        }
    }

    /// Two reads of one picture as one reading.
    static func join(_ a: DisplayReading, _ b: DisplayReading, _ frameID: String) -> DisplayReading {
        var observed = a.observed
        for t in b.observed
            where !observed.contains(where: { $0.text == t.text && $0.box.iou(t.box) > 0.5 }) { observed.append(t) }
        let pa = a.line != nil && a.destination != nil ? a.line! + "|" + a.destination! : nil
        let pb = b.line != nil && b.destination != nil ? b.line! + "|" + b.destination! : nil
        let clash = pa != nil && pb != nil && pa != pb
        let pick = pa != nil ? a : pb != nil ? b : nil
        var raw = a.raw
        for x in b.raw where !raw.contains(x) { raw.append(x) }
        return DisplayReading(
            frameID: frameID,
            at: a.at,
            line: clash ? nil : pick?.line,
            destination: clash ? nil : pick?.destination,
            outOfService: a.outOfService || b.outOfService,
            ambiguous: a.ambiguous || b.ambiguous || clash,
            raw: raw,
            observed: Array(observed.prefix(24)),
            frameQuality: max(a.frameQuality, b.frameQuality)
        )
    }

    /// Text groups side by side in one box that each match a listed display: the box holds two vehicles.
    func twoDisplays(_ observed: [SeenText], _ box: TextBox, _ now: Double) -> Bool {
        let letters = stableSorted(observed.filter { Self.hasThreeLetters($0.text) }) { $0.box.x < $1.box.x }
        guard letters.count >= 2 else { return false }
        var groups: [[SeenText]] = [[letters[0]]]
        for w in letters.dropFirst() {
            let right = groups[groups.count - 1].map(\.box.maxX).max()!
            if w.box.x - right > limits.splitGap * box.w { groups.append([w]) }
            else { groups[groups.count - 1].append(w) }
        }
        guard groups.count >= 2 else { return false }
        let e = expectation(now)
        let cands = [DisplayCandidate(line: e.line, destination: e.destination, vias: e.vias)] + e.board
        let routes = observed.filter { DisplayText.isRouteToken(DisplayText.lineKey($0.text)) }
        let matched = groups.filter { g in
            let x0 = g.map(\.box.x).min()! - box.w * 0.1, x1 = g.map(\.box.maxX).max()! + box.w * 0.1
            let withRoute = g + routes.filter { r in r.box.x >= x0 && r.box.maxX <= x1 && !g.contains(r) }
            return DisplayMatcher.match(withRoute, candidates: cands).outcome == .matched
        }
        return matched.count >= 2
    }

    /// Math.sign: −1, 0 or 1.
    static func sign(_ v: Double) -> Int {
        v > 0 ? 1 : v < 0 ? -1 : 0
    }

    /// /\p{L}{3}/: three letters in a row.
    static func hasThreeLetters(_ s: String) -> Bool {
        var run = 0
        for scalar in s.unicodeScalars {
            run = DisplayText.isLetter(scalar) ? run + 1 : 0
            if run >= 3 { return true }
        }
        return false
    }

    /// What a decision names: the rider's display, another listed one, a short turn, out of service; nil: nothing.
    static func keyOf(_ d: VehicleDecision) -> String? {
        if d.state == .match { return "mine" }
        guard d.state == .wrong else { return nil }
        if d.reason == "out_of_service" { return "out_of_service" }
        if let o = d.other { return "other:" + o.identity }
        if d.reason == "display_short_turn_before_alighting" { return "short_turn" }
        return nil
    }

    /// What one picture says on its own: the listed display it matches clearly, or out of service.
    func pictureSays(_ r: DisplayReading, _ now: Double) -> Says? {
        if r.ambiguous { return nil }
        if r.outOfService { return Says(
            key: "out_of_service",
            decision: VehicleDecision(.wrong, "out_of_service", frames: 1),
            strength: 0
        ) }
        let e = expectation(now)
        let own = DisplayCandidate(line: e.line, destination: e.destination, vias: e.vias, isExpected: true)
        let alternatives = e.board.filter { !DisplayCandidate.sameDisplay($0, own) }
        if e.board.isEmpty || r.observed.isEmpty { return nil }
        if alternatives.isEmpty {
            let m1 = DisplayMatcher.match(r.observed.filter { $0.score >= 0.7 }, candidates: [own])
            guard m1.outcome == .matched, let b = m1.best, b.line == .exact, b.destination >= 0.85 else { return nil }
            return Says(
                key: "mine",
                decision: VehicleDecision(
                    .match,
                    "display_matches",
                    basis: .consensus,
                    confidence: m1.confidence,
                    frames: 1
                ),
                strength: m1.confidence * r.frameQuality
            )
        }
        let m = DisplayMatcher.match(r.observed, candidates: [own] + alternatives)
        let ny = m.outcome == .ambiguous ? m.notYours : nil
        let conf = ny?.confidence ?? m.confidence
        guard m.outcome == .matched || ny != nil, let best = m.best,
              conf * r.frameQuality >= limits.pictureMin else { return nil }
        let c = ny?.candidate ?? best.candidate
        let strength = conf * r.frameQuality
        if c.isExpected {
            return Says(
                key: "mine",
                decision: VehicleDecision(
                    .match,
                    "display_matches",
                    basis: .consensus,
                    confidence: m.confidence,
                    frames: 1
                ),
                strength: strength
            )
        }
        let shortTurn = c.group == nil && DisplayText.lineKey(c.line) == DisplayText.lineKey(e.line)
            && e.stopsBefore.contains { DisplayText.sameDestination($0, c.destination) }
        return Says(key: "other:" + c.identity,
                    decision: VehicleDecision(
                        .wrong,
                        shortTurn ? "display_short_turn_before_alighting" : "display_matches_other_departure",
                        other: c,
                        observed: "\(c.line) \(c.destination)",
                        basis: .consensus,
                        confidence: m.confidence,
                        frames: 1
                    ),
                    strength: strength)
    }

    /// Two things pictures said agree: the same key, or two other departures where one is a group holding the other.
    static func agree(_ ka: String?, _ da: VehicleDecision?, _ kb: String?, _ db: VehicleDecision?) -> Bool {
        guard let ka, let kb else { return false }
        if ka == kb { return true }
        guard let a = da?.other, let b = db?.other, ka.hasPrefix("other:"), kb.hasPrefix("other:") else { return false }
        return (a.group ?? [a]).contains { x in (b.group ?? [b]).contains { y in DisplayCandidate.sameDisplay(x, y) } }
    }

    /// Does reading r speak against what the track remembers?
    private func contradicts(_ t: Track, _ r: DisplayReading, _ own: String?, _ now: Double,
                             _ said: VehicleDecision?) -> Bool
    {
        let m = t.memory!
        if let own { return !Self.agree(own, said, m.key, m.decision) }
        if r.ambiguous { return true }
        if r.outOfService { return m.key != "out_of_service" }
        if m.key == "mine" { return VehicleReader.credibleContradiction(r, expected: expectation(now)) }
        if m.key.hasPrefix("other:"), let o = m.decision.other {
            return (o.group ?? [o]).allSatisfy {
                VehicleReader.credibleContradiction(
                    r,
                    expected: RideExpectation(line: $0.line, destination: $0.destination, vias: $0.vias)
                )
            }
        }
        return false
    }

    private func boardKey(_ now: Double) -> String {
        Set(expectation(now).board.map(\.identity)).sorted()
            .joined(separator: ";")
    }

    /// A box that holds most of another vehicle's box now: not one vehicle.
    private func holdsAnother(_ t: Track) -> Bool {
        tracks
            .contains { o in
                o !== t && o.lastSeen == t.lastSeen && o.box.share(inside: t.box) >= 0.8 && o.box.area >= limits
                    .holdsMin * t.box.area
            }
    }

    private func decideTrack(_ t: Track, _ now: Double, fresh: DisplayReading? = nil) {
        let L = limits
        guard let newest = t.readings.last else {
            t.decision = nil
            if t.memory != nil && fresh == nil { recheck(t, now) }
            return
        }
        let d = VehicleReader.decide(t.readings, lastSeen: newest.at, expected: expectation(now), now: newest.at)
        t.decision = d
        t.decidedAt = newest.at
        guard let fresh else { if t.memory != nil { recheck(t, now) }; return }
        let at = fresh.at, said = pictureSays(fresh, now), own = said?.key
        let samePicture = { (x: Double) in abs(x - at) <= L.sameFrameS }
        if let said,
           !t.named
               .contains(where: { Self.agree($0.key, $0.decision, said.key, said.decision) && samePicture($0.at) })
        {
            t.named.append(Named(key: said.key, at: at, frame: fresh.frameID, decision: said.decision, reading: fresh))
        }
        let latest = max(t.named.map(\.at).max() ?? at, at)
        t.named = t.named.filter { latest - $0.at <= L.latchS }
        if var mem = t.memory {
            if let said, Self.agree(own, said.decision, mem.key, mem.decision) {
                if at > mem.lastSupport { mem.lastSupport = at }
                if !mem.support.contains(where: { samePicture($0.at) }) {
                    mem.frames += 1
                    mem.support = Array((mem.support + [fresh]).suffix(6))
                }
                t.memory = mem
                t.against = t.against.filter { $0.at > at }
            } else if contradicts(t, fresh, own, now, said?.decision) {
                if !t.against.contains(where: { samePicture($0.at) }) { t.against.append((at, fresh.frameID)) }
                if t.against.count >= L.forgetFrames { contest(t, now) }
            }
            return
        }
        // latch only on a fresh, complete board, never near a read of two displays, never on a box over another's
        guard boardFresh(now), board!.complete, abs(at - t.twoAt) > L.latchS, newest.at - t.twoAt > L.latchS,
              !holdsAnother(t) else { return }
        if t.readings.contains(where: \.ambiguous) { return }
        func support(_ key: String, _ dec: VehicleDecision) -> [DisplayReading] {
            t.named.filter { Self.agree($0.key, $0.decision, key, dec) }.map(\.reading)
                + t.readings.filter { x in
                    guard let p = pictureSays(x, now) else { return false }
                    return Self.agree(p.key, p.decision, key, dec) && !t.named
                        .contains { $0.reading.frameID == x.frameID && $0.reading.at == x.at }
                }
        }
        func allAgree(_ key: String, _ dec: VehicleDecision) -> Bool {
            t.named.allSatisfy { Self.agree($0.key, $0.decision, key, dec) }
                && t.named.indices.allSatisfy { i in t.named.indices.allSatisfy { j in
                    j <= i || Self.agree(t.named[i].key, t.named[i].decision, t.named[j].key, t.named[j].decision)
                } }
        }
        if let k = Self.keyOf(d), (d.frames ?? 0) >= L.latchFrames, allAgree(k, d) {
            t.memory = Memory(
                key: k,
                decision: d,
                since: at,
                lastSupport: at,
                frames: d.frames ?? 0,
                support: support(k, d),
                board: boardKey(now)
            )
        } else if let said {
            let same = t.named.filter { Self.agree($0.key, $0.decision, said.key, said.decision) }
            let enough = same.count >= L.latchFrames || (said.key == "mine" && said.strength >= L.latchSingleMin)
            if enough && allAgree(said.key, said.decision) {
                t.memory = Memory(
                    key: said.key,
                    decision: said.decision,
                    since: same.first?.at ?? at,
                    lastSupport: at,
                    frames: same.count,
                    support: support(said.key, said.decision),
                    board: boardKey(now)
                )
            }
        }
        if t.memory != nil { t.against = [] }
    }

    /// The board's departures changed: a remembered display must still be what its own pictures say against them.
    private func recheck(_ t: Track, _ now: Double) {
        guard let m = t.memory else { return }
        let key = boardKey(now)
        if key == m.board { return }
        let says = m.support.map { pictureSays($0, now) }
        let ok = says.compactMap { $0 }.filter { Self.agree($0.key, $0.decision, m.key, m.decision) }
        let enough = ok.count >= limits
            .latchFrames || (m.key == "mine" && ok.contains { $0.strength >= limits.latchSingleMin })
        if !enough || says
            .contains(where: { $0 != nil && !Self.agree($0!.key, $0!.decision, m.key, m.decision) })
        { contest(
            t,
            now
        ) } else { t.memory!.board = key }
    }

    // MARK: Labels

    private func display(_ line: String, _ dest: String) -> String {
        "\(line) → \(dest)"
    }

    /// "Your bus 10 → Rüti", whole for each kind of vehicle: other languages have another "your" for each.
    static func yours(_ mode: String?, _ text: String) -> String {
        switch mode {
        case "bus": String(localized: "Your bus \(text)")
        case "tram": String(localized: "Your tram \(text)")
        case "train": String(localized: "Your train \(text)")
        case "boat": String(localized: "Your boat \(text)")
        case "cable car": String(localized: "Your cable car \(text)")
        case "metro": String(localized: "Your metro \(text)")
        default: String(localized: "Your ride \(text)")
        }
    }

    /// Runs due here whose display is the rider's, and why green is not allowed (empty: it is).
    func plausibleRuns() -> (runs: [BoardEntry], why: String) {
        guard let board else { return ([], "no_board") }
        let own = DisplayCandidate(line: ride.line, destination: ride.destination)
        let runs = board.entries.filter { !$0.cancelled && !$0.line.isEmpty && !$0.headsign.isEmpty
            && DisplayCandidate.sameDisplay(DisplayCandidate(line: $0.line, destination: $0.headsign), own)
        }
        func isRider(_ e: BoardEntry) -> Bool {
            ride.tripID != nil && e.tripID == ride
                .tripID && (ride.serviceDate == nil || e.serviceDate == ride.serviceDate)
        }
        func serves(_ e: BoardEntry) -> Bool {
            e.servesTo == true || (isRider(e) && e.servesTo == nil)
        }
        let why = runs.isEmpty ? "no_such_run_due"
            : runs.contains(where: { $0.dep == nil || !$0.pickup }) ? "a_run_cannot_be_boarded_here"
            : runs.contains(where: { $0.servesTo == false }) ? "a_run_skips_your_stop"
            : runs.contains(where: { !serves($0) }) ? "stop_served_unknown"
            : ""
        return (runs, why)
    }

    /// The label of every vehicle on screen now. Two that would both be green are both shown neutral.
    func labels(_ now: Double) -> [VehicleLabel] {
        var out = labelsEach(now)
        if out.filter({ $0.kind == .green }).count > 1 {
            for i in out.indices where out[i].kind == .green {
                out[i].kind = .neutral
                out[i].text = String(localized: "Display: \(display(ride.line, ride.destination))")
                out[i].reason = "multiple_matching_vehicles"
            }
        }
        return out
    }

    private func labelsEach(_ now: Double) -> [VehicleLabel] {
        let L = limits
        var out: [VehicleLabel] = []
        let fresh = boardFresh(now)
        for t in tracks where now - t.lastSeen <= L.shownS {
            func label(_ kind: VehicleLabel.Kind, _ text: String, _ reason: String) {
                out.append(VehicleLabel(track: t.id, box: t.box, kind: kind, text: text, reason: reason))
            }
            if holdsAnother(t) { label(.none, "", "box_holds_another"); continue }
            let m = t.memory.flatMap { now - $0.lastSupport <= L.memoryS ? $0 : nil }
            if m != nil && !t.against.isEmpty { label(.none, "", "display_contradicted"); continue }
            var d = t.decision
            if let m {
                d = m.decision
                d!.frames = max(m.decision.frames ?? 0, m.frames)
            }
            if m == nil, d == nil || now - t.decidedAt > L.holdS || t.contestedAt > t.decidedAt {
                label(.none, "", d != nil ? "expired" : "no_read")
                continue
            }
            guard let d else { continue }
            switch d.state {
            case .match:
                let text = display(ride.line, ride.destination)
                let why = board == nil ? "no_board" : !fresh ? "board_stale" : !board!
                    .complete ? "board_incomplete" : plausibleRuns().why
                if !why.isEmpty { label(.neutral, String(localized: "Display: \(text)"), why) }
                else { label(.green, Self.yours(ride.mode, text), d.reason) }
            case .wrong:
                let other = d.other?.name ?? ""
                let text = d.reason == "out_of_service" ? String(localized: "Not in service") : !other
                    .isEmpty ? String(localized: "Not yours: \(other)") : String(localized: "Not yours")
                func onBoard(_ c: DisplayCandidate) -> Bool {
                    board?.entries.contains { !$0.cancelled && !$0.line.isEmpty && !$0.headsign.isEmpty
                        && DisplayCandidate.sameDisplay(DisplayCandidate(line: $0.line, destination: $0.headsign), c)
                    } ?? false
                }
                let listed = d.other == nil || d
                    .reason == "display_short_turn_before_alighting" || (d.other!.group ?? [d.other!])
                    .allSatisfy(onBoard)
                let named = (d.other != nil && listed) || d.reason == "out_of_service" || d.reason == "display_short_turn_before_alighting"
                let why = !fresh ? (board != nil ? "board_stale" : "no_board") : (d.frames ?? 0) < L
                    .redFrames ? "one_frame_only" : !named ? "names_nothing_listed" : ""
                if !why.isEmpty {
                    let neutral = !other.isEmpty || d.reason == "out_of_service"
                    label(neutral ? .neutral : .none,
                          !other.isEmpty ? String(localized: "Display: \(other)") : d
                              .reason == "out_of_service" ? String(localized: "Display: not in service") : "", why)
                } else {
                    label(.red, text, d.reason)
                }
            case .unknown:
                label(.none, "", d.reason)
            }
        }
        return out
    }

    // MARK: The banner

    /// The rider's run on the board, bound by trip and day (never guessed by line).
    func riderRun(_ now: Double) -> BoardEntry? {
        guard boardFresh(now), let tripID = ride.tripID else { return nil }
        return board!.entries
            .first { $0.tripID == tripID && (ride.serviceDate == nil || $0.serviceDate == ride.serviceDate) }
    }

    enum BannerState: Sendable { case live, notOnBoard, noLive, cancelled, departed }

    /// The rider's run: when it comes and from where. Timing lives here, never on a vehicle.
    func banner(_ now: Double) -> (text: String, state: BannerState) {
        let head = display(ride.line, ride.destination)
        let planned = ride.dep.map { " · " + String(localized: "planned \(SwissClock.hm($0))") } ?? ""
        if !boardFresh(now) { return ("\(head)\(planned) · " + String(localized: "live times unavailable"), .noLive) }
        guard let e = riderRun(now) else { return (
            "\(head)\(planned) · " + String(localized: "not on the live board"),
            .notOnBoard
        ) }
        if e.cancelled { return ("\(head) · " + String(localized: "cancelled"), .cancelled) }
        let eta = e.etaS.map { $0 - (now - board!.at) }
        var quay = ""
        if let q = ride.quayID, let eq = e.quayID, eq != q, let label = e.quayLabel,
           !label.isEmpty { quay = " · " + String(localized: "leaves from \(label) today") }
        if e.state == .departed || (eta ?? 0) < -90 { return (
            "\(head) · " + String(localized: "has left") + quay,
            .departed
        ) }
        let when = e.state == .atStop || (eta.map { $0 <= 30 } ?? false) ? String(localized: "at the stop now") : eta
            .map { String(localized: "in \(Int(($0 / 60).rounded())) min") } ?? ""
        return ("\(head)\(when.isEmpty ? "" : " · " + when)\(quay)", .live)
    }

    /// The next vehicle box to read closely (nil: a band across the road, every fourth time): vehicles whose display is not known
    /// yet first.
    func readTarget(_ now: Double) -> TextBox? {
        let shown = tracks.filter { now - $0.lastSeen <= 0.5 }
        guard !shown.isEmpty else { return nil }
        readTurn += 1
        if readTurn % 4 == 0 { return nil }
        func known(_ t: Track) -> Bool {
            t.memory != nil && t.against.isEmpty
        }
        let due = shown.filter { !known($0) || now - $0.lastRead >= limits.recheckS }
            .sorted { (known($0) ? 1 : 0, $0.lastRead) < (known($1) ? 1 : 0, $1.lastRead) }
        guard let first = due.first else { return nil }
        first.lastRead = now
        return first.box
    }
}

/// Swiss clock time for unix seconds, usable off the main actor.
nonisolated enum SwissClock {
    static func hm(_ unix: Double) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Zurich")!
        let c = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: unix))
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}
