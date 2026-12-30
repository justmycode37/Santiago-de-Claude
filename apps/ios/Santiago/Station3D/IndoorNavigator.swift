import CoreLocation
import CoreMotion
import Foundation
import UIKit

/// Keeps track of where you are in the station that is open in 3D, with the phone's motion sensors, barometer, compass and
/// GPS, and with the signs the AR camera reads. It goes on for ten minutes after the view was closed, so that opening it
/// again knows your floor. Out of sight it rests, also while a journey keeps the app running. Nothing leaves the phone.
@MainActor final class IndoorNavigator {
    static let shared = IndoorNavigator()
    private let history = Sight()

    private var current: IndoorSession?
    private var key: String?, stationDay: String?
    private var closedAt: ContinuousClock.Instant?
    private let clock: () -> ContinuousClock.Instant

    /// The OS may defer the cleanup task. Live guidance also reads this while the 3D view is closed.
    var session: IndoorSession? {
        if current != nil, !retainedSession(sameStation: true) { stop() }
        return current
    }

    private func retainedSession(sameStation: Bool) -> Bool {
        guard let closedAt else { return sameStation }
        struct Check: Encodable { var elapsedMs: Double, sameStation: Bool, limitMs: Double }
        func ms(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
        }
        let input = Check(elapsedMs: ms(closedAt.duration(to: clock())), sameStation: sameStation, limitMs: ms(keep))
        return Rules.ask(.indoor, ["retain": input], as: Bool.self) == true
    }

