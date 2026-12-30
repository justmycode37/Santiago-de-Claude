import CoreLocation
import Foundation

/// Where you are inside one station (station3d.ts `INDOORNAV`): the filter fed with GPS, the compass, steps, air
/// pressure and signs, and what of it is shown. Every time is in seconds since the phone started (`ProcessInfo.systemUptime`),
/// as the motion sensors stamp their readings. The sensors' readings come on `queue`, which is the actor's own.
actor IndoorSession {
    nonisolated let queue = DispatchSerialQueue(label: "app.omniroute.santiago.indoor", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    typealias Fix = StationFollower.Fix
    struct GPS: Sendable { var xy: Station3D.XY; var accuracy: Double; var course: Double?; var at: Double }

    static let farM = 300.0, gpsFreshS = 60.0, longGapS = 3.0, worstCompass = 60.0

    private let model: Station3D.Model
    private let graph: IndoorModel
    private let filter: IndoorFilter
    private let signs: SignLocator
    private var motion = IndoorMotion()
    private var gps: GPS?
    /// Something has told where you are: a fresh fix, a sign, yourself. Before that nothing is shown.
    private(set) var live = false
    /// You are far from the station: your position is shown as the phone has it.
    private(set) var away = false
    private var closed = false
    private var fromKey: String?
    /// A sign or they themselves have said where they are.
    private var isTold = false
    /// They were somewhere known when it began: at a platform, on a walk, or as they or a sign said. The air pressure tells only how far up or down one is from there.
    private var isPlaced = false
    private let history = Sight()
    private var seenSigns: [String: Double] = [:]
    private var pendingSigns: [(text: String, at: Double)] = []
    private var farAt: Double?
    private var changed = false, tickedAt = 0.0, heardAt: Double?, movedAt: Double?

    init(
        _ model: Station3D.Model,
        day: String? = nil,
        options: IndoorFilter.Options = .init()
    ) {
        self.model = model
        graph = IndoorModel(model, day: day)
        filter = IndoorFilter(graph, options)
        signs = SignLocator(graph)
        // (no floors, nothing to be on: the position as the phone has it)
        away = graph.levels.isEmpty
    }

    /// A retained station keeps its session until navigation actually ends.
    func close() {
        closed = true
        filter.close()
        pendingSigns.removeAll()
        seenSigns.removeAll()
        gps = nil
        live = false
        changed = false
    }

    // MARK: - What the sensors say

    func gps(latitude: Double, longitude: Double, accuracy: Double, course: Double?, at taken: Double, now: Double) {
        guard !closed, taken <= now, gps.map({ taken >= $0.at }) ?? true else { return }
        heard(now)
        let xy = model.toLocal(.init(latitude: latitude, longitude: longitude)), acc = accuracy > 0 ? accuracy : 30
        gps = GPS(xy: xy, accuracy: acc, course: course.flatMap { $0 >= 0 ? $0 : nil }, at: taken)
        changed = true
        let outside = graph.outside(xy)
        away = graph.levels.isEmpty || outside - max(0, accuracy) > Self.farM
        if !away {
            filter.gps(t: now, x: xy.x, y: xy.y, accuracy: acc)
            if now - taken < Self.gpsFreshS { live = true }
        }
        admitSigns(fix: .init(at: taken, accuracy: accuracy, outside: outside), now: now)
    }

    func compass(_ deg: Double, accuracy: Double?, now: Double) {
        // (disturbed, or wrong by so much that it says nothing)
        if let accuracy, accuracy < 0 || accuracy > Self.worstCompass { return }
        motion.compass(deg, accuracy: accuracy, t: now)
    }

    func moved(t: Double, gravity: SIMD3<Double>, acceleration: SIMD3<Double>, rotation: SIMD3<Double>) {
        guard let dt = IndoorMotion.interval(since: movedAt, t) else { return }
        movedAt = t
        heard(t)
        if let s = motion.motion(t: t, dt: dt, gravity: gravity, acceleration: acceleration, rotation: rotation) {
            steps += 1
            filter.step(t: t, length: s.length, heading: s.heading, headingSigma: s.sigma)
            changed = true
        }
    }

    private var altitude: (height: Double, at: Double)?
    private var steps = 0

    func reading(for key: String, now: Double) -> StationProgress.Reading? {
        // (placed by the journey is enough: below ground no fix may come for minutes)
        guard key == model.key, !away, isPlaced, let e = filter.last else { return nil }
        return .init(
            estimate: e,
            height: altitude.flatMap { now - $0.at < 3 ? $0.height : nil },
            steps: steps,
            hasPressure: filter.knowsHeight,
            guesses: filter.guesses,
            counts: movedAt.map { now - $0 < 3 } ?? false,
            heightAt: altitude?.at
        )
    }

    func pressure(_ hPa: Double, t: Double, height: Double? = nil) {
        if let height, height.isFinite { altitude = (height, t) }
        heard(t)
        guard let p = motion.pressure(hPa) else { return }
        filter.pressure(t: t, hPa: p)
        changed = true
    }

    /// Before this station opened the camera could have been anywhere. Wait for a suitable fix.
    func enqueueSign(_ text: String, at: Double, now: Double) {
        pendingSigns.append((text, at))
        admitSigns(fix: nil, now: now)
    }

    private func admitSigns(fix: Sight.SignFix?, now: Double) {
        guard let answer = history.pendingSigns(times: pendingSigns.map { $0.at }, now: now, fix: fix, far: farAt)
        else { pendingSigns = []; return }
        farAt = answer.far
        let held = pendingSigns
        pendingSigns = answer.keep.map { held[$0] }
        for i in answer.take {
            let entry = held[i]
            sign(entry.text, now: now, readAt: entry.at, weight: answer.weight)
        }
    }

    /// A sign read by the camera. Nil: the same one as a moment ago.
    @discardableResult
    func sign(_ text: String, now: Double, readAt: Double? = nil, weight: Double? = nil) -> SignLocator.Match? {
        guard let m = signs.match(text),
              !history.repeatSign(m.reading.text, at: readAt ?? now, now: now, seen: &seenSigns) else { return nil }
        if graph.levels.isEmpty { return m }
        if !m.observations.isEmpty, !closed {
            if let weight {
                for o in m.observations { filter.landmark(t: now, o.candidates, strength: o.strength * weight) }
            } else {
                SignLocator.apply(m, to: filter, t: now)
                guard filter.initialised else { return m }
                live = true; isTold = true; isPlaced = true
            }
            changed = true
        }
        return m
    }

    /// They are on these stairs, or in this lift: a height between two floors is no other place.
    func climbs(at p: Station3D.XY, now: Double) {
        guard isPlaced, !away, !graph.levels.isEmpty else { return }
        filter.landmark(t: now, [.init(x: p.x, y: p.y, sigma: 4)], strength: 0.7)
        changed = true
    }

    /// You say which level you are on; `near`: where you were taken to be until then, which is wrong by the level and not by far else.
    func here(level: Double, near c: CLLocationCoordinate2D?) {
        here(level: level, xy: c.map(model.toLocal), within: 50)
    }
    /// You say where you are.
    func here(level: Double, xy: Station3D.XY? = nil, within: Double = 15) {
        guard !closed, !graph.levels.isEmpty else { return }
        guard filter.prior(
            li: graph.index(ofLevel: level) ?? graph.floor(of: level),
            x: xy?.x,
            y: xy?.y,
            r: xy == nil ? 60 : within
        ) != nil else { return }
        live = true; changed = true; isTold = true; isPlaced = true
    }

    /// A walk that starts at a platform: that is where you are, unless it is already sure that you are somewhere else.
    func start(of route: StationRouter.Route?) {
        guard let stop = route?.fromStop, let p = route?.points.first else { return }
        begin("\(stop.uic):\(stop.ref)", level: p.level, x: p.x, y: p.y)
    }
    /// A walk that is followed, as far along it as they are when the station is first heard, or the platform they wait at; `key`: which of them.
    /// - Parameter within: to so many metres the place is known; nil: only which platform it is
    func start(level: Double, at p: Station3D.XY, within: Double? = nil, key: String) {
        begin(
            key,
            level: level,
            x: p.x,
            y: p.y,
            within: within,
            unless: isTold || isPlaced && filter.knowsHeight
        )
    }

    /// From where they sat to the door and a few steps on (m).
    private static let offM = 15.0
    /// - Parameter isSure: it may be sure already that they are somewhere else (by GPS alone it is of the street, wherever they are)
    private func begin(
        _ key: String,
        level: Double,
        x: Double,
        y: Double,
        within: Double? = nil,
        unless isSure: Bool = true
    ) {
        if closed || away || graph.levels.isEmpty || key == fromKey { return }
        let li = graph.floor(of: level)
        if isSure, let e = filter.last, e.confident, e.li != li || hypot(e.x - x, e.y - y) > 80 {
            (fromKey, isPlaced) = (key, true)
            return
        }
        if let within {
            filter.prior(li: li, x: x, y: y, r: max(Self.offM, 2 * within))
        } else {
            // (who got off a train may be anywhere along it)
            filter.prior(on: graph.platform(x, y, li: li), li: li, x: x, y: y, r: 60)
        }
        guard filter.initialised else { return }
        (fromKey, isPlaced, changed) = (key, true, true)
    }

    /// The clock goes on; where it stood still (the app was away), you may have walked on.
    private func heard(_ t: Double) {
        if let last = heardAt, t - last > Self.longGapS { filter.gap(t: t, t - last); changed = true; tickedAt = t }
        heardAt = max(heardAt ?? t, t)
        if t - tickedAt >= 1 { tickedAt = t; if filter.tick(t) != nil { changed = true } }
    }

    // MARK: - What is shown

    /// Where to draw you, if that has changed since it was last asked.
    func news(now: Double) -> Fix? {
        heard(now)
        guard !closed, changed else { return nil }
        changed = false
        if let gps, away || (!filter.available && now - gps.at < Self.gpsFreshS) {
            return Fix(xy: gps.xy, accuracy: gps.accuracy, heading: gps.course)
        }
        guard live, let e = filter.last else { return nil }
        return Fix(
            xy: .init(e.x, e.y),
            level: e.levelProb > 0.6 ? e.level : nil,
            sure: e.confident,
            levelProb: e.levelProb,
            levelProbs: e.levelProbs,
            accuracy: max(3, e.sigma * (e.confident ? 1.5 : 2.5)),
            heading: motion.heading ?? gps?.course
        )
    }
    /// The level they are on by the phone's own sensors, surer than `p`. Only the air pressure tells one from another, and only from a level that was known: GPS alone takes everybody in a station for on the
    /// street, and is surer of it with every fix.
    func level(now: Double, over p: Double) -> Double? {
        heard(now)
        guard isPlaced, !away, filter.knowsHeight, let e = filter.last, e.levelProb > p else { return nil }
        return e.level
    }
    /// It is asked anew: the view was opened again.
    func shownAgain() {
        changed = true
    }
    var estimate: IndoorEstimate? { filter.last }
}
