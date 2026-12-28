import CoreLocation
import Observation
import UIKit

/// The map following the traveller (apps/web/src/app/follow-cam.ts): them low in the free part, looking ahead, tilted, turned the way they face, as
/// close as their pace asks. Four times a second, and with each fix, it looks where they are, which way they go and how near it is to be; in between `FollowGlide`
/// says in every frame how the map lies: nothing of it begins anew with a fix. A pinch keeps following, nearer or further; two fingers up or down choose flat or tilted for good; a pan or
/// a turn of the map stops it until "Back to where you are". Before the first position of the trip it shows where the trip goes on.
@Observable
final class FollowCamera {
    enum State { case off, on, paused }
    typealias Here = FollowCam.Here

    private(set) var state = State.off
    /// The map is where they are, not on its way to a position that has yet to come.
    private(set) var isHere = false

    @ObservationIgnored private let app: AppModel
    /// nil: there is no position to follow now.
    @ObservationIgnored var here: () -> Here? = { nil }
    /// Where the trip goes on, for as long as nobody knows where they are.
    @ObservationIgnored var place: () -> Here? = { nil }
    @ObservationIgnored var course: () -> LiveCourse? = { nil }
    /// Where the vehicle that carries them is drawn in the frame to come, for as long as the phone's position puts it there; nil: no such one, and the camera
    /// goes with their fixes. The one place that says what is followed is `steer`.
    @ObservationIgnored var vehicle: () -> CLLocationCoordinate2D? = { nil }
    /// It may draw but in the background. (On its way back from there the map counts as seen a moment before. Under a question of the system, as the first
    /// Start brings them, the app is not active, but the map is seen beside it and goes to them.)
    @ObservationIgnored var appState: () -> UIApplication.State = { UIApplication.shared.applicationState }
    /// Nobody has seen where the map was: it goes to them at once, as soon as it may.
    @ObservationIgnored private var wasUnseen = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var glide: FollowGlide?
    @ObservationIgnored private var seen: (
        fixAt: Double?,
        place: CLLocationCoordinate2D,
        at: Double,
        mode: Kante_V1_Mode?
    )?
    /// How near it would be without them, and how much nearer they chose.
    @ObservationIgnored private var usual = FollowCam.walkZoom
    @ObservationIgnored private var zoomBias = 0.0
    /// How close it is on this walk, and how much of the map's height was free when that was chosen; nil until the next bend is known and the sheet
    /// has come to rest.
    @ObservationIgnored private var walkZoom: (zoom: Double, free: Double)?
    @ObservationIgnored private var insets = (now: UIEdgeInsets.zero, since: 0.0)
    @ObservationIgnored private var trustsCompass = true
    /// Started, and no position has come since.
    @ObservationIgnored private var isWaiting = false
    /// Fingers are zooming or tilting: the map is theirs until it rests.
    @ObservationIgnored private var held: (tiltFrom: Double, tilts: Bool)?
    @ObservationIgnored private var movedAt = 0.0
    @ObservationIgnored private var isFlat: Bool {
        didSet {
            UserDefaults.standard.set(isFlat, forKey: Self.flatKey)
            if isFlat != oldValue { walkZoom = nil } // (tilted, more of the way is seen)
        }
    }
    private static let flatKey = "santiago.follow.flat", tiltSlop = 16.0, restS = 0.5, settledS = 0.6, moreFree = 40.0

    init(app: AppModel) {
        self.app = app
        isFlat = UserDefaults.standard.bool(forKey: Self.flatKey)
        app.map.onUserGesture(self) { [weak self] g in self?.touched(g) }
        app.map.onCameraMove(self) { [weak self] _ in self?.movedAt = CACurrentMediaTime() }
    }

