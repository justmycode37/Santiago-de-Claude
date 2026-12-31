import CoreLocation
import UIKit

/// Brings the levels of the station the map is near (docs/world-levels.md): fetches its model, makes it ready away from the main thread, says which level the traveller is on, and draws what there is
/// to read on the level that is shown. The level itself is the world's to draw (`LevelPart`); on the flat map it is a plan.
final class LevelsMapLayer: MapLayer {
    /// Where a station's levels come from. (The tests have their own.)
    struct Source {
        var scene: @Sendable (_ key: String, _ heights: WorldHeights?) async -> LevelScene? = LevelsMapLayer.make
        var model: @Sendable (_ key: String) async throws -> Station3D
            .Model = { try await Station3DLoader.shared.model($0) }
    }

    private let app: AppModel, tracking: TrackingStore, source: Source, listener: LevelListener
    private var surface: MapSurface?
    private var levels: MapLevels { app.map.levels }

    private var places: LevelPlaces?, wanted: String?, coming: (key: String, task: Task<Void, Never>)?
    /// The last ones: to and fro between two stations, or out and in again, nothing is made anew.
    private var made: [LevelScene] = [], short: (any NSObjectProtocol)?
    /// Those that could not be had, and when.
    private var missed: [String: CFTimeInterval] = [:]
    private static let again = 20.0

