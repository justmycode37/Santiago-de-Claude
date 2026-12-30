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
        /// Another vehicle that would be a mistake to board: yours by its line but turning short, or out of service.
        var misleads = false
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
    /// The traveller stands on the planned way: the arrow may lie on the ground. Otherwise it only says which way to turn: a straight
    /// line to a platform can lead over its edge.
    private(set) var arrowOnGround = false
    /// Counts the times ARKit has to find north again.
    private(set) var northAgain = 0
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
    /// Of the picture as it stands upright. Everything on it (boxes, tags, shifts) is counted there, not on the app's screen.
    private(set) var pictureSize = CGSize.zero
    /// The edge of the screen that is up: how the phone is held.
    private(set) var up = ScreenEdge.top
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
    @ObservationIgnored var tracked: (_ waiting: Int?) -> TrackedTrip? = { _ in nil }
    /// The next ride of the journey under way (Scan).
    @ObservationIgnored var nextRide: () -> ARGuidanceContext.Ride? = { nil }
    @ObservationIgnored var developer = false
    /// The app's screen, always upright on the phone, and the same as whoever holds the phone sees it.
    @ObservationIgnored var screen = CGSize.zero
    private var view: CGSize { up.upright(screen) }
    #if DEBUG
        /// The live board of a scene (ARScenes).
        @ObservationIgnored var sceneBoard: VehicleBoard?
        /// The compass' error of a scene: the simulator has none.
        @ObservationIgnored var sceneCompassError: Double?
    #endif

    @ObservationIgnored private var rides: [ARGuidanceContext.Ride]
    @ObservationIgnored private let scan = ScanSession()
    @ObservationIgnored private let images = StopImagesStore()
    @ObservationIgnored private var session: VehicleWatch?
    /// What the session said last, a tenth of a second old at most.
    @ObservationIgnored private var seen = VehicleWatch.Look()
    @ObservationIgnored private var looking = false
    /// Answers for an older phase, picture source or opening are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var boardTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    #if DEBUG
        @ObservationIgnored private var recorder: ARRecorder?
    #endif

    @ObservationIgnored private var pose = CameraPose(heading: nil, pitch: 0)
    @ObservationIgnored private var poseAt = 0.0
    @ObservationIgnored private var trust = CompassTrust()
    /// The camera's direction and how sure it is, as far as the compass can be believed.
    @ObservationIgnored private var direction: (degrees: Double, accuracy: Double)?
    @ObservationIgnored private var lastNorth = 0.0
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
    /// What was said of a vehicle, whichever track it had.
    @ObservationIgnored private var said = SaidLately()
    @ObservationIgnored private var recognisedUIC: Int?
    @ObservationIgnored private var routeBusy = false
    /// What a model said when it failed (developer mode).
    @ObservationIgnored private var trouble: String?
    @ObservationIgnored private var detectMs: [Double] = []
    @ObservationIgnored private var readMs: [Double] = []
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var offline = false

    /// How often things happen, seconds (the web app's).
    private enum Every { static let detect = 0.33, sign = 1.5, photo = 1.2, display = 0.2, stops = 3.0, board = 15.0,
                                    north = 20.0
    }

    init(context: ARGuidanceContext?, location: LocationService, kante: KanteClient = .shared) {
        self.context = context
        self.location = location
        self.kante = kante
        rides = context?.rides ?? []
        scan.position = { [weak location] in
            location?.location.flatMap { l in
                l.horizontalAccuracy >= 0 ? ScanPosition(
                    coordinate: l.coordinate,
                    accuracy: l.horizontalAccuracy,
                    age: Self.age(l)
                ) : nil
            }
        }
        scan.say = { [weak self] in self?.tell($0) }
        scan.photosOf = { [images] in images.photos($0) }
        scan.linesOf = { [images] in images.lines($0) }
    }

    private static func now() -> Double {
        AppClock.shared.seconds
    }

    /// How old a fix is (its time stamp is the phone's clock, not the app's).
    private static func age(_ l: CLLocation) -> Double {
        now() - l.timestamp.timeIntervalSince1970 - AppClock.shared
            .offset
    }

    // MARK: Lifecycle

    func start() {
        guard tick == nil else { return }
        location.start()
        StayAwake.set(true, for: self) // the phone is held up, not touched
        EyesRest.cancel()
        #if DEBUG
            if developer { recorder = ARRecorder() }
        #endif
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
        StayAwake.set(false, for: self)
        generation += 1
        (phase, session, seen, vehicles, settling) = (nil, nil, VehicleWatch.Look(), [], PhaseSettle())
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
            let waiting = waitingRide(now), tracked = tracked(waiting)
            var c = context
            c.rides = rides
            let suggested = tracked?.phase ?? ARPhase.of(
                c,
                now: AppClock.now,
                location: location.location,
                waiting: waiting,
                offset: AppClock.shared.offset
            )
            setPhase(settling.settle(suggested, from: phase, now: now, sure: tracked != nil))
            refreshCard(now, tracked)
        }
        if wantsSigns {
            if now - lastStops > Every.stops {
                lastStops = now
                scan.findCandidates()
                if let pos = scan.here { images.load(
                    around: pos.coordinate,
                    metres: ScanSession.reach(pos.accuracy) + 300,
                    now: now
                ) }
            }
            scan.heading = goodHeading(now)
            scan.fieldOfView = ScanSession.screenField(picture: field.h, size: pictureSize, screen: view)
            scan.score(now)
            if let top = scan.candidates.first, isScan || top.uic == wantedStop,
               scan.departuresDue(top.uic, now) { loadDepartures(top) }
        }
        if let photo { look(photo, now: now) }
        askSession(now)
        if isScan { refreshSheet(now) }
        refreshMarks(now)
        refreshStatus()
        if developer { diagnose(now) }
    }

    /// The camera's direction, while it is known.
    private func goodHeading(_ now: Double) -> (degrees: Double, accuracy: Double)? {
        now - poseAt < 3 ? direction :
            nil
    }

    private func judgeCompass(_ now: Double) {
        var error = location.headingAccuracy
        #if DEBUG
            if let e = sceneCompassError { error = e }
        #endif
        direction = trust.check(pose, error: error, now: now)
        // a good compass that has long disagreed: ARKit took a wrong north when it began
        if let since = trust.apartSince, now - since > 6, let error, error <= 15, now - lastNorth > Every.north { (
            lastNorth,
            northAgain
        ) = (now, northAgain + 1) }
    }

    /// The ride whose own run the live board has coming or standing at the stop.
    private func waitingRide(_ now: Double) -> Int? {
        guard case .board(let i)? = phase, let run = seen.run, !run.cancelled,
              run.state == .approaching || run.state == .atStop else { return nil }
        return i
    }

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

    @ObservationIgnored private var settling = PhaseSettle()

    private func setPhase(_ p: ARPhase) {
        guard p != phase else { return }
        phase = p
        generation += 1
        (session, seen) = (nil, VehicleWatch.Look())
        boardTask?.cancel()
        boardTask = nil
        vehicles = []
        said = SaidLately()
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

    /// The search for a ride's vehicle, from the start: nothing read for an older one counts (its answers know their session).
    private func startSession(_ i: Int, board: VehicleBoard? = nil) {
        let s = VehicleWatch(ride: rides[i].rideToBoard)
        (session, seen, vehicles, vehiclePose) = (s, VehicleWatch.Look(), [], nil)
        if let board { Task { [weak self] in let l = await s.board(board); self?.took(l, from: s) } }
        said = SaidLately()
        #if DEBUG
            recorder?.begin(rides[i].rideToBoard)
            if let board { recorder?.board(board) }
        #endif
    }

    /// What a session says now, unless another one has taken its place.
    private func took(_ l: VehicleWatch.Look, from s: VehicleWatch) {
        guard s === session else { return }
        seen = l
        refreshMarks(Self.now())
    }

    private func askSession(_ now: Double) {
        guard let session, !looking else { return }
        looking = true
        Task { [weak self] in
            let l = await session.look(now)
            self?.looking = false
            self?.took(l, from: session)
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
        guard let res = try? await kante.match(req), g == generation, res.reason == .unique,
              res.hasMatch else { return }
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
                await take(b, for: i, generation: g)
                return
            }
        #endif
        let r = rides[i]
        let req = KanteAR.dueRequest(
            station: r.boardingStopID,
            near: Kante_V1_Coord(r.boardingCoordinate),
            to: r.alightStopID
        )
        let due = try? await kante.due(req)
        guard g == generation else { return }
        guard let due else {
            #if DEBUG
                recorder?.boardFailed(Self.now())
            #endif
            return
        }
        await take(VehicleBoard(due: due, at: Self.now()), for: i, generation: g)
    }

    /// A new board: the vehicles' labels go by it, and the ride by the rider's own run on it, when it leaves now and from where.
    private func take(_ board: VehicleBoard, for i: Int, generation g: Int) async {
        guard let session else { return }
        let now = await session.board(board)
        guard session === self.session else { return }
        took(now, from: session)
        #if DEBUG
            recorder?.board(board)
        #endif
        if let run = now.run, rides[i].follow(run) {
            // from another platform: a new target, everything afresh
            startSession(i, board: board)
            tell(String(localized: "Your \(rides[i].line) leaves from \(rides[i].boardingPointName) now."))
        }
        if !rides[i].boardingKnown, let at = await place(of: rides[i]), g == generation,
           !rides[i].boardingKnown { rides[i].board(at: at) }
    }

    /// Where the platform is that a ride leaves from now: as its trip has it, else by the platform's name among the stop's.
    private func place(of r: ARGuidanceContext.Ride) async -> CLLocationCoordinate2D? {
        if let trip = r.tripID, let day = r.serviceDate {
            var q = Kante_V1_TripRequest()
            q.id = trip
            q.date = day
            if let t = try? await kante.cachedTrip(q), let call = t.calls.first(where: { $0.quay.id == r.quayID }),
               !call.quay.pos.isZero { return call.quay.pos.coordinate }
        }
        let key = PlatformPack.platformKey(r.quayLabel)
        guard !key.isEmpty, let uic = r.boardingStopID.flatMap(PlatformPack.uic),
              let st = await PlatformStore.shared.pack()?.stop(uic: uic) else { return nil }
        let edges = st.edges.filter { $0.key == key }
        return edges.count == 1 ? edges[0].coordinate : nil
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
                if let t = try? await self?.kante.cachedTrip(r), let self, g == self.generation,
                   let call = t.calls.last(where: { $0.quay.stationID == to }),
                   call.hasArr { self.rides[i].arrival = Date(kante: call.arr) }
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
        if up != frame.up { hold(frame.up) }
        (pose, poseAt, field) = (frame.pose, frame.at, frame.field)
        if pictureSize != frame.size { pictureSize = frame.size }
        let now = Self.now()
        judgeCompass(now)
        moveMarks()
        look(frame, now: now)
    }

    /// The phone is held another way: the picture stands on another edge, and what was marked on it lies elsewhere until it is read again.
    private func hold(_ edge: ScreenEdge) {
        up = edge
        (vehicles, seen.labels, vehiclePose) = ([], [], nil)
        (sign, signPose, tapAt, tapped) = (nil, nil, nil, nil)
        scan.turned()
        guard let session else { return }
        Task { [weak self] in let l = await session.turned(Self.now()); self?.took(l, from: session) }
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
            let photoDue = !settled && photoFails < 3 && (known >= 2 || (photo != nil && known > 0)) &&
                !(photo != nil && photoLooks > 0)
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
        guard let session else { return }
        detecting = true
        lastDetect = Self.now()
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
            guard session === self.session,
                  frame.up == self.up else { return } // (another ride, another platform, or the phone turned by now)
            let moved = self.vehiclePose?.shift(to: frame.pose, field: frame.field)
            self.vehiclePose = frame.pose
            self.took(
                await session
                    .detections(found, at: frame.at, dx: moved?.dx, dy: moved?.dy, pan: moved?.pan, now: Self.now()),
                from: session
            )
            #if DEBUG
                self.recorder?.detections(found, at: frame.at, shift: moved)
            #endif
        }
    }

    private func readDisplay(_ frame: CameraFrame, slower: Double) {
        guard let session else { return }
        reading = true
        Task { [weak self] in
            let target = await session.readTarget(Self.now()).map(VehicleBoxes.displayBand) ?? VehicleBoxes.road
            let t0 = Self.now(), texts = try? await SignReader.shared.read(frame, region: target, settings: .display)
            guard let self else { return }
            let now = Self.now(), took = now - t0
            self.reading = false
            self.nextDisplay = texts == nil ? now + 1 : now + max(Every.display * slower, took * slower)
            self.readMs = (self.readMs + [took * 1000]).suffix(20)
            guard let texts, session === self.session, frame.up == self.up else { return }
            self.took(await session.words(texts, capturedAt: frame.at, now: now), from: session)
            #if DEBUG
                self.recorder?.words(texts, capturedAt: frame.at, now: now)
            #endif
            self.refreshMarks(now)
        }
    }

    // MARK: Signs

    private func readSign(_ frame: CameraFrame) {
        reading = true
        let tap = tapAt, g = generation, still = photo != nil, session = session
        if still { photoReads += 1 }
        let region = tap.map { TextBox(max(0, min(0.3, $0.x - 0.35)), max(0, min(0.72, $0.y - 0.14)), 0.7, 0.28) }
        Task { [weak self] in
            let texts = try? await SignReader.shared.read(
                frame,
                region: region,
                settings: .sign,
                sharpOnly: tap == nil && !still
            )
            guard let self else { return }
            defer {
                self.reading = false
                self.lastSign = Self.now()
            }
            if tap != nil, tap == self.tapAt { (self.tapAt, self.tapped) = (nil, nil) }
            guard let texts, g == self.generation else { return }
            let now = Self.now()
            if !texts.isEmpty {
                IndoorNavigator.shared.sign(
                    SeenText.inReadingOrder(texts), age: now - frame.at,
                    still: still || self.photo != nil, vehicles: session != nil
                )
            }
            if tap == nil, let session, session === self.session, frame.up == self.up {
                // a display read with the signs is a read of that vehicle too
                let seen = texts.filter { $0.score >= 0.3 }.map { SeenText(
                    text: $0.text,
                    box: $0.box,
                    score: max(0.5, $0.score)
                ) }
                self.took(await session.words(seen, capturedAt: frame.at, now: now), from: session)
                #if DEBUG
                    self.recorder?.words(seen, capturedAt: frame.at, now: now)
                #endif
            }
            await self.scan.useText(
                texts,
                size: frame.size,
                tap: tap != nil,
                shotHeading: frame.pose.heading,
                now: now
            )
            // (read all the same, but not marked, if the phone was turned meanwhile)
            if self.photo == nil,
               frame.up != self.up { self.scan.turned() }
            else if self.scan.highlight?.at == now { self.signPose = frame.pose }
        }
    }

    /// The traveller pointed at a place on the screen: the sign there is read next. Answers false when that is not on the picture.
    func tap(_ p: CGPoint) {
        guard wantsSigns,
              let at = ScreenFit(picture: pictureSize, screen: view)?.share(of: up.upright(p, on: screen))
        else { return }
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
        photo = picture.map { CameraFrame(
            picture: $0,
            at: Self.now(),
            pose: CameraPose(heading: nil, pitch: 0),
            field: field
        ) }
        scan.still = photo != nil
        scan.reset()
        (sign, signPose, tapAt, tapped, tags) = (nil, nil, nil, nil, [])
        (lastSign, lastPhoto, photoReads, photoLooks) = (0, 0, 0, 0)
        if let photo { (pictureSize, up) = (photo.size, photo.up) } // (it lies on the screen as the app does)
    }

    // MARK: The stop's departures and the next ride

    private func loadDepartures(_ c: ScanSession.Candidate) {
        let uic = c.uic, stop = c.stop, asked = scan.generation
        // (a stop is asked of the server only once the camera has recognised it, not for being near)
        let isRecognised = scan.recognised(c, Self.now()) != nil
        scan.update(uic) { $0.departuresBusy = true }
        Task { [weak self] in
            guard let kante = self?.kante else { return }
            var answer: Kante_V1_DeparturesResponse?, failure: KanteError?
            // some stations go by an id without "Parent"
            let ids = Station.ids(uic: String(uic))
            if !ids.isEmpty {
                for station in ids where answer == nil {
                    var r = Kante_V1_DeparturesRequest()
                    r.station = station
                    r.limit = 200
                    do {
                        do { answer = try await kante.nearbyDepartures(r) } catch {
                            guard isRecognised else { throw error }
                            answer = try await kante.departures(r)
                        }
                        if let a = answer { answer = await DeparturesModel.shared.marked(a) }
                        failure = nil
                    } catch let e as KanteError {
                        failure = e
                        if e.reason != .refused { break }
                    } catch { failure = KanteError(reason: .down); break }
                }
            }
            guard let self else { return }
            let now = Self.now()
            self.scan.update(uic, askedIn: asked) { ev in
                ev.departuresBusy = false
                if let failure, failure.reason != .refused {
                    (ev.departuresFailed, ev.departuresWhy, ev.departuresAt) = (
                        true,
                        failure.reason == .off ? .off : .down,
                        now - 45
                    )
                } else {
                    (ev.departures, ev.departuresFailed, ev.departuresWhy) = (
                        answer.map { QuayEdges.departures(stop, $0) } ?? [],
                        false,
                        nil
                    )
                    (ev.departuresAt, ev.departuresGoodAt) = (now, now)
                }
            }
        }
    }

    func retryDepartures() {
        guard let c = scan.candidates.first else { return }
        scan.update(c.uic) { $0.departuresAt = nil }
    }

    /// The next ride for Scan: its stop and the edge it leaves from (apps/web/src/extensions/ar `scanRouteOf`).
    private func route(_ r: ARGuidanceContext.Ride) -> ScanRoute? {
        guard let uic = r.boardingStopID.flatMap(PlatformPack.uic) else { return nil }
        let key = PlatformPack.platformKey(r.quayLabel), st = scan.pack?.stop(uic: uic)
        // (moved to a platform whose place is not known yet: by its name alone)
        let edge = st?.edges.indices.map { (
            i: $0,
            d: r.boardingKnown ? GuidanceMath.distance(st!.edges[$0].coordinate, r.boardingCoordinate) : 0
        ) }
        .filter { $0.d < 12 && (key.isEmpty ? r.boardingKnown : st!.edges[$0.i].key == key) }.min { $0.d < $1.d }?.i
        return ScanRoute(
            uic: uic,
            name: r.boardingStopName,
            edge: edge,
            exact: edge != nil && !key.isEmpty,
            line: r.line,
            to: r.destination,
            time: r.departure
        )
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
        let labels = (session == nil ? [] : seen.labels)
            .filter { $0.kind == .green || $0.kind == .red || !$0.text.isEmpty }
        let marks = labels.map { VehicleMark(
            id: $0.track,
            box: $0.box,
            kind: $0.kind,
            text: $0.text,
            misleads: $0.kind == .red && $0.reason != "display_matches_other_departure"
        ) }
        if marks != vehicles { vehicles = marks }
        for l in labels {
            guard l.kind == .green || l.kind == .red, said.isNews(l.text, now: now) else { continue }
            if l.kind == .green { found += 1 }
            AccessibilityNotification.Announcement(l.text).post()
        }
        var mark: SignMark?
        if let h = scan.highlight, isScan || (h.uic == wantedStop && wantsSigns), pictureSize.width > 0 {
            let turned = (now - poseAt < 3 ? pose.heading : nil).flatMap { a in h.heading.map { ScanSession.angle(
                a,
                $0
            ) >= 5 } } ?? false
            if photo != nil || (now - h.at < 5 && !turned) {
                var box = h.box
                // a sign that fills the screen: only its name
                if box.area > 0.6 { box = h.name.grown(dx: 8 / pictureSize.width, dy: 8 / pictureSize.height) }
                mark = SignMark(box: box, kind: h.kind, label: h.label, note: h.note)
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
        func differs(_ a: CGSize,
                     _ b: CGSize) -> Bool
        {
            abs(a.width - b.width) > 0.0015 || abs(a.height - b.height) > 0.0015
        }
        let v = vehicles.isEmpty ? .zero : shift(vehiclePose), s = sign == nil ? .zero : shift(signPose)
        if differs(v, vehicleShift) { vehicleShift = v }
        if differs(s, signShift) { signShift = s }
        placeTags()
    }

    private func placeTags() {
        let now = Self.now()
        var out: [StopTag] = []
        if photo == nil, wantsSigns, let pos = scan.here, let look = goodHeading(now)?.degrees, view.width > 0 {
            let half = scan.fieldOfView / 2, want = wantedStop, ride = boardingRide.flatMap(route)
            let shown = isScan ? Array(scan.candidates.prefix(12)) : scan.candidates.filter { $0.uic == want }.prefix(1)
                .map { $0 }
            for (n, c) in shown.enumerated() {
                let mine = ride?.edge.flatMap { c.stop.edges.indices.contains($0) ? $0 : nil }
                let e = c.stop.edges[mine ?? c.aheadEdge ?? c.nearEdge],
                    ref = isScan || (mine != nil && ride?.exact == true) ? e.ref : ""
                let off = GuidanceMath.turn(toward: GuidanceMath.bearing(pos.coordinate, e.coordinate), from: look)
                guard abs(off) <= half + 4 else { continue }
                let d = GuidanceMath.distance(pos.coordinate, e.coordinate)
                let x = 0.5 + tan(off * .pi / 180) / tan(half * .pi / 180) * 0.5
                // far stops hang higher; all of them go up and down with the horizon
                let y = 0.42 - min(0.2, d / 1000) + max(-0.15, min(0.2, pose.pitch / field.v)) - Double(n % 3) * 34 /
                    max(
                        1,
                        view.height
                    )
                out.append(StopTag(
                    id: c.uic,
                    name: StopName.short(c.stop.name),
                    mode: c.stop.mode,
                    ref: ref,
                    metres: Int(d.rounded()),
                    x: (x * 500).rounded() / 500,
                    y: (y * 500).rounded() / 500,
                    recognised: n == 0 && scan.recognised(c, now) != nil
                ))
            }
        }
        if out != tags { tags = out }
    }

    private func refreshCard(_ now: Double, _ tracked: TrackedTrip?) {
        let fix = location.location, look = goodHeading(now)?.degrees
        var target: CLLocationCoordinate2D?, name = "", way: [ARGuidanceContext.Point] = [], rail = false
        switch phase {
        case .board(let i)?: (target, name, way, rail) = (
                rides[i].boardingKnown ? rides[i].boardingCoordinate : nil,
                rides[i].boardingPointName,
                rides[i].approach,
                rides[i].isRail
            )
        case .walk?: (target, name, way) = (
                context?.destinationCoordinate,
                context?.destinationName ?? String(localized: "your destination"),
                context?.lastWalk ?? []
            )
        default: break
        }
        let distance = target.flatMap { t in fix.map { GuidanceMath.distance($0.coordinate, t) } }
        if let target, let fix, let look, GuidanceMath.showsArrow(
            accuracy: fix.horizontalAccuracy,
            heading: look,
            distance: distance
        ) {
            // along the planned way; without one, or away from it, straight at the target and never on the ground
            let ahead = WayAhead(from: fix.coordinate, accuracy: fix.horizontalAccuracy, along: way.map(\.coordinate))
            let b = ahead?.bearing ?? GuidanceMath.bearing(fix.coordinate, target), t = GuidanceMath.turn(
                toward: b,
                from: look
            ), ground = ahead?.underfoot == true && !rail
            if arrowBearing.map({ abs($0 - b) > 0.5 }) ?? true { arrowBearing = b }
            if turn.map({ abs($0 - t) > 1 }) ?? true { turn = t }
            if ground != arrowOnGround { arrowOnGround = ground }
        } else {
            if arrowBearing != nil { arrowBearing = nil }
            if turn != nil { turn = nil }
            if arrowOnGround { arrowOnGround = false }
        }
        let place = distance
            .map { $0 <= 8 ? String(localized: "You're at \(name)") : "\(name) · \(GuidanceMath.distanceWords($0))" } ??
            name
        var t = "", sub = ""
        switch phase {
        case .board(let i)?:
            t = !seen.banner.isEmpty ? seen.banner : "\(rides[i].line) → \(rides[i].destination)"
            sub = place
        case .ride(let i)?:
            let r = rides[i], line = "\(r.line) → \(r.destination)"
            t = switch r.mode {
            case "train": String(localized: "On \(line)")
            case "tram": String(localized: "On Tram \(line)")
            case "boat": String(localized: "On Boat \(line)")
            case "cable car": String(localized: "On Cable car \(line)")
            case "metro": String(localized: "On Metro \(line)")
            default: String(localized: "On Bus \(line)")
            }
            let left = tracked?.stopsLeft ?? r.stopsLeft(
                now: AppClock.now,
                at: ARPhase.usable(fix, now: AppClock.now, offset: AppClock.shared.offset)
            )
            sub = [String(localized: "Get off at \(r.alightStopName)"),
                   left
                       .map { $0 > 1 ? String(localized: "\($0) stops") : $0 == 1 ? String(localized: "next stop") : ""
                       } ??
                       "",
                   (tracked?.arrival ?? r.arrival).map(SwissTime.clock) ?? ""].filter { !$0.isEmpty }
                .joined(separator: " · ")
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
            if ProcessInfo.processInfo.thermalState == .critical { s = (
                "Your iPhone is hot",
                Text("The camera reads less often until it has cooled down.")
            ) } else if isScan {
                let pos = scan.here,
                    title: LocalizedStringKey = pos == nil ? "Point at a stop sign" : goodHeading(Self.now()) != nil ?
                    "Look around" : "Point at a stop"
                s = (
                    title,
                    pos
                        .map {
                            $0
                                .accuracy > 60 ?
                                Text("Location ±\(Int($0.accuracy.rounded())) m. Tap a sign to read it.") :
                                Text("Tap a sign to read it.")
                        } ?? Text("Tap a sign to read it.")
                )
            }
        }
        if s?.0 != status?.title || s?.1 != status?.detail { status = s }
    }

    // MARK: Developer mode

    private func diagnose(_ now: Double) {
        func mean(_ a: [Double]) -> Int {
            a.isEmpty ? 0 : Int(a.reduce(0, +) / Double(a.count))
        }
        let ls = seen.labels
        let what = switch phase {
        case .board?: "board"; case .ride?: "ride"; case .walk?: "walk"; case .arrived?: "arrived"; case nil: "scan"
        }
        var line = "\(what) · video \(Int(pictureSize.width))×\(Int(pictureSize.height)) · detect \(mean(detectMs)) ms · Vision \(mean(readMs)) ms"
        if session != nil, !seen.usesGyro { line += " (gyro shift off)" }
        if goodHeading(now) == nil { line += " · compass not ready" }
        if slower > 1 { line += " · slower ×\(slower)" }
        if isScan { line += "\nstops near: \(scan.candidates.count)" }
        else if ls.isEmpty { line += "\nno vehicles" }
        else { line += "\n" + ls.map { "#\($0.track) \($0.kind.rawValue) \($0.reason)" }.joined(separator: " · ") }
        if let trouble { line += "\n" + trouble }
        if diagnostics != line { diagnostics = line }
    }

    #if DEBUG
        /// The last ten seconds as a file for the web's replay test (docs/ar-field-test.md); nil with nothing recorded.
        func capture() -> URL? {
            recorder?.file(now: Self.now(), labels: seen.labels, banner: seen.banner)
        }
    #endif
}

/// The models are let go two minutes after the camera has closed: opened again within that time, it finds them ready.
enum EyesRest {
    private static var task: Task<Void, Never>?
    static var isWaiting: Bool { task != nil }

    static func soon() {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            task = nil
            await release()
        }
    }

    private static func release() async {
        await VehicleDetector.shared.release()
        await PhotoReader.shared.release()
    }

    /// The memory is short: closed as the camera is, it does not wait for the two minutes. - Returns: whether they waited
    @discardableResult static func memoryIsShort() -> Bool {
        guard task != nil else { return false }
        cancel()
        Task { await release() }
        return true
    }

    static func cancel() {
        task?.cancel(); task = nil
    }
}

private extension Result where Failure == Error {
    static func of(_ work: () async throws -> Success) async -> Self {
        do { return .success(try await work()) } catch { return .failure(error) }
    }
}