    func start() {
        if state == .off { (zoomBias, isWaiting) = (0, true) }
        state = .on
        (glide, held, walkZoom, wasUnseen) = (nil, nil, nil, false)
        insets = (app.map.insets, CACurrentMediaTime()) // (at rest for long already, but Start lets the sheet down)
        app.map.takeCamera(self, losesTo: [.pan, .rotate]) { [weak self] in self?.pause() }
        loop?.cancel()
        step()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let map = self?.app.map else { return }
                if !map.isSeen {
                    self?.wasUnseen = true
                    await map.comesInSight()
                    if Task.isCancelled { return }
                    self?.step()
                }
                try? await Task.sleep(for: .seconds(FollowCam.everyS))
                if Task.isCancelled { return }
                self?.step()
            }
        }
    }

    /// The map is the traveller's until "Back to where you are".
    func pause() {
        if state == .on { state = .paused }
        isHere = false
        loop?.cancel()
        loop = nil
    }

    /// The map lies flat and north-up again.
    func stop() {
        guard state != .off else { return }
        pause()
        state = .off
        let mine = app.map.hasCamera(self)
        app.map.releaseCamera(self)
        if mine { app.map.setCamera(heading: 0, pitch: 0, duration: 0.5) }
    }

    /// A fix has come.
    func noted() {
        if state == .on { step() }
    }

    private func touched(_ g: MapGesture) {
        guard state == .on, g == .zoom || g == .pitch else { return }
        if held == nil { held = (app.map.pitch, false) }
        if g == .pitch { held!.tilts = true }
        movedAt = CACurrentMediaTime()
    }

    /// The fingers are off the map, or a button or a tap wants it otherwise: what they chose stays.
    private func chose(_ zoom: Double, _ pitch: Double, byHand: Bool) {
        let h = held
        held = nil
        guard var g = glide else { return }
        if byHand {
            if let h,
               h.tilts { if abs(pitch - h.tiltFrom) >= Self.tiltSlop { isFlat = pitch < h.tiltFrom } }
            else { zoomBias = zoom - usual }
            g.hold(zoom: zoom, pitch: pitch)
        } else if abs(zoom - usual - zoomBias) > 0.02 { zoomBias = zoom - usual }
        else { isFlat = pitch < Self.tiltSlop }
        g.lie(zoom: near, pitch: tilt, at: CACurrentMediaTime(), atOnce: true)
        glide = g
    }
    #if DEBUG
        /// For the scenes: as if fingers had left the map so near.
        func pretendPinch(to zoom: Double) {
            chose(zoom, tilt, byHand: true)
        }
    #endif
    private var near: Double { min(MapZoom.max, max(MapZoom.min, usual + zoomBias)) }
    private var tilt: Double { isFlat ? 0 : app.map.levels.level != nil ? FollowCam.levelPitch : FollowCam.pitch }

    /// Where the vehicle that carries them stands, and since when: at a stop the camera rests with it, and looks four times a second whether it goes on.
    @ObservationIgnored private var stood: (at: CLLocationCoordinate2D, since: Double)?
    private static let creeps = 0.1, standsS = 1.0

    /// What the camera shows in this frame, and what it follows.
    private func steer() -> MapSteer? {
        guard state == .on, glide != nil else { return nil }
        // (nobody has seen it for a while: not a frame of where they were then, but at once where they are, as soon as `step` has looked)
        if !app.map.isSeen || appState() == .background { wasUnseen = true }
        guard !wasUnseen else { return nil }
        let carried = vehicle()
        let now = CACurrentMediaTime()
        if let carried, stood.map({ LiveGeo.distM($0.at, carried) < Self.creeps }) != true { stood = (carried, now) }
        return MapSteer(
            shot: glide!.shot(at: now, with: carried),
            mode: seen?.mode,
            isVehicle: carried != nil,
            isStill: glide!.isStill(at: now) && (carried == nil || now - stood!.since > Self.standsS)
        )
    }

    private func step() {
        guard state == .on, app.map.isSeen, appState() != .background, let view = app.map.viewport else { return }
        let time = CACurrentMediaTime()
        var now = here()
        // (one from before Start may be of another place)
        if isWaiting, now?.isOld == true { now = nil }
        guard let here = now ?? (isWaiting ? place() : nil) else { return }
        // (they are found: the map goes to them as at first)
        let isFound = isWaiting && now != nil
        if isFound { (isWaiting, walkZoom) = (false, nil) }
        if isHere != (now != nil) { isHere = now != nil }
        // (fingers that have only touched it change nothing)
        if held != nil, !app.map.isTouched, time - movedAt > Self.restS { held = nil }
        let asWalked = zoom(here, free: max(0, view.size.height - app.map.insets.top - app.map.insets.bottom), view)
        usual = !here.onRide && app.map.levels.level != nil ? max(asWalked, FollowCam.levelZoom) : asWalked
        trustsCompass = FollowCam.trusts(spread: app.location.headingSpread, before: trustsCompass)
        let facing = app.location.heading.map { FollowCam.Heading(deg: $0, spread: app.location.headingSpread) }
            .flatMap { trustsCompass || (here.bearing == nil && !here.isOld) ? $0 : nil }
        // (where they are not yet, it does not matter how they hold the phone)
        let way = now == nil ? nil : FollowCam.heading(onRide: here.onRide, course: course(), compass: facing)
        let turn = FollowCam.target(onRide: here.onRide, lineBearing: here.bearing, heading: way)
        guard var g = glide, !isFound else {
            glide = FollowGlide(
                here.position,
                .init(heading: turn?.deg ?? view.heading, zoom: near, pitch: tilt),
                onRide: here.onRide,
                at: time
            )
            (seen, wasUnseen) = ((here.fixAt, here.position, time, here.mode), false)
            app.map
                .goAlong(at: FollowCam.dotAt, by: self, chosen: { [weak self] in
                    self?.chose($0, $1, byHand: $2)
                }) { [weak self] in self?.steer() }
            return
        }
        let isNew = seen?.fixAt != here.fixAt
        if isNew || seen?.place.isSame(as: here.position) != true || time - (seen?.at ?? 0) > Self.againS {
            // (who stood when they were last measured still does. One that comes as good as with the last is taken with the next look)
            if g.note(
                here.position,
                speed: isNew || FixGlide.stands(here.speed) ? here.speed : nil,
                accuracy: here.accuracy,
                at: time
            ) { seen = (here.fixAt, here.position, time, here.mode) }
        }
        seen?.mode = here.mode
        if let turn { g.turn(to: turn.deg, deadband: turn.deadband, onRide: here.onRide) }
        // (how near it is on foot is chosen from what the sheet leaves free: that is no to and fro)
        g.lie(zoom: near, pitch: tilt, at: time, atOnce: wasUnseen)
        if wasUnseen { g.leap() }
        (glide, wasUnseen) = (g, false)
        app.map.goesAlong(by: self)
    }
    /// Seconds after which the same place counts as said again.
    private static let againS = 6.0

    /// On foot as close as shows the next bend of the way, once: it does not go in and out from bend to bend. Not while the sheet is on its way:
    /// after Start it goes down first, and little of the map is free. Where it begins to only after this was chosen (the phone had much to do), it is
    /// chosen once more: only for clearly more than was free then (`moreFree`), so that a sheet pulled up and let down again changes nothing.
    private func zoom(_ here: Here, free: Double, _ view: MapViewport) -> Double {
        guard !here.onRide else {
            walkZoom = nil
            return FollowCam.zoom(
                onRide: true,
                spanM: here.span?.metres,
                stops: here.span?.stops ?? .max,
                width: view.size.width
            )
        }
        let time = CACurrentMediaTime()
        if insets.now != app.map.insets { insets = (app.map.insets, time) }
        if let walkZoom, free <= walkZoom.free + Self.moreFree { return walkZoom.zoom }
        guard let bend = here.bend,
              time - insets.since >= Self.settledS else { return walkZoom?.zoom ?? FollowCam.walkZoom }
        let seen = FollowCam.ahead(
            below: 0,
            above: free * (FollowCam.dotAt - 0.08),
            height: view.size.height,
            zoom: FollowCam.walkZoom,
            latitude: here.position.latitude,
            pitch: isFlat ? 0 : FollowCam.pitch
        )
        let z = FollowCam.walkZoom(bend: bend, seen: seen)
        walkZoom = (z, free)
        return z
    }
}
