import CoreLocation
import UIKit

/// Brings the levels of the station the map is near (docs/world-levels.md): fetches its model, makes it ready away from the main thread, says which level the traveller is on, and draws what there is
/// to read on the level that is shown. The level itself is the world's to draw (`LevelPart`); on the flat map it is a plan.
final class LevelsMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore
    private var surface: MapSurface?
    private var levels: MapLevels { app.map.levels }

    /// From this zoom on the station is asked for, and from this one its levels can be chosen; a little further away they still can.
    static let asks = 15.5, comes = 16.0, goes = 15.7
    /// Metres the middle of the map may be beside the station's places, to come to it and to stay with it.
    static let near = 30.0, far = 120.0

    private var places: LevelPlaces?, wanted: String?, coming: Task<Void, Never>?
    /// The last ones: to and fro between two stations, or out and in again, nothing is made anew.
    private var made: [LevelScene] = [], short: (any NSObjectProtocol)?
    /// Those that could not be had, and when.
    private var missed: [String: CFTimeInterval] = [:]
    private static let again = 20.0

    init(app: AppModel, tracking: TrackingStore) { (self.app, self.tracking) = (app, tracking) }

    func attach(to surface: MapSurface) {
        self.surface = surface
        levels.changed = { [weak self] in self?.show() }
        Task { [weak self] in
            let p = await Self.places()
            self?.places = p
            self?.look()
        }
        short = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.forget() }
        }
        surface.observe { [weak self] in self?.read() }
        surface.observe { [weak self] in
            guard let self, case let now = levels.boards, now != boards else { return }
            boards = now
            if levels.level != nil { draw(on: surface) }
        }
        surface.observe { [weak self] in // (by itself: it goes on every second)
            guard let self else { return }
            kmIn = tracking.place
            step()
        }
    }
    func detach() {
        coming?.cancel()
        listens?.cancel()
        short.map(NotificationCenter.default.removeObserver)
        levels.changed = {}
        levels.leave()
        surface = nil
    }

    @concurrent private nonisolated static func places() async -> LevelPlaces? {
        StationFile.bundled().map { LevelPlaces($0) { StationLevels.key(uic: $0) } }
    }

    // MARK: Which station

    func cameraSettled(_ viewport: MapViewport) { look() }
    /// (on a pinch into a station it is asked for before the map rests)
    func cameraMoved(_ camera: MapCameraFrame) {
        if (camera.zoom >= Self.asks) != (wanted != nil) || levels.station != nil && camera.zoom < Self.goes { look() }
        if levels.level != nil, (camera.pitch <= WorldFrame.flat) != isPlan, let surface { draw(on: surface) }
    }
    /// (how high it stands may not have been known before)
    func heightsChanged() { if levels.scene == nil, wanted != nil { look() } }

    private func look() {
        guard let surface, let places else { return }
        let c = surface.camera, key = c.zoom >= Self.asks ? places.key(at: c.center) : nil
        wanted = key
        if let s = levels.scene {
            if c.zoom < Self.goes || !Self.isAt(s, c.center, Self.far) { leave() } else if key == s.key || Self.isAt(s, c.center, Self.near) { return }
        }
        guard let key, coming == nil, missed[key].map({ CACurrentMediaTime() - $0 > Self.again }) ?? true else { return }
        if let s = made.first(where: { $0.key == key }) { if c.zoom >= Self.comes, Self.isAt(s, c.center, Self.near) { come(s) }; return }
        coming = Task { [weak self, heights = surface.host.world?.heights] in
            let s = await Self.make(key, heights)
            guard let self, !Task.isCancelled else { return }
            coming = nil
            guard let s else { missed[key] = CACurrentMediaTime(); return }
            made = [s] + made.prefix(1)
            look()
        }
    }

    /// Memory is short: only the station that is there stays.
    private func forget() { made.removeAll { $0.key != levels.scene?.key } }

    /// The model from the phone or the web app, and all that is drawn of it.
    @concurrent private nonisolated static func make(_ key: String, _ heights: WorldHeights?) async -> LevelScene? {
        async let model = Station3DLoader.shared.model(key), solid = Station3DLoader.shared.solid(key)
        guard let m = try? await model, let s = try? await solid else { return nil }
        return LevelScene(m, s, stations: .bundled(), land: { heights?($0) })
    }

    static func isAt(_ s: LevelScene, _ c: CLLocationCoordinate2D, _ room: Double) -> Bool {
        guard let f = s.mesh.floors.first?.field else { return false }
        let p = s.frame.metres(c), low = f.corner - room, high = f.corner + f.size + room
        return p.x > low.x && p.y > low.y && p.x < high.x && p.y < high.y
    }

    private func come(_ s: LevelScene) {
        levels.come(s)
        read()
    }
    private func leave() {
        levels.leave()
        hears(nil)
    }

    // MARK: Where the traveller is

    /// What the journey does at this station: the step, its walk by levels, and from where to where of it is here, metres.
    private struct Here {
        var step: Int, way: LevelWay? = nil, span: ClosedRange<Double>? = nil, level: Double? = nil, isFollowed: Bool, day: String?
        /// The walk's line, and how much of the step they had gone before it began where they left another way, metres.
        var line: [CLLocationCoordinate2D] = [], before = 0.0
    }
    private var here: Here?, kmIn: StepPlace?, indoor: Double?
    private var listens: Task<Void, Never>?

    /// Another journey, step or station.
    private func read() {
        // (all of it is asked for each time, or its news would not come)
        let followed = tracking.trip, at = tracking.currentStep, chosen = app.journeys.timeline, part = app.journeys.focusedPart, isAboard = tracking.isAboard, key = levels.station?.key
        guard let key, let s = levels.scene else { here = nil; return }
        if let t = followed, let at { 
            here = Self.here(at, t, s, key, isFollowed: true, isAboard: isAboard)
            here?.before = (tracking.follower?.walkedKm(at) ?? 0) * 1000
        } else if let t = chosen, let part, let i = JourneyStations.step(ofPart: part, in: t) {
            here = Self.here(i, t, s, key, isFollowed: false, isAboard: false)
        } else { here = nil }
        step()
    }

    private static func here(_ i: Int, _ t: JourneyTimeline, _ s: LevelScene, _ key: String, isFollowed: Bool, isAboard: Bool) -> Here? {
        guard t.steps.indices.contains(i) else { return nil }
        let st = t.steps[i], day = st.t0.map { SwissTime.date(Date(timeIntervalSince1970: $0)) }
        if st.isFoot {
            guard let p = st.parts, let span = span(of: p.coordinates, in: s) else { return nil }
            let own = p.coordinates.indices.map { n in (p.levels.indices.contains(n) ? p.levels[n] : nil).map { s.level(numbered: $0, at: p.coordinates[n]) } }
            return Here(step: i, way: LevelWay(p.coordinates, levels: own), span: span, isFollowed: isFollowed, day: day, line: p.coordinates)
        }
        // (on the platform, before it comes; on the train there is nothing to look at but the way)
        guard st.kind == .ride, !isAboard, let n = st.ride, let c = Optional(t.rides[n].from), StationLevels.key(uic: c.uic) == key,
              let l = s.platform(c.quay.label) else { return nil }
        return Here(step: i, level: l, isFollowed: isFollowed, day: day)
    }

    /// From where to where a walk is in the station.
    private static func span(of line: [CLLocationCoordinate2D], in s: LevelScene) -> ClosedRange<Double>? {
        var m = 0.0, span: ClosedRange<Double>?
        for i in line.indices {
            if i > 0 { m += OutsideModel.distanceM(line[i - 1], line[i]) }
            if s.holds(line[i]) { span = (span?.lowerBound ?? m)...m }
        }
        return span
    }

    /// Metres before the station from which it is the walk's, and after it until which it still is.
    private static let before = 25.0, after = 12.0

    private func step() {
        guard levels.scene != nil else { return }
        var play: LevelGuide.Play?
        if let h = here {
            if !h.isFollowed { play = .init(step: -1 - h.step, way: h.way) } else if let way = h.way, let span = h.span {
                let m = metres(h)
                if m > span.lowerBound - Self.before, m < span.upperBound + Self.after || span.upperBound - span.lowerBound < 1 { play = .init(step: h.step, way: way, metres: m) }
            } else { play = .init(step: h.step, level: h.level) }
        }
        hears(play == nil || here?.isFollowed != true ? nil : levels.station?.key)
        levels.go(play, indoor: indoor, now: CACurrentMediaTime())
    }

    /// How far along its walk they are.
    private func metres(_ h: Here) -> Double { max(0, (kmIn.flatMap { $0.i == h.step ? $0.kmIn * 1000 : nil } ?? 0) - h.before) }

    /// The phone's own sensors, while a followed walk is in the station and somebody looks at the map: which level they are sure of, twice a second.
    private func hears(_ key: String?) {
        // (a plan has no ways the sensors could follow)
        let key = key.flatMap { StationLayout.isKey($0) ? nil : $0 }
        guard key != heard else { return }
        heard = key
        listens?.cancel()
        (listens, indoor) = (nil, nil)
        guard let key else { IndoorNavigator.shared.closed(by: self); return }
        listens = Task { [weak self, day = here?.day] in
            guard let model = try? await Station3DLoader.shared.model(key), let me = self, let session = await IndoorNavigator.shared.opened(model, day: day, by: me) else { return }
            var fed: (fix: Date?, heading: Double?) = (nil, nil)
            while !Task.isCancelled {
                guard let self else { return }
                let l = app.location
                if let fix = l.location, fix.timestamp != fed.fix, -fix.timestamp.timeIntervalSinceNow < 60 { fed.fix = fix.timestamp; IndoorNavigator.shared.feed(fix) }
                if let h = l.heading, h != fed.heading { fed.heading = h; IndoorNavigator.shared.feed(heading: h, accuracy: l.headingAccuracy) }
                if app.map.isSeen, !IndoorNavigator.shared.isResting {
                    if let h = here, h.isFollowed, let way = h.way, h.line.count > 1 {
                        let m = metres(h), at = LiveGeo.pointAt(h.line, LiveGeo.cumKm(h.line), km: m / 1000)
                        await session.start(level: way.level(at: m), at: model.toLocal(at), key: "walk \(h.step)")
                    }
                    indoor = await session.level(now: ProcessInfo.processInfo.systemUptime, over: Self.sure)
                    step()
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    private var heard: String?
    /// How sure the sensors have to be of a level to be asked at all.
    private static let sure = 0.75

    // MARK: What is seen

    private func show() {
        guard let surface else { return }
        surface.host.world?.look(into: levels.scene, floor: levels.floor)
        surface.host.levelChanged()
        draw(on: surface)
        if let s = levels.station, let f = s.floor(levels.level), !levels.isByHand, f.id != spoken {
            UIAccessibility.post(notification: .announcement, argument: SignedNumber.spoken(String(localized: "Level \(f.tag), \(f.name)")))
        }
        spoken = levels.level
    }
    private var spoken: Double?

    func themeChanged(_ theme: MapTheme) { if let surface { draw(on: surface) } }

    private func draw(on surface: MapSurface) {
        guard let s = levels.scene, let floor = levels.floor else { surface.setMarkers([]); surface.setShapes([]); return }
        let f = s.mesh.floors[floor], up = s.sea + f.z
        // (an island has one sign from afar, and one at each edge from near)
        let paired = Set(s.signs.lazy.filter { $0.floor == floor && $0.kind == .island }.flatMap { $0.text.split(separator: "/").map(String.init) })
        // (a board that says "41/42" says 41 and 42)
        let said = boards.union(boards.flatMap { $0.split(separator: "/").map(String.init) })
        var out: [MapMarker] = []
        for (n, sign) in s.signs.enumerated() where sign.floor == floor && !((sign.kind == .platform || sign.kind == .island) && said.contains(sign.text)) {
            var m = MapMarker(id: "level\(n)", coordinate: sign.place, icon: .nothing)
            m.height = up + 0.3
            m.band = .places
            func says(_ size: CGFloat, _ weight: UIFont.Weight, importance: Double, from zoom: Double, sides: [MapNameStyle.Side] = [.below, .above]) {
                m.name = sign.text
                m.nameStyle = MapNameStyle(size: size, weight: weight, maxWidth: 150, lines: 2, sides: sides) // ("Zwischengeschoss" is one word)
                m.importance = importance
                m.zooms = ZoomSpan(from: zoom)
            }
            switch sign.kind {
            case .platform, .island:
                m.icon = .edge(sign.text, radius: 10)
                m.order = 0.9
                m.zooms = sign.kind == .island ? ZoomSpan(from: 16.2, to: Self.edges) : ZoomSpan(from: paired.contains(sign.text) ? Self.edges : 16.2)
                m.rank = .stop
            case .sector: says(11, .medium, importance: 4, from: 17.8)
            case .passage: says(13, .semibold, importance: 0, from: 16.2)
            case .exit, .up:
                m.icon = .place(symbol: sign.kind == .up ? "arrow.up" : "door.left.hand.open", size: 18)
                m.order = 0.6
                says(12, .semibold, importance: 1, from: 16.8, sides: [.right, .left, .below, .above])
            case .shop: says(11, .medium, importance: 3, from: 17.6)
            case .toilets, .lockers, .info, .meeting, .tickets:
                m.icon = .place(symbol: Self.symbol(sign.kind), size: 18)
                m.zooms = ZoomSpan(from: sign.kind == .tickets ? 18.6 : 17.4)
                m.order = 0.3
            }
            m.spoken = sign.kind == .platform || sign.kind == .island ? String(localized: "Platform \(sign.text)") : sign.text
            out.append(m)
        }
        surface.setMarkers(out)
        // (tilted, the world draws the level itself)
        isPlan = surface.camera.pitch <= WorldFrame.flat || surface.host.world == nil
        surface.setShapes(isPlan ? LevelPlan.shapes(s, floor: floor) : [])
    }

    private var isPlan = false
    /// The journey's boards here: what they say is not said again.
    private var boards: Set<String> = []
    /// From this zoom on each side of an island has its own number.
    private static let edges = 18.0

    /// A platform's sign opens its departures, as it does on the map from above.
    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        guard let s = levels.scene, let n = Int(id.dropFirst("level".count)), s.signs.indices.contains(n), let uic = s.signs[n].stop.flatMap(Int.init),
              let stop = (app.stops as? StopStore)?.index?.pack.stop(uic: uic) else { return }
        let ref = s.signs[n].kind == .platform ? s.signs[n].text : nil
        if case .departures? = app.path.last { app.path.removeLast() }
        app.open(.departures(stop.place(edge: ref.flatMap { r in stop.edges.first { $0.ref == r } })))
    }

    private static func symbol(_ k: LevelSign.Kind) -> String {
        switch k {
        case .toilets: "toilet"
        case .lockers: "suitcase.rolling"
        case .info: "info"
        case .meeting: "person.2"
        default: "ticket"
        }
    }
}
