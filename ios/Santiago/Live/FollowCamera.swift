import CoreLocation
import Observation
import UIKit

/// The map following the traveller (src/app/follow-cam.ts): them low in the free part, looking ahead, tilted, turned the way they face, as
/// close as their pace asks. A pinch keeps following, nearer or further; two fingers up or down choose flat or tilted for good; a pan or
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
    /// It may draw but in the background. (On its way back from there the map counts as seen a moment before. Under a question of the system, as the first
    /// Start brings them, the app is not active, but the map is seen beside it and goes to them.)
    @ObservationIgnored var appState: () -> UIApplication.State = { UIApplication.shared.applicationState }
    /// Nobody has seen where the map was: it goes to them at once, as soon as it may.
    @ObservationIgnored private var wasUnseen = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var aim: FollowCam.Aim?
    @ObservationIgnored private var bearing: Double?
    @ObservationIgnored private var zoomBias = 0.0
    @ObservationIgnored private var trustsCompass = true
    /// Started, and no position has come since.
    @ObservationIgnored private var isWaiting = false
    /// Fingers are zooming, or (true) tilting: the map is theirs until it rests.
    @ObservationIgnored private var held: Bool?
    @ObservationIgnored private var movedAt = 0.0
    @ObservationIgnored private var isFlat: Bool { didSet { UserDefaults.standard.set(isFlat, forKey: Self.flatKey) } }
    private static let flatKey = "santiago.follow.flat", restS = 0.25

    init(app: AppModel) {
        self.app = app
        isFlat = UserDefaults.standard.bool(forKey: Self.flatKey)
        app.map.onUserGesture(self) { [weak self] g in self?.touched(g) }
        app.map.onCameraMove(self) { [weak self] _ in self?.movedAt = CACurrentMediaTime() }
    }

    func start() {
        if state == .off { (bearing, zoomBias, isWaiting) = (nil, 0, true) }
        state = .on
        (aim, held, wasUnseen) = (nil, nil, false)
        app.map.takeCamera(self, losesTo: [.pan, .rotate]) { [weak self] in self?.pause() }
        app.map.onTilt = { [weak self] in self?.tilted($0) ?? false }
        loop?.cancel()
        step(first: true)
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
        app.map.onTilt = nil
        let mine = app.map.hasCamera(self)
        app.map.releaseCamera(self)
        if mine { app.map.setCamera(heading: 0, pitch: 0, duration: 0.5) }
    }

    private func touched(_ g: MapGesture) {
        guard state == .on, g == .zoom || g == .pitch else { return }
        held = held == true || g == .pitch
        movedAt = CACurrentMediaTime()
    }

    /// Two taps, or two fingers up or down: flat or tilted from here on, also while the map is theirs.
    private func tilted(_ flat: Bool?) -> Bool {
        if let flat { isFlat = flat }
        guard state == .on else { return false }
        if held == nil { step(first: true) }
        return true
    }

    /// The fingers are off the map, and it rests: what they chose stays.
    private func release(tilted: Bool, _ zoom: Double) {
        if !tilted { zoomBias = app.map.zoom - zoom }
        (held, aim) = (nil, nil)
    }

    private func step(first: Bool = false) {
        guard state == .on, app.map.isSeen, appState() != .background, let view = app.map.viewport else { return }
        var now = here()
        // (one from before Start may be of another place)
        if isWaiting, now?.isOld == true { now = nil }
        // (they are found: as quickly there as if they had been known at once)
        let first = first || wasUnseen || (isWaiting && now != nil)
        guard let here = now ?? (isWaiting ? place() : nil) else { return }
        if now != nil { isWaiting = false }
        if isHere != (now != nil) { isHere = now != nil }
        let zoom = FollowCam.zoom(onRide: here.onRide, spanM: here.span?.metres, stops: here.span?.stops ?? .max, width: view.size.width)
        if let held {
            guard !app.map.isTouched, CACurrentMediaTime() - movedAt > Self.restS else { return }
            release(tilted: held, zoom)
        }
        trustsCompass = FollowCam.trusts(spread: app.location.headingSpread, before: trustsCompass)
        let facing = app.location.heading.map { FollowCam.Heading(deg: $0, spread: app.location.headingSpread) }.flatMap { trustsCompass || (here.bearing == nil && !here.isOld) ? $0 : nil }
        // (where they are not yet, it does not matter how they hold the phone)
        let way = now == nil ? nil : FollowCam.heading(onRide: here.onRide, course: course(), compass: facing)
        var turn = aim?.bearing ?? view.heading
        if let to = FollowCam.target(onRide: here.onRide, lineBearing: here.bearing, heading: way) {
            bearing = to.deg
            if first || FollowCam.shouldTurn(current: turn, target: to.deg, deadband: to.deadband) { turn = to.deg }
        } else if first, let bearing { turn = bearing }
        let z = min(MapZoom.max, max(MapZoom.min, zoom + zoomBias)), pitch = isFlat ? 0 : FollowCam.pitch
        let free = max(0, view.size.height - app.map.insets.top - app.map.insets.bottom)
        let center = FollowCam.center(for: here.position, below: free * (FollowCam.dotAt - 0.5), height: view.size.height, zoom: z, bearing: turn, pitch: pitch)
        let to = FollowCam.Aim(center: center, zoom: z, bearing: turn, pitch: pitch)
        guard first || FollowCam.shouldMove(from: aim, to: to) else { return }
        aim = to
        app.map.setCamera(center: center, zoom: z, heading: turn, pitch: pitch, duration: wasUnseen ? 0 : first ? FollowCam.firstS : FollowCam.easeS, curve: .linear, by: self, over: here.position)
        wasUnseen = false
    }
}
