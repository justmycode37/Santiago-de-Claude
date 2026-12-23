import CoreLocation
import Foundation
import Network
import Observation
import SwiftUI

/// The AR camera's state: what the trip needs now (the phase), what the camera has read (signs, vehicle displays), the labels on the
/// vehicles, the card at the bottom and the arrow. One per opening of the camera (ARScreen owns it). Without a journey it is Scan.
///
/// The pipeline: ARKit gives thirty pictures a second; the newest one is handed on when a reader is free and due, everything else is let
/// go at once. The vehicle detector looks three times a second, the text reader takes one picture at a time (a whole one for signs every
/// 1.5 s, one vehicle's display band in between), Scan's photo model every 1.2 s. None of it runs on the main actor, and all of it runs
/// less often when the phone is hot or saving power.
@Observable
final class ARGuidanceStore {
    struct VehicleMark: Identifiable, Equatable {
        let id: Int
        var box: TextBox
        var kind: VehicleLabel.Kind
        var text: String
    }

    struct SignMark: Equatable {
        var box: TextBox
        var kind: ScanSession.Highlight.Kind
        var label: String
        var note: String
    }

    /// A stop's place on the map, hung over the picture where the compass has it.
    struct StopTag: Identifiable, Equatable {
        let id: Int
        var name: String
        var mode: PlatformStop.Mode
        var ref: String
        var metres: Int
        /// Shares of the screen; the tag stands on this point.
        var x: Double
        var y: Double
        var recognised: Bool
    }

    // MARK: What the screen shows

    private(set) var phase: ARPhase?
    /// The card's two lines.
    private(set) var title = ""
    private(set) var subtitle = ""
    /// Where the arrow points and how far to turn to face it (−180…180); nil hides it.
    private(set) var arrowBearing: Double?
    private(set) var turn: Double?
    private(set) var vehicles: [VehicleMark] = []
    private(set) var sign: SignMark?
    private(set) var tags: [StopTag] = []
    /// How far the picture has moved since the vehicles were found and the sign was read, as shares of its size.
    private(set) var vehicleShift = CGSize.zero
    private(set) var signShift = CGSize.zero
    /// Scan's answer.
    private(set) var sheet = ScanSheet()
    /// The line at the top.
    private(set) var status: (title: LocalizedStringKey, detail: Text?)?
    /// Said once and gone after a few seconds.
    private(set) var notice: String?
    /// The traveller pointed here (shares of the picture); the sign there is being read.
    private(set) var tapped: CGPoint?
    private(set) var pictureSize = CGSize.zero
    /// A photo instead of the camera (Scan).
    private(set) var photo: CameraFrame?
    /// Counts the times the traveller's own vehicle was found and a stop was recognised, for the haptics.
    private(set) var found = 0
    private(set) var recognisedStops = 0
    private(set) var diagnostics: String?
    var camera = CameraState.starting

    let context: ARGuidanceContext?
    var isScan: Bool { context == nil }

    // MARK: What it works with

    @ObservationIgnored private let location: LocationService
    @ObservationIgnored private let kante: KanteClient
    /// Where the live tracking has the traveller on this journey, when it follows it.
    @ObservationIgnored var tracked: () -> TrackedTrip? = { nil }
    /// The next ride of the journey under way (Scan).
    @ObservationIgnored var nextRide: () -> ARGuidanceContext.Ride? = { nil }
    @ObservationIgnored var developer = false
    @ObservationIgnored var screen = CGSize.zero
    #if DEBUG
    /// The live board of a scene (ARScenes).
    @ObservationIgnored var sceneBoard: VehicleBoard?
    #endif

    @ObservationIgnored private var rides: [ARGuidanceContext.Ride]
    @ObservationIgnored private let scan = ScanSession()
    @ObservationIgnored private let images = StopImagesStore()
    @ObservationIgnored private var session: VehicleSession?
    /// Answers for an older phase, picture source or opening are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var boardTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var recorder: ARRecorder?

