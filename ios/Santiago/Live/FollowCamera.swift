import CoreLocation
import Observation
import UIKit

/// The map following the traveller (src/app/follow-cam.ts): them low in the free part, looking ahead, tilted, turned the way they face, as
/// close as their pace asks. A pinch keeps following, nearer or further; two fingers up or down choose flat or tilted for good; a pan or
/// a turn of the map stops it until "Back to where you are".
@Observable
final class FollowCamera {
    enum State { case off, on, paused }
    /// Where the traveller is, and what they are on.
    struct Here {
        var position: CLLocationCoordinate2D
        var onRide = false
        /// Which way the trip goes there.
        var bearing: Double?
        /// The ride under way: from boarding to getting off (m), and its stops.
        var span: (metres: Double, stops: Int)?
    }

    private(set) var state = State.off

    @ObservationIgnored private let app: AppModel
    /// nil: there is no position to follow now.
    @ObservationIgnored var here: () -> Here? = { nil }
    @ObservationIgnored var course: () -> LiveCourse? = { nil }
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var aim: FollowCam.Aim?
    @ObservationIgnored private var bearing: Double?
    @ObservationIgnored private var zoomBias = 0.0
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
        if state == .off { (bearing, zoomBias) = (nil, 0) }
        state = .on
        (aim, held) = (nil, nil)
        app.map.takeCamera(self, losesTo: [.pan, .rotate]) { [weak self] in self?.pause() }
        app.map.onTilt = { [weak self] in self?.tilted($0) ?? false }
        loop?.cancel()
        step(first: true)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(FollowCam.everyS))
                self?.step()
            }
        }
    }

    /// The map is the traveller's until "Back to where you are".
    func pause() {
        if state == .on { state = .paused }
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
        guard state == .on, UIApplication.shared.applicationState == .active, let here = here(), let view = app.map.viewport else { return }
        let zoom = FollowCam.zoom(onRide: here.onRide, spanM: here.span?.metres, stops: here.span?.stops ?? .max, width: view.size.width)
        if let held {
            guard !app.map.isTouched, CACurrentMediaTime() - movedAt > Self.restS else { return }
            release(tilted: held, zoom)
        }
        let facing = app.location.heading.map { FollowCam.Heading(deg: $0, spread: app.location.headingSpread) }
        let way = FollowCam.heading(onRide: here.onRide, course: course(), compass: facing)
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
        app.map.setCamera(center: center, zoom: z, heading: turn, pitch: pitch, duration: first ? FollowCam.firstS : FollowCam.easeS, curve: .linear, by: self)
    }
}