    init(
        app: AppModel,
        tracking: TrackingStore,
        source: Source = Source(),
        indoors: IndoorNavigator = .shared,
        access: MotionAccess = .phone
    ) {
        (self.app, self.tracking, self.source) = (app, tracking, source)
        listener = LevelListener(indoors: indoors, access: access, model: source.model)
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        levels.changed = { [weak self] in self?.show() }
        listens()
        Task { [weak self] in
            let p = await Self.places()
            self?.places = p
            self?.look()
        }
        short = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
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
            at = tracking.place
            step()
        }
    }
    func detach() {
        coming?.task.cancel()
        // (or the phone's sensors would run on for a map that is gone)
        listener.listen(at: nil, day: nil)
        short.map(NotificationCenter.default.removeObserver)
        levels.changed = {}
        levels.leave()
        if let surface { cover(on: surface) }
        surface = nil
    }

    @concurrent private nonisolated static func places() async -> LevelPlaces? {
        StationFile.bundled().map { LevelPlaces($0) { StationLevels.key(uic: $0) } }
    }

    // MARK: Which station

    func cameraSettled(_ viewport: MapViewport) {
        look()
    }
    /// (on a pinch into a station it is asked for before the map rests)
    func cameraMoved(_ camera: MapCameraFrame) {
        let now = LevelGuide.Near(zoom: camera.zoom, standing: levels.station == nil ? nil : 0).answer
        if now.asks != (wanted != nil) || levels.station != nil && !now.stays { look() }
        if levels.level != nil, (camera.pitch <= WorldFrame.flat) != isPlan, let surface { draw(on: surface) }
    }
    /// (how high it stands may not have been known before)
    func heightsChanged() {
        if levels.scene == nil, wanted != nil { look() }
    }

    private func look() {
        guard let surface, let places else { return }
        let c = surface.camera, found = places.key(at: c.center),
            other = found == levels.scene?.key ? nil : made.first { $0.key == found },
            now = LevelGuide.Near(
                zoom: c.zoom,
                standing: levels.scene?.away(c.center),
                other: other?.away(c.center)
            ).answer
        wanted = now.asks ? found : nil
        guard let key = wanted, key != levels.scene?.key else {
            if !now.stays { leave() }
            return
        }
        if let other, now.comes { come(other); return }
        if !now.stays { leave() }
        guard other == nil, coming?.key != key,
              missed[key].map({ CACurrentMediaTime() - $0 > Self.again }) ?? true else { return }
        // (one that was on its way is no longer looked at)
        coming?.task.cancel()
        coming = (key, Task { [weak self, make = source.scene, heights = surface.host.world?.heights] in
            let s = await make(key, heights)
            guard let self, !Task.isCancelled else { return }
            coming = nil
            if let s { made = [s] + made.prefix(1) } else { missed[key] = CACurrentMediaTime() }
            // (the map may have come to another station meanwhile, and lie still there)
            look()
        })
    }

    /// Memory is short: only the station that is there stays.
    private func forget() {
        made.removeAll { $0.key != levels.scene?.key }
    }

    /// The model from the phone or the web app, and all that is drawn of it.
    @concurrent nonisolated static func make(_ key: String, _ heights: WorldHeights?) async -> LevelScene? {
        guard let (m, s) = try? await Station3DLoader.shared.station(key), !Task.isCancelled else { return nil }
        return LevelScene(m, s, stations: .bundled(), land: { heights?($0) })
    }

    private func come(_ s: LevelScene) {
        // (what the sensors said was of the last one)
        listener.listen(at: nil, day: nil)
        levels.come(s)
        read()
    }
    private func leave() {
        levels.leave()
        listener.listen(at: nil, day: nil)
    }

    // MARK: Where the traveller is

    private var here: LevelStep?, at: StepPlace?

    /// Another journey, step or station.
    private func read() {
        // (all of it is asked for each time, or its news would not come)
        let followed = tracking.trip, at = tracking.currentStep, chosen = app.journeys.timeline,
            part = app.journeys.focusedPart, isAboard = tracking.isAboard,
            scene = levels.station == nil ? nil : levels.scene
        if let scene, let t = followed, let at {
            here = LevelStep(at, of: t, in: scene, isFollowed: true, isAboard: isAboard)
            here?.before = (tracking.follower?.walkedKm(at) ?? 0) * 1000
        } else if let scene, let t = chosen, let part, let i = JourneyStations.step(ofPart: part, in: t) {
            here = LevelStep(i, of: t, in: scene, isFollowed: false)
        } else { here = nil }
        step()
    }

    private func step() {
        guard let s = levels.scene else { return }
        // (where they are on the station's own ways, if that is known, else what the sensors alone are sure of)
        let matched = here?.isFollowed == true ? tracking.stationLevel : nil
        levels.go(
            here?.play(at: at),
            indoor: matched ?? listener.level,
            isMatched: matched != nil,
            now: CACurrentMediaTime()
        )
        listener.listen(at: levels.here == nil ? nil : s.key, day: here?.day)
    }

    private func listens() {
        listener.asks.isSeen = { [weak self] in self?.app.map.isSeen == true }
        listener.asks.start = { [weak self] in self?.start() }
        listener.asks.reading = { [weak self] in
            guard let l = self?.app.location else { return .init() }
            return .init(fix: l.location, heading: l.heading, accuracy: l.headingAccuracy)
        }
        listener.heard = { [weak self] in self?.step() }
    }
    /// The walk or wait the sensors begin with: from where they got off, if that is known soon enough.
    private func start() -> LevelStep.Start? {
        guard let here, var start = here.start(at: at) else { return nil }
        guard let (i, off) = tracking.follower?.gotOff, i + 1 == here.step, let place = off.place else { return start }
        // (noticed late they have walked on since; once begun there it stays that walk)
        if offAt != off.t, tracking.now - off.t > Self.fresh { return start }
        offAt = off.t
        start.gotOff(at: place, within: off.sigma)
        return start
    }
    private var offAt: Double?
    /// So long after getting off they are still about where the vehicle let them out, s.
    private static let fresh = 15.0

    // MARK: What is seen

    private func show() {
        guard let surface else { return }
        surface.host.world?.look(into: levels.scene, floor: levels.floor)
        surface.host.levelChanged()
        draw(on: surface)
        if let s = levels.station, let f = s.floor(levels.level), !levels.isByHand, f.id != spoken {
            UIAccessibility.post(
                notification: .announcement,
                argument: SignedNumber.spoken(String(localized: "Level \(f.tag), \(f.name)"))
            )
        }
        spoken = levels.level
    }
    private var spoken: Double?

    func themeChanged(_ theme: MapTheme) {
        if let surface { draw(on: surface) }
    }

    /// Squares of the open land, in which the map writes no names: it gives way to what is above.
    private struct Cover: Encodable { var at: [[Double]], side: Double }
    private var covered = ""
    private func cover(on surface: MapSurface) {
        let scene = levels.scene, floor = levels.floor, key = floor.flatMap { f in scene.map { "\($0.key)/\(f)" } } ?? ""
        guard key != covered else { return }
        covered = key
        var out = Cover(at: [], side: 24)
        if let scene, let floor { out.at = scene.mesh.floors[floor].cover.map { scene.frame.place($0).pair } }
        surface.engine.transit("cover", out)
    }

    private func draw(on surface: MapSurface) {
        cover(on: surface)
        guard let s = levels.scene,
              let floor = levels.floor else { surface.setMarkers([]); surface.setShapes([]); return }
        let f = s.mesh.floors[floor], up = s.sea + f.z
        // (a board that says "41/42" says 41 and 42)
        let said = boards.union(boards.flatMap { $0.split(separator: "/").map(String.init) })
        var out: [MapMarker] = []
        for (n, sign) in s.signs.enumerated()
            where sign
            .floor == floor && !((sign.kind == .platform || sign.kind == .island) && said.contains(sign.text))
        {
            var m = MapMarker(id: "level\(n)", coordinate: sign.place, icon: .nothing)
            m.height = up + 0.3
            m.band = .places
            m.zooms = sign.zooms
            func says(
                _ size: CGFloat,
                _ weight: UIFont.Weight,
                importance: Double,
                sides: [MapNameStyle.Side] = [.below, .above]
            ) {
                m.name = sign.text
                m
                    .nameStyle = MapNameStyle(size: size, weight: weight, maxWidth: 150, lines: 2,
                                              sides: sides) // ("Zwischengeschoss" is one word)
                m.importance = importance
            }
            switch sign.kind {
            case .platform, .island:
                m.icon = .edge(sign.text, radius: 10)
                m.order = 0.9
                m.rank = .stop
            case .sector: says(11, .medium, importance: 4)
            case .passage: says(13, .semibold, importance: 0)
            case .exit, .up:
                m.icon = .place(symbol: sign.kind == .up ? "arrow.up" : "door.left.hand.open", size: 18)
                m.order = 0.6
                says(12, .semibold, importance: 1, sides: [.right, .left, .below, .above])
            case .shop: says(11, .medium, importance: 3)
            case .toilets, .lockers, .info, .meeting, .tickets:
                m.icon = .place(symbol: Self.symbol(sign.kind), size: 18)
                m.order = 0.3
            }
            m.spoken = sign.kind == .platform || sign
                .kind == .island ? String(localized: "Platform \(sign.text)") : sign.text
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

    /// A platform's sign opens its departures, as it does on the map from above.
    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        guard let s = levels.scene, let n = Int(id.dropFirst("level".count)), s.signs.indices.contains(n),
              let uic = s.signs[n].stop.flatMap(Int.init),
              let stop = (app.stops as? StopStore)?.pack?.stop(uic: uic) else { return }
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
