import CoreLocation
import Foundation
import Observation

/// The AR camera's state: what the trip needs now (the phase), what the camera has read (signs, vehicle displays), the
/// labels on the vehicles, the card at the bottom and the arrow. One per opening of the camera (ARScreen owns it).
///
/// The pipeline: every picture ARKit gives is offered; one at a time is read by Vision. A read of the whole picture
/// gives the stop sign (its name, plate and bay) and the vehicles (blocks of display text, DisplayRegions); every
/// other read looks closely at one vehicle's display band (VehicleSession.readTarget), as the web's PP-OCR does. The
/// reads go through the ported tracker and matcher against the Kante `Due` board of the boarding stop.
@Observable
final class ARGuidanceStore {
    /// What is drawn over the picture.
    struct Overlay: Identifiable, Equatable {
        enum Style: Equatable { case yours, notYours, display, sign, signConflict, signGuess }
        let id: String
        let box: TextBox
        let style: Style
        let text: String
    }

    /// One thing Scan recognised (no journey), newest first.
    struct Finding: Identifiable, Equatable {
        let id: String
        let symbol: String
        let title: String
        let subtitle: String
        let at: Double
    }

    // MARK: Output

    private(set) var overlays: [Overlay] = []
    private(set) var title = ""
    private(set) var subtitle = ""
    /// Where the 3D arrow points; nil hides it.
    private(set) var arrowBearing: Double?
    /// How far to turn to face the target (−180…180), for the card's arrow; nil without one.
    private(set) var turn: Double?
    private(set) var findings: [Finding] = []
    private(set) var trackingHint: String?
    /// The upright picture's size, to place the overlays.
    private(set) var imageSize: CGSize = .zero
    private(set) var phase: ARPhase?

    let context: ARGuidanceContext?
    private let location: LocationService
    private let kante: KanteClient

    init(context: ARGuidanceContext?, location: LocationService, kante: KanteClient = .shared) {
        self.context = context
        self.location = location
        self.kante = kante
        rides = context?.rides ?? []
    }

    // MARK: State

    /// The context's rides, with trips bound by Kante `Match` where the plan had none.
    @ObservationIgnored private var rides: [ARGuidanceContext.Ride]
    @ObservationIgnored private var session: VehicleSession?
    /// Answers for an older phase are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var boardTask: Task<Void, Never>?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var lastReadStart = 0.0
    @ObservationIgnored private var readCount = 0
    @ObservationIgnored private var heading: Double?
    @ObservationIgnored private var headingAt = 0.0
    /// The camera's direction at the last vehicle detection, for the tracker's shift.
    @ObservationIgnored private var lastPose: (heading: Double, pitch: Double)?

    /// The sign read last, kept while the phone looks the same way.
    private struct SignSeen {
        var box: TextBox
        var style: Overlay.Style
        var text: String
        var at: Double
        var heading: Double?
        /// Recognised stop (scan mode): its name and engine id.
        var station: String?
        var stationID: String?
    }
    @ObservationIgnored private var sign: SignSeen?

    /// Scan mode: stations found by searching what signs say, and the board of what is due around.
    private struct Station { var name: String; var id: String; var coordinate: CLLocationCoordinate2D }
    @ObservationIgnored private var stations: [String: Station] = [:]
    @ObservationIgnored private var searched: Set<String> = []
    @ObservationIgnored private var searching = false
    @ObservationIgnored private var scanBoard: VehicleBoard?
    @ObservationIgnored private var scanBoardFor: String?
    @ObservationIgnored private var scanLabels: [Overlay] = []
    @ObservationIgnored private var identified: [String: Double] = [:]

    private static func now() -> Double { Date().timeIntervalSince1970 }

    // MARK: Lifecycle