    @ObservationIgnored private var pose = CameraPose(heading: nil, pitch: 0)
    @ObservationIgnored private var poseAt = 0.0
    @ObservationIgnored private var field = (h: 40.0, v: 65.0)
    @ObservationIgnored private var detecting = false
    @ObservationIgnored private var lastDetect = 0.0
    @ObservationIgnored private var detectFails = 0
    /// Where the camera looked at the vehicles' and the sign's picture.
    @ObservationIgnored private var vehiclePose: CameraPose?
    @ObservationIgnored private var signPose: CameraPose?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var lastSign = 0.0
    @ObservationIgnored private var nextDisplay = 0.0
    @ObservationIgnored private var lastPhoto = 0.0
    @ObservationIgnored private var photoFails = 0
    @ObservationIgnored private var photoReads = 0
    @ObservationIgnored private var photoLooks = 0
    @ObservationIgnored private var lastStops = 0.0
    @ObservationIgnored private var tapAt: CGPoint?
    @ObservationIgnored private var greenTracks: Set<Int> = []
    @ObservationIgnored private var saidTracks: [Int: String] = [:]
    @ObservationIgnored private var recognisedUIC: Int?
    @ObservationIgnored private var routeBusy = false
    /// What a model said when it failed (developer mode).
    @ObservationIgnored private var trouble: String?
    @ObservationIgnored private var detectMs: [Double] = []
    @ObservationIgnored private var readMs: [Double] = []
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var offline = false

    /// How often things happen, seconds (the web app's).
    private enum Every { static let detect = 0.33, sign = 1.5, photo = 1.2, display = 0.2, stops = 3.0, board = 15.0, settle = 3.0 }

    init(context: ARGuidanceContext?, location: LocationService, kante: KanteClient = .shared) {
        self.context = context
        self.location = location
        self.kante = kante
        rides = context?.rides ?? []
        scan.position = { [weak location] in
            location?.location.flatMap { l in
                l.horizontalAccuracy >= 0 ? ScanPosition(coordinate: l.coordinate, accuracy: l.horizontalAccuracy, age: Date().timeIntervalSince(l.timestamp)) : nil
            }
        }
        scan.say = { [weak self] in self?.tell($0) }
        scan.photosOf = { [images] in images.photos($0) }
        scan.linesOf = { [images] in images.lines($0) }
    }

    private static func now() -> Double { Date().timeIntervalSince1970 }

    // MARK: Lifecycle

