import CoreLocation
import CoreMotion
import Foundation

/// Keeps track of where you are in the station that is open in 3D, with the phone's motion sensors, barometer, compass and
/// GPS, and with the signs the AR camera reads. It goes on for ten minutes after the view was closed, so that opening it
/// again knows your floor. Nothing leaves the phone.
final class IndoorNavigator {
    static let shared = IndoorNavigator()
    private static let keepS = 600.0, signKeptS = 120.0

    private(set) var session: IndoorSession?
    private var key: String?
    private var open = false
    private let motion = CMMotionManager(), altimeter = CMAltimeter()
    private var retained: Task<Void, Never>?
    private var signs: [(text: String, at: Double)] = []
    private var lastFix: CLLocation?
    private var lastSign = 0.0

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// The station's view opened.
    func opened(_ model: Station3D.Model, day: String?) async -> IndoorSession {
        retained?.cancel()
        open = true
        if let session, key == model.key { await session.shownAgain(); return session }
        stop()
        let s = await Self.make(model, day: day)
        // (closed or another one opened meanwhile)
        guard open, !Task.isCancelled else { return s }
        session = s
        key = model.key
        if let f = lastFix, -f.timestamp.timeIntervalSinceNow < IndoorSession.gpsFreshS { feed(f) }
        let t = now
        for x in signs where t - x.at < Self.signKeptS { await s.sign(x.text, now: t) }
        signs = []
        start(s)
        return s
    }
    @concurrent private static func make(_ m: Station3D.Model, day: String?) async -> IndoorSession { IndoorSession(m, day: day) }

    func closed() {
        open = false
        retained = Task {
            try? await Task.sleep(for: .seconds(Self.keepS))
            if !Task.isCancelled { stop() }
        }
    }

    // MARK: - Readings

    func feed(_ fix: CLLocation) {
        lastFix = fix
        guard let session, fix.horizontalAccuracy >= 0 else { return }
        let c = fix.coordinate, age = max(0, -fix.timestamp.timeIntervalSinceNow), t = now
        Task { await session.gps(latitude: c.latitude, longitude: c.longitude, accuracy: fix.horizontalAccuracy, course: fix.course, at: t - age, now: t) }
    }

    func feed(heading: Double) {
        guard let session else { return }
        let t = now
        Task { await session.compass(heading, accuracy: nil, now: t) }
    }

    /// A sign the camera read; kept for the station's view for two minutes where none is open.
    func sign(_ text: String) {
        let t = now
        // (the camera reads one sign many times a second: that is one sighting, not many)
        guard t - lastSign > 3 else { return }
        lastSign = t
        if let session { Task { await session.sign(text, now: t) } } else { signs = (signs.filter { t - $0.at < Self.signKeptS } + [(text, t)]).suffix(5) }
    }

    // MARK: - Sensors

    private func start(_ s: IndoorSession) {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.underlyingQueue = s.queue
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 1 / 60
            motion.startDeviceMotionUpdates(to: q, withHandler: Self.onMotion(s))
        }
        if CMAltimeter.isRelativeAltitudeAvailable() { altimeter.startRelativeAltitudeUpdates(to: q, withHandler: Self.onPressure(s)) }
    }
    // (made outside the main actor: they are called on the session's queue)
    nonisolated private static func onMotion(_ s: IndoorSession) -> CMDeviceMotionHandler {
        { [weak s] m, _ in
            guard let m, let s else { return }
            let g = m.gravity, a = m.userAcceleration, r = m.rotationRate, t = m.timestamp
            s.assumeIsolated {
                $0.moved(t: t, dt: 1 / 60, gravity: .init(g.x, g.y, g.z), acceleration: .init(a.x, a.y, a.z), rotation: .init(r.x, r.y, r.z))
            }
        }
    }
    nonisolated private static func onPressure(_ s: IndoorSession) -> CMAltitudeHandler {
        { [weak s] d, _ in
            guard let d, let s else { return }
            let hPa = d.pressure.doubleValue * 10, t = d.timestamp
            s.assumeIsolated { $0.pressure(hPa, t: t) }
        }
    }

    private func stop() {
        retained?.cancel()
        motion.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        session = nil
        key = nil
    }
}