    func start() {
        guard tick == nil else { return }
        location.start()
        update()
        // every loop holds the store only while it works, never across its sleep, and ends once the store is gone
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self else { return }
                self.update()
            }
        }
    }

    func stop() {
        tick?.cancel()
        tick = nil
        boardTask?.cancel()
        boardTask = nil
        generation += 1
    }

    func setTracking(_ hint: String?) { trackingHint = hint }

    // MARK: Phase

    private func update() {
        let now = Self.now()
        if let context {
            var c = context
            c.rides = rides
            settle(ARPhase.of(c, now: Date(), location: location.location), now: now)
        } else if scanBoardFor == nil || boardTask == nil {
            loadScanBoard()
        }
        refreshCard(now)
        refreshOverlays(now)
        findings.removeAll { now - $0.at > 45 }
    }

    /// A new phase counts once it has held for a few seconds: a fix wandering about a boundary (150 m from the stop)
    /// must not restart the vehicle search every time.
    @ObservationIgnored private var pending: (phase: ARPhase, since: Double)?
    static let settleS = 3.0

    private func settle(_ p: ARPhase, now: Double) {
        if phase == nil || p == phase { pending = nil; setPhase(p); return }
        if pending?.phase != p { pending = (p, now) }
        if let pending, now - pending.since >= Self.settleS { setPhase(pending.phase); self.pending = nil }
    }

    private func setPhase(_ p: ARPhase) {
        if p == phase { return }
        phase = p
        generation += 1
        session = nil
        boardTask?.cancel()
        boardTask = nil
        overlays = []
        guard case .board(let i) = p, rides.indices.contains(i) else { return }
        session = VehicleSession(ride: rides[i].rideToBoard, limits: .textBoxes)
        let g = generation
        boardTask = Task { [weak self] in
            await self?.bindTrip(i, generation: g)
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.loadBoard(i, generation: g)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// The plan has no trip for this ride: ask Kante `Match` which run it is, so the banner can follow it.
    private func bindTrip(_ i: Int, generation g: Int) async {
        let r = rides[i]
        guard r.tripID == nil, let from = r.boardingStopID, let dep = r.departure else { return }
        var req = Kante_V1_MatchRequest()
        req.from = from
        req.dep = dep.kanteSeconds
        if let to = r.alightStopID { req.to = to }
        if let arr = r.arrival { req.arr = arr.kanteSeconds }
        req.line = r.line
        req.number = r.number ?? ""
        guard let res = try? await kante.match(req), g == generation, res.reason == .unique, res.hasMatch else { return }
        rides[i].tripID = res.match.tripID
        rides[i].serviceDate = res.match.serviceDate
        // nothing has been read yet worth keeping: start the vehicle session with the bound trip
        session = VehicleSession(ride: rides[i].rideToBoard, limits: .textBoxes)
    }

    /// What is due at the boarding stop, every 15 s (Kante `Due`). A failed poll changes nothing; the board goes
    /// stale on its own after 40 s (no green or red without a fresh one).
    private func loadBoard(_ i: Int, generation g: Int) async {
        let r = rides[i]
        let req = KanteAR.dueRequest(station: r.boardingStopID, near: Kante_V1_Coord(r.boardingCoordinate), to: r.alightStopID)
        guard let due = try? await kante.due(req), g == generation else { return }
        session?.setBoard(VehicleBoard(due: due, at: Self.now()))
    }

    /// Scan mode: what is due at the stop the sign named, else around the traveller, every 20 s.
    private func loadScanBoard() {
        let key = sign?.stationID ?? "near"
        guard key != scanBoardFor || boardTask == nil else { return }
        scanBoardFor = key
        boardTask?.cancel()
        let g = generation
        boardTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.pollScanBoard(key, generation: g)
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func pollScanBoard(_ key: String, generation g: Int) async {
        let near = location.location.map { Kante_V1_Coord($0.coordinate) }
        guard key != "near" || near != nil else { return }
        let req = KanteAR.dueRequest(station: key == "near" ? nil : key, near: near, to: nil, limit: 60)
        if let due = try? await kante.due(req), g == generation, key == scanBoardFor {
            scanBoard = VehicleBoard(due: due, at: Self.now())
        }
    }

    // MARK: Pictures

    /// A picture from the camera. Reads one at a time, the next as soon as the last is done.
    func offer(_ frame: CameraFrame) {
        if let h = frame.heading { heading = h; headingAt = frame.at }
        if imageSize != frame.size { imageSize = frame.size }
        let now = Self.now()
        guard !busy, now - lastReadStart >= 0.2 else { return }
        busy = true
        lastReadStart = now
        readCount += 1
        // every other read: one vehicle's display band, closely
        let target = readCount % 2 == 0 ? session?.readTarget(now) : nil
        let crop = target.map(DisplayRegions.displayBand)
        let g = generation
        Task.detached(priority: .userInitiated) { [weak self] in
            let lines = (try? TextRecognizer.read(frame.buffer, orientation: frame.orientation, crop: crop)) ?? []
            await self?.handle(lines, frame: frame, crop: crop != nil, generation: g)
        }
    }

    private func handle(_ lines: [RecognizedLine], frame: CameraFrame, crop: Bool, generation g: Int) {
        busy = false
        guard g == generation else { return }
        let now = Self.now()
        let texts = lines.map(\.line)
        if crop {
            session?.words(texts, capturedAt: frame.at, now: now)
            refreshOverlays(now)
            return
        }
        // (a sign of a station says where in it you are: Station3D/IndoorNavigator.swift)
        if !texts.isEmpty { IndoorNavigator.shared.sign(texts.map(\.text).joined(separator: "\n")) }
        let signLines = readSign(lines, frame: frame, now: now)
        let vehicles = DisplayRegions.vehicles(texts) { t in signLines.contains { $0.box.iou(t.box) > 0.5 } }
        if let session {
            var shift: (dx: Double, dy: Double)?
            var pan: Double?
            if let h = frame.heading, let last = lastPose {
                let dYaw = GuidanceMath.turn(toward: h, from: last.heading), dPitch = frame.pitch - last.pitch
                // turning right moves the picture left; tilting up moves it down
                shift = (-dYaw / frame.fov.h, dPitch / frame.fov.v)
                pan = hypot(dYaw, dPitch) / min(frame.fov.h, frame.fov.v)
            }
            if let h = frame.heading { lastPose = (h, frame.pitch) }
            session.detections(vehicles, at: frame.at, shift: shift, pan: pan)
            session.words(texts, capturedAt: frame.at, now: now)
        } else if context == nil {
            scanDisplays(texts, vehicles: vehicles, now: now)
        }
        refreshOverlays(now)
    }

    // MARK: Signs

    /// Reads the stop sign in the picture: which stop (against the boarding stop, or in Scan the stations its text
    /// finds), its plate and the bay it names. Returns the lines that are the sign's name (not vehicle displays).
    private func readSign(_ lines: [RecognizedLine], frame: CameraFrame, now: Double) -> [SeenText] {
        let wordLines = lines.map { $0.words.isEmpty ? [$0.line] : $0.words }
        let words = wordLines.flatMap { $0 }
        var names: [String] = []
        var ids: [String?] = []
        var coords: [CLLocationCoordinate2D?] = []
        if case .board(let i)? = phase, rides.indices.contains(i) {
            names.append(rides[i].boardingStopName); ids.append(rides[i].boardingStopID); coords.append(rides[i].boardingCoordinate)
        }
        if let context, case .ride(let i)? = phase, context.rides.indices.contains(i) {
            names.append(rides[i].alightStopName); ids.append(rides[i].alightStopID); coords.append(rides[i].alightCoordinate)
        }
        if context == nil {
            for s in stations.values { names.append(s.name); ids.append(s.id); coords.append(s.coordinate) }
            searchSignText(lines)
        }
        guard !names.isEmpty else { return [] }
        let hits = SignText.nameHits(wordLines, names: names, located: location.location != nil)
        guard let hit = hits.first, let nameBox = hit.box else { return [] }
        let region = SignText.signRegion(words, name: nameBox, height: hit.height)
        let bay = SignText.boardingPoint(words, in: region, name: nameBox)
        let name = names[hit.index]
        var style: Overlay.Style = hit.recognised ? .sign : .signGuess
        var text = name + (bay.map { " · \($0)" } ?? "")
        // a big, distinctive name far from where GPS has the traveller: say so rather than show the wrong stop
        if let fix = location.location, fix.horizontalAccuracy <= 100, let c = coords[hit.index],
           GuidanceMath.distance(fix.coordinate, c) > 2_000, hit.recognised {
            style = .signConflict
            text = "Check location: sign and location disagree"
        } else if case .board(let i)? = phase, hit.recognised, let want = rides[i].quayLabel, !want.isEmpty, let bay {
            text = bay.caseInsensitiveCompare(want) == .orderedSame
                ? "\(name) · \(bay): your \(rides[i].mode) leaves here"
                : "\(name) · \(bay): yours leaves from \(rides[i].boardingPointName)"
        }
        sign = SignSeen(box: region, style: style, text: text, at: now, heading: frame.heading,
                        station: hit.recognised ? name : nil, stationID: hit.recognised ? ids[hit.index] : nil)
        if context == nil, hit.recognised, style != .signConflict {
            note(Finding(id: "stop:\(name)", symbol: "signpost.right.fill", title: name,
                         subtitle: bay.map { "Stop sign · \($0)" } ?? "Stop sign", at: now))
            if scanBoardFor != ids[hit.index], ids[hit.index] != nil { loadScanBoard() }
        }
        return lines.map(\.line).filter { $0.box.intersects(nameBox) }
    }

    /// Scan: the tallest lines of a picture may be a stop's name; ask Kante `Search` for stations by them, near here.
    private func searchSignText(_ lines: [RecognizedLine]) {
        guard !searching else { return }
        let tall = lines.map(\.line).filter { DisplayRegions.letters($0.text) >= 4 }.sorted { $0.box.h > $1.box.h }.prefix(2)
        guard let pick = tall.first(where: { !searched.contains(SignText.norm($0.text)) }) else { return }
        let q = SignText.norm(pick.text)
        searched.insert(q)
        searching = true
        var req = Kante_V1_SearchRequest()
        req.q = pick.text
        req.limit = 5
        if let c = location.location?.coordinate { req.near = Kante_V1_Coord(c) }
        Task { [weak self] in
            let res = try? await self?.kante.search(req)
            guard let self else { return }
            self.searching = false
            for p in res?.results ?? [] where p.kind == .station {
                self.stations[p.id] = Station(name: p.name, id: p.id, coordinate: p.pos.coordinate)
            }
        }
    }

    // MARK: Vehicles (Scan)

    /// Scan: what each vehicle's display says, against what is due around (no ride to compare with).
    private func scanDisplays(_ texts: [SeenText], vehicles: [VehicleDetection], now: Double) {
        let candidates = scanBoard.map(KanteAR.candidates) ?? []
        scanLabels = []
        for (k, v) in vehicles.enumerated() {
            let others = vehicles.enumerated().filter { $0.offset != k }.map(\.element.box)
            let r = VehicleReader.read(texts, detection: v, others: others, at: now, frameID: "scan\(now):\(k)")
            if r.outOfService {
                scanLabels.append(Overlay(id: "scan\(k)", box: v.box, style: .display, text: "Not in service"))
                continue
            }
            let m = DisplayMatcher.match(r.observed, candidates: candidates)
            if m.outcome == .matched, let best = m.best {
                let c = best.candidate
                scanLabels.append(Overlay(id: "scan\(k)", box: v.box, style: .display, text: c.name))
                note(Finding(id: "veh:\(c.identity)", symbol: "bus.fill", title: c.name, subtitle: "Vehicle display · due here", at: now))
                identify(c, now: now)
            } else if let line = r.line, let dest = r.destination {
                scanLabels.append(Overlay(id: "scan\(k)", box: v.box, style: .display, text: "\(line.uppercased()) → \(dest.capitalized)"))
            }
        }
    }

    /// Scan: which run a display read belongs to (Kante `Identify`), once a minute per display.
    private func identify(_ c: DisplayCandidate, now: Double) {
        guard let fix = location.location, now - (identified[c.identity] ?? 0) > 60 else { return }
        identified[c.identity] = now
        var req = Kante_V1_IdentifyRequest()
        req.pos = Kante_V1_Coord(fix.coordinate)
        req.line = c.line
        req.headsign = c.destination
        Task { [weak self] in
            guard let res = try? await self?.kante.identify(req), res.result == .match, let first = res.candidates.first else { return }
            let next = first.downstream.first(where: { $0.hasArr }).map { " · next stop \(SwissTime.clock($0.arr))" } ?? ""
            self?.note(Finding(id: "veh:\(c.identity)", symbol: "checkmark.seal.fill", title: "\(first.line.name) → \(first.headsign)",
                               subtitle: "Identified in the live timetable\(next)", at: Self.now()))
        }
    }

    private func note(_ f: Finding) {
        findings.removeAll { $0.id == f.id }
        findings.insert(f, at: 0)
        if findings.count > 4 { findings.removeLast(findings.count - 4) }
    }

    // MARK: What is shown

    private func refreshOverlays(_ now: Double) {
        var out: [Overlay] = []
        // the sign stays outlined while the phone looks the same way, for a few seconds
        if let s = sign {
            let turned = s.heading.flatMap { h in heading.map { abs(GuidanceMath.turn(toward: $0, from: h)) > 15 } } ?? false
            if now - s.at > 4 || turned { sign = nil } else { out.append(Overlay(id: "sign", box: s.box, style: s.style, text: s.text)) }
        }
        if let session {
            for l in session.labels(now) where l.kind == .green || l.kind == .red || !l.text.isEmpty {
                let style: Overlay.Style = l.kind == .green ? .yours : l.kind == .red ? .notYours : .display
                out.append(Overlay(id: "track\(l.track)", box: l.box, style: style, text: l.text))
            }
        } else if context == nil {
            out += scanLabels
        }
        if out != overlays { overlays = out }
    }

    private func refreshCard(_ now: Double) {
        let fix = location.location
        let goodHeading = heading != nil && now - headingAt < 3
        var target: CLLocationCoordinate2D?
        var targetName = ""
        switch phase {
        case .board(let i)?:
            target = rides[i].boardingCoordinate
            targetName = rides[i].boardingPointName
        case .walk?:
            target = context?.destinationCoordinate
            targetName = context?.destinationName ?? "your destination"
        default: break
        }
        let distance = target.flatMap { t in fix.map { GuidanceMath.distance($0.coordinate, t) } }
        if let target, let fix, GuidanceMath.showsArrow(accuracy: fix.horizontalAccuracy, heading: goodHeading ? heading : nil, distance: distance) {
            let b = GuidanceMath.bearing(fix.coordinate, target)
            let t = GuidanceMath.turn(toward: b, from: heading!)
            if arrowBearing.map({ abs($0 - b) > 0.5 }) ?? true { arrowBearing = b }
            if turn.map({ abs($0 - t) > 1 }) ?? true { turn = t }
        } else {
            if arrowBearing != nil { arrowBearing = nil }
            if turn != nil { turn = nil }
        }
        let place = distance.map { $0 <= 8 ? "You're at \(targetName)" : "\(targetName) · \(GuidanceMath.distanceWords($0))" } ?? targetName
        var t = "", sub = ""
        switch phase {
        case .board(let i)?:
            let r = rides[i]
            t = session?.banner(now).text ?? "\(r.line) → \(r.destination)"
            sub = r.quayLabel == nil ? place : "\(r.boardingStopName) · \(place)"
        case .ride(let i)?:
            let r = rides[i]
            t = "On \(r.mode == "train" ? "" : r.mode.capitalized + " ")\(r.line) → \(r.destination)"
            let left = fix.map { GuidanceMath.distance($0.coordinate, r.alightCoordinate) }
            sub = ["Get off at \(r.alightStopName)", left.map(GuidanceMath.distanceWords) ?? "", r.arrival.map(SwissTime.clock) ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case .walk?:
            t = "Walk to \(targetName)"
            sub = distance == nil ? "Turn on location for the way" : place
        case .arrived?:
            t = "You're there"
            sub = context?.destinationName ?? ""
        case nil:
            t = "Scan"
            sub = "Point at a stop sign or a vehicle's display"
        }
        if title != t { title = t }
        if subtitle != sub { subtitle = sub }
    }
}