    /// The view that is open, and how many were opened so far: an answer for an earlier one comes too late.
    private weak var viewer: AnyObject?
    private var openings = 0
    private let keep: Duration
    /// The app is out of sight: no sensor runs.
    private(set) var isResting = false
    /// They stand and wait: the air pressure is heard, but no step is counted.
    private(set) var isStill = false
    private var watchers: [NSObjectProtocol] = []
    private let motion = CMMotionManager(), altimeter = CMAltimeter()
    private var retained: Task<Void, Never>?
    private var signs: [(text: String, at: Double)] = []
    private var lastFix: CLLocation?
    private var lastSign = 0.0

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// `keep`: how long it goes on after the view was closed.
    init(keep: Duration = .milliseconds(StartupPolicy.indoorRetentionMs),
         clock: @escaping () -> ContinuousClock.Instant = { .now })
    {
        self.keep = min(keep, .milliseconds(StartupPolicy.indoorRetentionMs))
        self.clock = clock
        for (name, rests) in [
            (UIApplication.didEnterBackgroundNotification, true),
            (UIApplication.willEnterForegroundNotification, false)
        ] {
            watchers
                .append(NotificationCenter.default
                    .addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.rest(rests) }
                    })
        }
    }
    isolated deinit { watchers.forEach(NotificationCenter.default.removeObserver) }

    private func rest(_ on: Bool) {
        guard on != isResting else { return }
        isResting = on
        // (how long it was away, the session sees by the time of the next reading)
        if on { stopSensors() } else if let session { start(session) }
    }

    /// Some view has a station open, and whether it is this one.
    var isTaken: Bool { viewer != nil }
    func isOpen(for viewer: AnyObject) -> Bool {
        session != nil && self.viewer === viewer
    }

    /// - Parameter viewer: the one that is open; another has no say
    func still(_ on: Bool, by viewer: AnyObject) {
        if self.viewer === viewer { still(on) }
    }
    private func still(_ on: Bool) {
        guard on != isStill else { return }
        isStill = on
        guard let session, !isResting else { return }
        if on { motion.stopDeviceMotionUpdates() } else { startMotion(session, Self.queue(session)) }
    }

    /// The station's view opened; `viewer` is what shows it. Nil: it has closed again by now, or another one is open.
    /// - Parameter isStill: they wait
    func opened(_ model: Station3D.Model, day: String?, by viewer: AnyObject,
                isStill: Bool = false) async -> IndoorSession?
    {
        // (closed while the station was still being made ready: a station that is kept ends in its own time)
        guard !Task.isCancelled else { return nil }
        retained?.cancel()
        openings += 1
        self.viewer = viewer
        let opening = openings
        let day = day ?? StationRouter.today()
        if let session = current, retainedSession(sameStation: key == model.key && stationDay == day) {
            closedAt = nil
            still(isStill)
            await session.shownAgain()
            return session
        }
        stop()
        self.isStill = isStill
        let s = await Self.make(model, day: day)
        // (the signs read before, and those read while it hears them: they stay kept until it is the one that is open)
        var told = -Double.infinity
        while let x = pendingSigns(now).first(where: { $0.at > told }) {
            told = x.at
            await s.enqueueSign(x.text, at: x.at, now: now)
        }
        // (closed or another one opened meanwhile; nothing is waited for from here on, so that no sensor starts for a session that has ended)
        guard opening == openings, self.viewer === viewer, !Task.isCancelled else {
            await s.close()
            return nil
        }
        signs = []
        current = s
        key = model.key
        stationDay = day
        if let f = lastFix, -f.timestamp.timeIntervalSinceNow < IndoorSession.gpsFreshS { feed(f) }
        start(s)
        return s
    }
    @concurrent private static func make(_ m: Station3D.Model, day: String?) async -> IndoorSession {
        IndoorSession(
            m,
            day: day
        )
    }

    /// The view closed. (Where another one is open by now, or this one had closed already, nothing changes.)
    func closed(by viewer: AnyObject) {
        guard self.viewer === viewer else { return }
        self.viewer = nil
        closedAt = clock()
        retained?.cancel()
        retained = Task { [weak self, keep] in
            try? await Task.sleep(for: keep)
            if !Task.isCancelled, let self, self.viewer == nil { self.stop() }
        }
    }

    // MARK: - Readings

    func feed(_ fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0, fix.timestamp.timeIntervalSinceNow <= 0,
              lastFix.map({ fix.timestamp >= $0.timestamp }) ?? true else { return }
        lastFix = fix
        guard let session, !isResting else { return }
        let c = fix.coordinate, age = max(0, -fix.timestamp.timeIntervalSinceNow), t = now
        Task { await session.gps(
            latitude: c.latitude,
            longitude: c.longitude,
            accuracy: fix.horizontalAccuracy,
            course: fix.course,
            at: t - age,
            now: t
        ) }
    }

    /// `accuracy`: how far off the compass says it may be, in degrees; below zero while it is disturbed.
    func feed(heading: Double, accuracy: Double?) {
        guard let session, !isResting else { return }
        let t = now
        Task { await session.compass(heading, accuracy: accuracy, now: t) }
    }

    private func pendingSigns(_ now: Double) -> [(text: String, at: Double)] {
        history.pendingSigns(times: signs.map { $0.at }, now: now)?.keep.map { signs[$0] } ?? []
    }

    /// A sign the camera read; kept for the station's view for two minutes where none is open.
    func sign(_ text: String, age: Double = 0, still: Bool = false, vehicles: Bool = false) {
        guard history.cameraSign(live: !isResting, still: still, vehicles: vehicles, age: age) else { return }
        let t = now, captured = t - age
        // (the camera reads one sign many times a second: that is one sighting, not many)
        guard t - lastSign > 3 else { return }
        lastSign = t
        if let session {
            let direct = viewer != nil
            Task {
                if direct { await session.sign(text, now: t, readAt: captured) }
                else { await session.enqueueSign(text, at: captured, now: t) }
            }
        } else {
            signs.append((text, captured))
            signs = pendingSigns(t)
        }
    }

    // MARK: - Sensors

    private func start(_ s: IndoorSession) {
        guard !isResting else { return }
        let q = Self.queue(s)
        if !isStill { startMotion(s, q) }
        if CMAltimeter.isRelativeAltitudeAvailable() { altimeter.startRelativeAltitudeUpdates(
            to: q,
            withHandler: Self.onPressure(s)
        ) }
    }
    private static func queue(_ s: IndoorSession) -> OperationQueue {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.underlyingQueue = s.queue
        return q
    }
    private func startMotion(_ s: IndoorSession, _ q: OperationQueue) {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / 60
        motion.startDeviceMotionUpdates(to: q, withHandler: Self.onMotion(s))
    }
    // (made outside the main actor: they are called on the session's queue)
    nonisolated private static func onMotion(_ s: IndoorSession) -> CMDeviceMotionHandler {
        { [weak s] m, _ in
            guard let m, let s else { return }
            let g = m.gravity, a = m.userAcceleration, r = m.rotationRate, t = m.timestamp
            s.assumeIsolated {
                $0.moved(
                    t: t,
                    gravity: .init(g.x, g.y, g.z),
                    acceleration: .init(a.x, a.y, a.z),
                    rotation: .init(r.x, r.y, r.z)
                )
            }
        }
    }
    nonisolated private static func onPressure(_ s: IndoorSession) -> CMAltitudeHandler {
        { [weak s] d, _ in
            guard let d, let s else { return }
            let hPa = d.pressure.doubleValue * 10, t = d.timestamp, height = d.relativeAltitude.doubleValue
            s.assumeIsolated { $0.pressure(hPa, t: t, height: height) }
        }
    }

    private func stopSensors() {
        motion.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
    }

    private func stop() {
        retained?.cancel()
        stopSensors()
        if let current { Task { await current.close() } }
        current = nil
        closedAt = nil
        key = nil
        stationDay = nil
    }
}