    func start() {
        guard tick == nil else { return }
        location.start()
        EyesRest.cancel()
        if developer { recorder = ARRecorder() }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] p in
            let off = p.status == .unsatisfied
            Task { @MainActor in self?.offline = off }
        }
        monitor.start(queue: .global(qos: .utility))
        network = monitor
        Task { [weak self] in
            let pack = await PlatformStore.shared.pack()
            self?.scan.pack = pack
        }
        update()
        // the loop holds the store only while it works, never across its sleep, and ends once the store is gone
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                self.update()
            }
        }
    }

    /// The camera has closed, or the app has gone to the background: `start` begins afresh with the phase.
    func stop() {
        guard tick != nil else { return }
        tick?.cancel()
        tick = nil
        boardTask?.cancel()
        boardTask = nil
        network?.cancel()
        network = nil
        generation += 1
        (phase, session, vehicles, pending) = (nil, nil, [], nil)
        EyesRest.soon()
    }

    /// Tells the traveller something at once (and VoiceOver).
    private func tell(_ text: String) {
        notice = text
        AccessibilityNotification.Announcement(text).post()
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    // MARK: Phase

    private func update() {
        let now = Self.now()
        if let context {
            let tracked = tracked()
            var c = context
            c.rides = rides
            settle(tracked?.phase ?? ARPhase.of(c, now: Date(), location: location.location), now: now, sure: tracked != nil)
            refreshCard(now, tracked)
        }
        if wantsSigns {
            if now - lastStops > Every.stops {
                lastStops = now
                scan.findCandidates()
                if let pos = scan.here { images.load(around: pos.coordinate, metres: ScanSession.radius(pos.accuracy) + 300, now: now) }
            }
            scan.heading = goodHeading(now).map { ($0, 15) }
            scan.fieldOfView = ScanSession.screenField(picture: field.h, size: pictureSize, screen: screen)
            scan.score(now)
            if let top = scan.candidates.first, isScan || top.uic == wantedStop, scan.departuresDue(top.uic, now) { loadDepartures(top) }
        }
        if let photo { look(photo, now: now) }
        if isScan { refreshSheet(now) }
        refreshMarks(now)
        refreshStatus()
        if developer { diagnose(now) }
    }

    /// The camera's direction, while it is known.
    private func goodHeading(_ now: Double) -> Double? { now - poseAt < 3 ? pose.heading : nil }

    /// Signs are read in Scan and on the way to a stop.
    private var wantsSigns: Bool {
        if isScan { return true }
        if case .board = phase { return true }
        return false
    }

    private var boardingRide: ARGuidanceContext.Ride? {
        if case .board(let i)? = phase, rides.indices.contains(i) { return rides[i] }
        return nil
    }

    private var wantedStop: Int? { boardingRide?.boardingStopID.flatMap(PlatformPack.uic) }

    /// A new phase counts once it has held for a few seconds: a fix wandering about a boundary (150 m from the stop) must not restart
    /// the vehicle search every time. The live tracking has settled that itself.
    @ObservationIgnored private var pending: (phase: ARPhase, since: Double)?

    private func settle(_ p: ARPhase, now: Double, sure: Bool) {
        if phase == nil || p == phase || sure { pending = nil; setPhase(p); return }
        if pending?.phase != p { pending = (p, now) }
        if let pending, now - pending.since >= Every.settle { setPhase(pending.phase); self.pending = nil }
    }

    private func setPhase(_ p: ARPhase) {
        guard p != phase else { return }
        phase = p
        generation += 1
        session = nil
        boardTask?.cancel()
        boardTask = nil
        vehicles = []
        (greenTracks, saidTracks) = ([], [:])
        guard case .board(let i) = p, rides.indices.contains(i) else {
            if case .ride(let i) = p, rides.indices.contains(i) { follow(i) }
            return
        }
        startSession(i)
        let g = generation
        boardTask = Task { [weak self] in
            await self?.bindTrip(i, generation: g)
            while !Task.isCancelled {
                await self?.loadBoard(i, generation: g)
                try? await Task.sleep(for: .seconds(Every.board))
            }
        }
    }

    private func startSession(_ i: Int) {
        session = VehicleSession(ride: rides[i].rideToBoard)
        recorder?.begin(rides[i].rideToBoard)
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
        startSession(i) // nothing has been read yet worth keeping
    }

    /// What is due at the boarding stop, every 15 s (Kante `Due`). A failed poll changes nothing; the board goes stale on its own after
    /// 40 s (no green or red without a fresh one).
    private func loadBoard(_ i: Int, generation g: Int) async {
        #if DEBUG
        if var b = sceneBoard {
            b.at = Self.now()
            session?.setBoard(b)
            return
        }
        #endif
        let r = rides[i]
        let req = KanteAR.dueRequest(station: r.boardingStopID, near: Kante_V1_Coord(r.boardingCoordinate), to: r.alightStopID)
        let due = try? await kante.due(req)
        guard g == generation else { return }
        guard let due else { recorder?.boardFailed(Self.now()); return }
        let board = VehicleBoard(due: due, at: Self.now())
        session?.setBoard(board)
        recorder?.board(board)
    }

    /// On board: when the ride gets there, by the engine's live times.
    private func follow(_ i: Int) {
        guard let trip = rides[i].tripID, let day = rides[i].serviceDate, let to = rides[i].alightStopID else { return }
        let g = generation
        boardTask = Task { [weak self] in
            while !Task.isCancelled {
                var r = Kante_V1_TripRequest()
                r.id = trip
                r.date = day
                if let t = try? await self?.kante.trip(r), let self, g == self.generation,
                   let call = t.calls.last(where: { $0.quay.stationID == to }), call.hasArr { self.rides[i].arrival = Date(kante: call.arr) }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    // MARK: Pictures

    /// A hot phone, or one saving power, reads less often.
    private var slower: Double {
        let p = ProcessInfo.processInfo
        switch p.thermalState {
        case .critical: return 5
        case .serious: return 2.5
        default: return p.isLowPowerModeEnabled ? 2 : 1
        }
    }

    /// A picture from the camera, thirty times a second: moves what is drawn along with it, and hands it on where a reader is free and due.
    func offer(_ frame: CameraFrame) {
        guard photo == nil else { return }
        (pose, poseAt, field) = (frame.pose, frame.at, frame.field)
        if pictureSize != frame.size { pictureSize = frame.size }
        moveMarks()
        look(frame, now: Self.now())
    }

    private func look(_ frame: CameraFrame, now: Double) {
        guard tick != nil else { return }
        let slower = photo == nil ? slower : 1
        if session != nil, !detecting, now - lastDetect >= Every.detect * slower { detect(frame) }
        guard !reading else { return }
        // Scan: the sign, or how the place looks, whichever is longer overdue; a tap goes first
        let signDue = !wantsSigns ? -1 : tapAt != nil ? .infinity : now - lastSign - Every.sign * slower
        if isScan {
            let settled = scan.candidates.first.map { scan.recognised($0, now) == .sign } ?? false
            let known = scan.candidates.count { images.photos($0.uic) != nil }
            let photoDue = !settled && photoFails < 3 && (known >= 2 || (photo != nil && known > 0)) && !(photo != nil && photoLooks > 0)
                ? now - lastPhoto - Every.photo * slower : -.infinity
            if signDue >= 0, signDue >= photoDue, tapAt != nil || photo == nil || photoReads == 0 { readSign(frame) }
            else if photoDue >= 0 { compare(frame) }
        } else if signDue >= 0 {
            readSign(frame)
        } else if session != nil, now >= nextDisplay {
            readDisplay(frame, slower: slower)
        }
    }

    // MARK: Vehicles

    private func detect(_ frame: CameraFrame) {
        detecting = true
        lastDetect = Self.now()
        let g = generation
        Task { [weak self] in
            let t0 = Self.now(), result = await Result.of { try await VehicleDetector.shared.detect(frame) }
            guard let self else { return }
            self.detecting = false
            guard case .success(let found) = result else {
                self.detectFails += 1
                if case .failure(let e) = result { self.trouble = "detector: \(e.localizedDescription)" }
                if self.detectFails >= 3 { self.lastDetect = Self.now() + 15 } // opened again then
                return
            }
            self.detectFails = 0
            self.detectMs = (self.detectMs + [(Self.now() - t0) * 1000]).suffix(20)
            guard g == self.generation, let session = self.session else { return }
            let moved = self.vehiclePose?.shift(to: frame.pose, field: frame.field)
            session.detections(found, at: frame.at, shift: moved.map { ($0.dx, $0.dy) }, pan: moved?.pan)
            self.recorder?.detections(found, at: frame.at, shift: moved)
            self.vehiclePose = frame.pose
            self.refreshMarks(Self.now())
        }
    }

    private func readDisplay(_ frame: CameraFrame, slower: Double) {
        guard let session else { return }
        reading = true
        let target = session.readTarget(Self.now()).map(VehicleBoxes.displayBand) ?? VehicleBoxes.road, g = generation
        Task { [weak self] in
            let t0 = Self.now(), texts = try? await SignReader.shared.read(frame, region: target, settings: .display)
            guard let self else { return }
            let now = Self.now(), took = now - t0
            self.reading = false
            self.nextDisplay = texts == nil ? now + 1 : now + max(Every.display * slower, took * slower)
            self.readMs = (self.readMs + [took * 1000]).suffix(20)
            guard let texts, g == self.generation, let session = self.session else { return }
            session.words(texts, capturedAt: frame.at, now: now)
            self.recorder?.words(texts, capturedAt: frame.at, now: now)
            self.refreshMarks(now)
        }
    }

    // MARK: Signs

    private func readSign(_ frame: CameraFrame) {
        reading = true
        let tap = tapAt, g = generation, still = photo != nil
        if still { photoReads += 1 }
        let region = tap.map { TextBox(max(0, min(0.3, $0.x - 0.35)), max(0, min(0.72, $0.y - 0.14)), 0.7, 0.28) }
        Task { [weak self] in
            let texts = try? await SignReader.shared.read(frame, region: region, settings: .sign, sharpOnly: tap == nil && !still)
            guard let self else { return }
            defer {
                self.reading = false
                self.lastSign = Self.now()
            }
            if tap != nil, tap == self.tapAt { (self.tapAt, self.tapped) = (nil, nil) }
            guard let texts, g == self.generation else { return }
            let now = Self.now(), w = frame.size.width, h = frame.size.height
            // (the boxes are shares of the whole picture already)
            let layout = SignLayout(texts, region: PixelBox(x0: 0, y0: 0, x1: w, y1: h))
            if tap == nil, let session = self.session {
                // a display read with the signs is a read of that vehicle too
                let seen = texts.filter { $0.score >= 0.3 }.map { SeenText(text: $0.text, box: $0.box, score: max(0.5, $0.score)) }
                session.words(seen, capturedAt: frame.at, now: now)
                self.recorder?.words(seen, capturedAt: frame.at, now: now)
            }
            await self.scan.useText(layout.text, tap: tap != nil, layout: layout, shotHeading: frame.pose.heading, now: now)
            if self.scan.highlight?.at == now { self.signPose = frame.pose }
        }
    }

    /// The traveller pointed at a place on the screen: the sign there is read next. Answers false when that is not on the picture.
    func tap(_ p: CGPoint) {
        guard wantsSigns, let at = ScreenFit(picture: pictureSize, screen: screen)?.share(of: p) else { return }
        (tapAt, tapped) = (at, at)
    }

    private func compare(_ frame: CameraFrame) {
        reading = true
        let g = generation
        if photo != nil { photoLooks += 1 }
        Task { [weak self] in
            let result = await Result.of { try await PhotoReader.shared.fingerprint(frame) }
            guard let self else { return }
            (self.reading, self.lastPhoto) = (false, Self.now())
            guard case .success(let q) = result else {
                self.photoFails += 1
                if case .failure(let e) = result { self.trouble = "photos: \(e.localizedDescription)" }
                return
            }
            if g == self.generation { self.scan.comparePhotos(q, now: Self.now()) }
        }
    }

    /// Scan a photo instead of the camera; nil: the camera again.
    func use(_ picture: CIImage?) {
        generation += 1
        photo = picture.map { CameraFrame(picture: $0, at: Self.now(), pose: CameraPose(heading: nil, pitch: 0), field: field) }
        scan.still = photo != nil
        scan.reset()
        (sign, signPose, tapAt, tapped, tags) = (nil, nil, nil, nil, [])
        (lastSign, lastPhoto, photoReads, photoLooks) = (0, 0, 0, 0)
        if let photo { pictureSize = photo.size }
    }

    // MARK: The stop's departures and the next ride

    private func loadDepartures(_ c: ScanSession.Candidate) {
        let uic = c.uic, stop = c.stop
        scan.update(uic) { $0.departuresBusy = true }
        Task { [weak self] in
            guard let kante = self?.kante else { return }
            var answer: Kante_V1_DeparturesResponse?, failure: KanteError?
            // some stations go by an id without "Parent"
            if let id = Station.id(uic: String(uic)) {
                for station in [id, id.replacing("Parent", with: "")] where answer == nil {
                    var r = Kante_V1_DeparturesRequest()
                    r.station = station
                    r.limit = 200
                    do { answer = try await kante.departures(r); failure = nil } catch let e as KanteError {
                        failure = e
                        if e.reason != .refused { break }
                    } catch { failure = KanteError(reason: .down); break }
                }
            }
            guard let self else { return }
            let now = Self.now()
            self.scan.update(uic) { ev in
                ev.departuresBusy = false
                if let failure, failure.reason != .refused {
                    (ev.departuresFailed, ev.departuresWhy, ev.departuresAt) = (true, failure.reason == .off ? .off : .down, now - 45)
                } else {
                    (ev.departures, ev.departuresFailed, ev.departuresWhy) = (answer.map { QuayEdges.departures(stop, $0) } ?? [], false, nil)
                    (ev.departuresAt, ev.departuresGoodAt) = (now, now)
                }
            }
        }
    }

    func retryDepartures() {
        guard let c = scan.candidates.first else { return }
        scan.update(c.uic) { $0.departuresAt = nil }
    }

    /// The next ride for Scan: its stop and the edge it leaves from (src/extensions/ar `scanRouteOf`).
    private func route(_ r: ARGuidanceContext.Ride) -> ScanRoute? {
        guard let uic = r.boardingStopID.flatMap(PlatformPack.uic) else { return nil }
        let key = PlatformPack.platformKey(r.quayLabel), st = scan.pack?.stop(uic: uic)
        let edge = st?.edges.indices.map { (i: $0, d: GuidanceMath.distance(st!.edges[$0].coordinate, r.boardingCoordinate)) }
            .filter { $0.d < 12 && (key.isEmpty || st!.edges[$0.i].key == key) }.min { $0.d < $1.d }?.i
        return ScanRoute(uic: uic, name: r.boardingStopName, edge: edge, exact: edge != nil && !key.isEmpty, line: r.line, to: r.destination, time: r.departure)
    }

    private func checkRoute(_ r: ScanRoute, now: Double) {
        guard !routeBusy, scan.needsRouteCheck(r, now), let station = Station.id(uic: String(r.uic)) else { return }
        routeBusy = true
        var req = Kante_V1_DueRequest()
        req.station = station
        if let t = r.time { req.t = t.kanteSeconds }
        (req.before, req.after, req.limit) = (600, 900, 40)
        Task { [weak self] in
            let due = try? await self?.kante.due(req)
            guard let self else { return }
            self.scan.checkRoute(r, due: due, now: Self.now())
            self.routeBusy = false
        }
    }

    // MARK: What is shown

    private func refreshSheet(_ now: Double) {
        let next = nextRide().flatMap(route)
        if let next { checkRoute(next, now: now) }
        let s = scan.sheet(now: now, route: next, offline: offline, developer: developer)
        if s != sheet { sheet = s }
        // a stop is recognised: felt and said once
        let known = s.tone == .good ? s.uic : nil
        if let known, known != recognisedUIC {
            recognisedStops += 1
            AccessibilityNotification.Announcement(String(localized: "Recognised: \(s.name)")).post()
        }
        if known != nil || s.uic != recognisedUIC { recognisedUIC = known }
    }

    /// The outlines on vehicles and the sign, as their readers have them.
    private func refreshMarks(_ now: Double) {
        let labels = (session?.labels(now) ?? []).filter { $0.kind == .green || $0.kind == .red || !$0.text.isEmpty }
        let marks = labels.map { VehicleMark(id: $0.track, box: $0.box, kind: $0.kind, text: $0.text) }
        if marks != vehicles { vehicles = marks }
        for l in labels {
            if l.kind == .green, greenTracks.insert(l.track).inserted { found += 1 }
            if l.kind == .green || l.kind == .red, saidTracks[l.track] != l.text {
                saidTracks[l.track] = l.text
                AccessibilityNotification.Announcement(l.text).post()
            }
        }
        var mark: SignMark?
        if let h = scan.highlight, isScan || (h.uic == wantedStop && wantsSigns), pictureSize.width > 0 {
            let turned = goodHeading(now).flatMap { a in h.heading.map { ScanSession.angle(a, $0) >= 5 } } ?? false
            if photo != nil || (now - h.at < 5 && !turned) {
                var box = h.box
                // a sign that fills the screen: only its name
                if box.width * box.height > 0.6 * pictureSize.width * pictureSize.height, let n = h.name {
                    box = PixelBox(x0: n.x0 - 8, y0: n.y0 - 8, x1: n.x1 + 8, y1: n.y1 + 8)
                }
                mark = SignMark(box: box.normalized(pictureSize.width, pictureSize.height), kind: h.kind, label: h.label, note: h.note)
            }
        }
        if mark != sign { sign = mark }
        moveMarks()
    }

    /// Between two looks of the readers the marks go with the picture: the camera's own turn is known at every one.
    private func moveMarks() {
        func shift(_ from: CameraPose?) -> CGSize {
            guard photo == nil, let s = from?.shift(to: pose, field: field), s.pan < 0.5 else { return .zero }
            return CGSize(width: s.dx, height: s.dy)
        }
        func differs(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) > 0.0015 || abs(a.height - b.height) > 0.0015 }
        let v = vehicles.isEmpty ? .zero : shift(vehiclePose), s = sign == nil ? .zero : shift(signPose)
        if differs(v, vehicleShift) { vehicleShift = v }
        if differs(s, signShift) { signShift = s }
        placeTags()
    }

    private func placeTags() {
        let now = Self.now()
        var out: [StopTag] = []
        if photo == nil, wantsSigns, let pos = scan.here, let look = goodHeading(now), screen.width > 0 {
            let half = scan.fieldOfView / 2, want = wantedStop, ride = boardingRide.flatMap(route)
            let shown = isScan ? Array(scan.candidates.prefix(12)) : scan.candidates.filter { $0.uic == want }.prefix(1).map { $0 }
            for (n, c) in shown.enumerated() {
                let mine = ride?.edge.flatMap { c.stop.edges.indices.contains($0) ? $0 : nil }
                let e = c.stop.edges[mine ?? c.aheadEdge ?? c.nearEdge], ref = isScan || (mine != nil && ride?.exact == true) ? e.ref : ""
                let off = GuidanceMath.turn(toward: GuidanceMath.bearing(pos.coordinate, e.coordinate), from: look)
                guard abs(off) <= half + 4 else { continue }
                let d = GuidanceMath.distance(pos.coordinate, e.coordinate)
                let x = 0.5 + tan(off * .pi / 180) / tan(half * .pi / 180) * 0.5
                // far stops hang higher; all of them go up and down with the horizon
                let y = 0.42 - min(0.2, d / 1000) + max(-0.15, min(0.2, pose.pitch / field.v)) - Double(n % 3) * 34 / max(1, screen.height)
                out.append(StopTag(id: c.uic, name: SignText.shortName(c.stop.name), mode: c.stop.mode, ref: ref, metres: Int(d.rounded()), x: (x * 500).rounded() / 500,
                                   y: (y * 500).rounded() / 500, recognised: n == 0 && scan.recognised(c, now) != nil))
            }
        }
        if out != tags { tags = out }
    }

    private func refreshCard(_ now: Double, _ tracked: TrackedTrip?) {
        let fix = location.location, look = goodHeading(now)
        var target: CLLocationCoordinate2D?, name = ""
        switch phase {
        case .board(let i)?: (target, name) = (rides[i].boardingCoordinate, rides[i].boardingPointName)
        case .walk?: (target, name) = (context?.destinationCoordinate, context?.destinationName ?? String(localized: "your destination"))
        default: break
        }
        let distance = target.flatMap { t in fix.map { GuidanceMath.distance($0.coordinate, t) } }
        if let target, let fix, let look, GuidanceMath.showsArrow(accuracy: fix.horizontalAccuracy, heading: look, distance: distance) {
            let b = GuidanceMath.bearing(fix.coordinate, target), t = GuidanceMath.turn(toward: b, from: look)
            if arrowBearing.map({ abs($0 - b) > 0.5 }) ?? true { arrowBearing = b }
            if turn.map({ abs($0 - t) > 1 }) ?? true { turn = t }
        } else {
            if arrowBearing != nil { arrowBearing = nil }
            if turn != nil { turn = nil }
        }
        let place = distance.map { $0 <= 8 ? String(localized: "You're at \(name)") : "\(name) · \(GuidanceMath.distanceWords($0))" } ?? name
        var t = "", sub = ""
        switch phase {
        case .board(let i)?:
            t = session?.banner(now).text ?? "\(rides[i].line) → \(rides[i].destination)"
            sub = place
        case .ride(let i)?:
            let r = rides[i], mode = r.mode == "train" ? "" : r.mode.prefix(1).uppercased() + r.mode.dropFirst() + " "
            t = String(localized: "On \(mode)\(r.line) → \(r.destination)")
            let left = tracked?.stopsLeft ?? r.stopsLeft(now: Date(), at: fix.flatMap { $0.horizontalAccuracy <= ARPhase.usableAccuracyM && Date().timeIntervalSince($0.timestamp) <= ARPhase.maxFixAgeS ? $0.coordinate : nil })
            sub = [String(localized: "Get off at \(r.alightStopName)"),
                   left.map { $0 > 1 ? String(localized: "\($0) stops") : $0 == 1 ? String(localized: "next stop") : "" } ?? "",
                   (tracked?.arrival ?? r.arrival).map(SwissTime.clock) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case .walk?:
            t = String(localized: "Walk to \(name)")
            sub = distance == nil ? String(localized: "Turn on location for the way") : place
        case .arrived?:
            t = String(localized: "You're there")
            sub = context?.destinationName ?? ""
        case nil: break
        }
        if title != t { title = t }
        if subtitle != sub { subtitle = sub }
    }

    private func refreshStatus() {
        var s: (LocalizedStringKey, Text?)?
        switch camera {
        case _ where photo != nil: s = ("Photo", Text("Tap a sign to read it."))
        case .starting: s = ("Starting the camera…", nil)
        case .busy: s = ("The camera is busy", Text("Close other apps that use it, then tap the screen."))
        case .failed: s = ("No camera", Text("Tap the screen to try again."))
        case .limited(let what): s = ("\(what)", nil)
        case .live:
            if ProcessInfo.processInfo.thermalState == .critical { s = ("Your iPhone is hot", Text("The camera reads less often until it has cooled down.")) }
            else if isScan {
                let pos = scan.here, title: LocalizedStringKey = pos == nil ? "Point at a stop sign" : goodHeading(Self.now()) != nil ? "Look around" : "Point at a stop"
                s = (title, pos.map { $0.accuracy > 60 ? Text("Location ±\(Int($0.accuracy.rounded())) m. Tap a sign to read it.") : Text("Tap a sign to read it.") } ?? Text("Tap a sign to read it."))
            }
        }
        if s?.0 != status?.title || s?.1 != status?.detail { status = s }
    }

    // MARK: Developer mode

    private func diagnose(_ now: Double) {
        func mean(_ a: [Double]) -> Int { a.isEmpty ? 0 : Int(a.reduce(0, +) / Double(a.count)) }
        let ls = session?.labels(now) ?? []
        let what = switch phase { case .board?: "board"; case .ride?: "ride"; case .walk?: "walk"; case .arrived?: "arrived"; case nil: "scan" }
        var line = "\(what) · video \(Int(pictureSize.width))×\(Int(pictureSize.height)) · detect \(mean(detectMs)) ms · Vision \(mean(readMs)) ms"
        if let session, !session.gyroShiftInUse { line += " (gyro shift off)" }
        if goodHeading(now) == nil { line += " · compass not ready" }
        if slower > 1 { line += " · slower ×\(slower)" }
        if isScan { line += "\nstops near: \(scan.candidates.count)" }
        else if ls.isEmpty { line += "\nno vehicles" }
        else { line += "\n" + ls.map { "#\($0.track) \($0.kind.rawValue) \($0.reason)" }.joined(separator: " · ") }
        if let trouble { line += "\n" + trouble }
        if diagnostics != line { diagnostics = line }
    }

    /// The last ten seconds as a file for the web's replay test (docs/ar-field-test.md); nil with nothing recorded.
    func capture() -> URL? {
        recorder?.file(now: Self.now(), labels: session?.labels(Self.now()) ?? [], banner: session?.banner(Self.now()).text)
    }
}

/// Where a picture that fills the screen lies on it.
struct ScreenFit {
    let scale: Double, x: Double, y: Double, picture: CGSize

    init?(picture: CGSize, screen: CGSize) {
        guard picture.width > 0, picture.height > 0, screen.width > 0, screen.height > 0 else { return nil }
        scale = max(screen.width / picture.width, screen.height / picture.height)
        x = (screen.width - picture.width * scale) / 2
        y = (screen.height - picture.height * scale) / 2
        self.picture = picture
    }

    func rect(_ b: TextBox) -> CGRect {
        CGRect(x: x + b.x * picture.width * scale, y: y + b.y * picture.height * scale, width: b.w * picture.width * scale, height: b.h * picture.height * scale)
    }

    func share(of p: CGPoint) -> CGPoint? {
        let q = CGPoint(x: (p.x - x) / (picture.width * scale), y: (p.y - y) / (picture.height * scale))
        return (0...1).contains(q.x) && (0...1).contains(q.y) ? q : nil
    }
}

/// The models are let go two minutes after the camera has closed: opened again within that time, it finds them ready.
enum EyesRest {
    private static var task: Task<Void, Never>?

    static func soon() {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            await VehicleDetector.shared.release()
            await PhotoReader.shared.release()
        }
    }

    static func cancel() { task?.cancel(); task = nil }
}

private extension Result where Failure == Error {
    static func of(_ work: () async throws -> Success) async -> Self {
        do { return .success(try await work()) } catch { return .failure(error) }
    }
}
