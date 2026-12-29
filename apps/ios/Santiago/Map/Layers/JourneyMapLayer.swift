import CoreLocation
import SwiftUI

/// The chosen journey on the map (apps/web/src/app/journey-map.ts): rides along their rails and roads in the colour the line is
/// known by, walks as dots, their stops, the platform where each ride is boarded, a pin at the end. It is drawn while the sheet
/// shows the journeys, a journey or its tracking; the step the traveller looks at keeps its colour and the others fade, and
/// so does what lies behind them on the way.
final class JourneyMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore, search: SearchStore?
    private var surface: MapSurface?
    private var drawing = JourneyMapDrawing()
    private var parts: JourneyMapParts? { drawing.parts }
    /// What is drawn is the journey they are on.
    private var isFollowed = false
    /// The rides' tunnels, by their line's id, and the journey they are of.
    private var tunnels: [String: [ClosedRange<Double>]] = [:], tunnelled = "", looks = 0, journeyID = ""
    /// How long a ride's line is waited for at most until it is known which tracks it goes on. The survey is read in a tenth of a second; an unoptimised build takes some four.
    private var patience: Task<Void, Never>?
    private static let waits = Duration.seconds(6)
    /// Where the traveller is on the lines in each frame.
    private let lead = JourneyLead()
    /// The world in 3D draws the journey.
    private var is3D: Bool { surface?.host.world != nil }
    private var focus: Int?
    private var endName = ""
    /// The stops on the way that were asked for, and the trip of the friend who is joined.
    private var vias: [(i: Int, place: JourneyEnd)] = []
    private var friend: [[CLLocationCoordinate2D]] = []
    /// What the map's model has been told (read there, this layer would draw again for its own news).
    private var isShowing = false
    /// A pin that was let go at another place, and those that can be.
    private var moved: MovedPin?, movable: Set<TripEnd> = []
    /// You are where it starts: your dot is there, and no pin.
    private var isAtStart = false
    /// The level of a station that is shown; nil: none is.
    private var level: Double?
    /// The lines through it, by their ids.
    private var stretches: [String: (points: Int, on: LevelStretches)] = [:], stretched: (key: String?, level: Double?)
    /// What there is from near by stays as a tilted map comes to lie on the land.
    private var steady = StopIndex.Steady()

    /// - Parameter search: sets the trip's places as its pins are moved; without it they stay where they are
    init(app: AppModel, tracking: TrackingStore, search: SearchStore? = nil) {
        self.app = app
        self.tracking = tracking
        self.search = search
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        lead.dot = { [weak self] in self?.surface?.dot }
        lead.isCalm = { UIAccessibility.isReduceMotionEnabled }
        surface.observe { [weak self] in self?.read() }
        surface.observe { [weak self] in // (by itself as well: they go on every second, the journey stays)
            guard let self, advance() else { return }
            drawMarkers()
        }
        surface.observe { [weak self] in // (by itself: another level of the station)
            guard let self else { return }
            level = app.map.levels.level
            if parts != nil { drawLines(); drawMarkers() }
        }
        surface.observe { [weak self] in // (read by itself: a new position draws nothing again)
            guard let self, let here = app.location.location?.coordinate else { return }
            position = here
            if atStart != isAtStart { drawMarkers() }
        }
    }

    func detach() {
        surface = nil
        steady.clear()
    }
    func cameraSettled(_ viewport: MapViewport) {
        _ = advance() // (from nearer, less of the way can be seen)
        findTunnels()
        drawMarkers()
    }

    /// The chosen journey while the sheet shows journeys; the followed one over its own screen, and whatever else the sheet shows.
    private var shown: Journey? {
        let selected = app.journeys.selected, path = app.mapPath
        if let followed = tracking.trip?.journey,
           Self.showsFollowed(path, hasSelected: selected != nil) { return followed }
        return path.contains { route in if case .tracking = route { true } else { route.isTrip } } ? selected : nil
    }

    /// While a trip is followed its line stays on the map, whatever else is open but journeys of the planner's.
    nonisolated static func showsFollowed(_ path: [SheetRoute], hasSelected: Bool) -> Bool {
        let top = path.last { route in if case .tracking = route { true } else { route.isTrip } }
        return top?.isTrip != true || !hasSelected
    }

    private var position: CLLocationCoordinate2D?
    private var atStart: Bool { parts?.start.flatMap { start in
        position.map { LiveGeo.distM($0, start) <= 60 }
    } ?? false }

    private func read() {
        let journey = shown
        if isShowing != (journey != nil) {
            isShowing.toggle()
            app.map.showsJourney = isShowing
        }
        // (what the planner has beside the followed journey may be another trip's by now)
        isFollowed = journey != nil && journey?.id == tracking.trip?.journey.id
        let isPlanned = journey.flatMap { app.journeys.journey(id: $0.id) } != nil
        focus = app.journeys.selected?.id == journey?.id ? app.journeys.focusedPart : nil
        endName = (isFollowed ? tracking.trip?.destination : app.journeys.plannedTo?.shownName) ??
            String(localized: "Destination")
        let steps = journey.flatMap { app.journeys.timelines[$0.id] }
        // (a via they get on or off at has that stop's mark: no pin beside it)
        vias = !isPlanned ? [] : app.journeys.vias.enumerated()
            .filter { _, v in steps?.via?.numbered(v.number)?.place != v.place || steps?.viaHost(v.number) == nil }
            .map { (
                $0.offset,
                $0.element.place
            ) }
        moved = search?.movedPin
        movable = search == nil ? [] : !isFollowed && !isPlanned ? Set(moved.map { [$0.end] } ?? []) : Set(([
            .from,
            .to
        ] + vias.map { .via($0.i) }).filter { tracking.canMovePin($0, isFollowed: isFollowed) })
        friend = !isPlanned ? [] : app.journeys.join?.friend.rides.map(JourneyGeometry.ridePath)
            .filter { $0.count > 1 } ?? []
        if let journey {
            var progress: JourneyMapParts.Progress?, rerouted: [Int: JourneyMapParts.Moved] = [:]
            // (not `mapProgress`, which would have all of this read again every second: `advance` follows that)
            if isFollowed {
                (progress, rerouted) = (tracking.follower?.mapProgress(now: tracking.now), tracking.mapWays)
            }
            let builds = drawing.builds
            drawing.show(
                journey,
                rerouted: rerouted,
                fromTraveller: isFollowed ? tracking.mapFromTraveller : [],
                progress: progress
            )
            if drawing.builds != builds { stretches = [:] }
            _ = drawing.go(to: progress, metresPerPoint: surface?.camera.metresPerPoint ?? 0)
            goes(to: progress)
            if isFollowed, let parts {
                app.map.keeper.journey(journey.id) {
                    MapKept.journey(
                        rides: parts.lines.filter { $0.kind == .ride }.map(\.coordinates),
                        walks: parts.lines.filter { $0.kind != .ride }.map(\.coordinates),
                        stops: parts.stops.filter(\.end).map(\.coordinate)
                    )
                }
            }
        } else { drawing.show(nil) }
        journeyID = journey?.id ?? ""
        findTracks()
        findTunnels()
        surface?.setStops(parts != nil ? .edges : nil) // (the journey's own stops have the names)
        drawLines()
        drawMarkers()
    }

    /// Draws the way behind them up to where they are. True: what stands along it looks different too.
    private func advance() -> Bool {
        // (behind another page the map would not come to rest, and in the background nothing is drawn)
        let p = tracking.mapProgress, isAway = app.map.isAway,
            isBehind = app.map.isBehind // (all read each time, or their news would not come)
        guard isFollowed, !isAway, !isBehind, let surface else { return false }
        let new = drawing.go(to: p, metresPerPoint: surface.camera.metresPerPoint)
        goes(to: p)
        // (the lines are the same, and go with the dot by themselves)
        if new.lines, surface.isPlain { drawLines() }
        return new.marks
    }
    private func goes(to p: JourneyMapParts.Progress?) {
        lead.go(to: p, now: CACurrentMediaTime())
        surface?.linesMoved()
    }

    /// Its trains go over the points to their platforms, and the line with them: looked up away from the main thread, once for each way.
    private func findTracks() {
        let rides = drawing.takeNew()
        guard !rides.isEmpty else { return }
        patience?.cancel()
        patience = drawing.waiting.isEmpty ? nil : Task { [weak self] in
            guard (try? await Task.sleep(for: Self.waits)) != nil, let self, drawing.stopWaiting() else { return }
            drawLines()
        }
        Task { [weak self] in
            let lines = await TrackWays.app.lines(rides)
            guard let self, drawing.lay(lines, of: rides) else { return }
            findTunnels()
            drawLines()
            drawMarkers()
        }
    }

    /// Where the rides go underground: looked up once for each way, away from the main thread. Until it is known where a train's own way does, the tunnels stay where they were.
    private func findTunnels() {
        if tunnelled != journeyID { (tunnels, tunnelled, looks) = ([:], journeyID, looks + 1) }
        let rides = drawing.takeRides()
        guard !rides.isEmpty else { return }
        looks += 1
        Task(priority: .utility) { [weak self, look = looks] in
            let found = await Self.tunnels(of: rides)
            guard let self, look == looks, found != tunnels else { return }
            tunnels = found
            drawLines()
            drawMarkers()
        }
    }

    @concurrent private nonisolated static func tunnels(of rides: [JourneyMapParts.Line]) async
        -> [String: [ClosedRange<Double>]]
    {
        guard let t = await RailTunnels.load() else { return [:] }
        var out: [String: [ClosedRange<Double>]] = [:]
        for l in rides { if let mode = l.mode, case let s = t.stretches(of: l.coordinates, mode),
                            !s.isEmpty { out[l.id] = s }
        }
        return out
    }

    private func drawLines() {
        guard let parts else { surface?.setShapes([]); return }
        lead.show(parts.lines)
        let isPlain = surface?.isPlain == true
        var shapes = friend.enumerated().map { n, line in
            MapShape(
                id: "friend\(n)",
                geometry: .line(line),
                stroke: Self.friendInk,
                width: .init([(10, 4), (17, 6)]),
                alpha: 1,
                dash: [1.6, 1.4],
                cap: .butt,
                band: .journey,
                order: 0
            )
        }
        let waiting = drawing.waiting
        for l in parts.lines where l.kind != .ride || !waiting.contains(l.step) {
            let on = stretches(of: l, in: parts)
            func add(
                _ name: String,
                _ color: UIColor,
                _ width: ZoomCurve,
                dim: Double = 0.4,
                strong: Double = 1,
                order: Double,
                dash: [Double]? = nil,
                cap: CGLineCap = .round,
                isEdge: Bool = false
            ) {
                shapes += on.pieces(nil).map { s in
                    MapShape(
                        id: "\(l.id)\(name)\(s.n > 0 ? ".\(s.n)" : "")",
                        geometry: .line(on.line ?? l.coordinates),
                        stroke: color,
                        width: width,
                        alpha: s.strength * JourneyMapParts.strength(step: l.step, focus: focus, dim: dim, on: strong),
                        dash: dash,
                        cap: cap,
                        band: .journey,
                        trim: s.trim,
                        tunnels: tunnels[l.id] ?? [],
                        on: l.way,
                        heights: on.heights,
                        ride: l.ride,
                        plain: on.line == nil ? [] : l.coordinates,
                        flows: true,
                        passed: isFollowed ? MapPassed(lead: lead, line: l) : nil,
                        behind: isPlain ? l.passed : 0,
                        isEdge: isEdge,
                        piece: s.piece,
                        order: order
                    )
                }
            }
            switch l.kind {
            case .ride:
                let bg = l.color?.bg ?? LineColors.plain.bg
                if JourneyMapParts.edge(bg, dark: false) != nil || JourneyMapParts.edge(bg, dark: true) != nil {
                    add("edge", Self.edge(bg), .init([(10, 9), (17, 10.5)]), dim: 0.5, order: 1, isEdge: true)
                }
                add("line", UIColor(hex: bg), .init([(10, 6.5), (17, 8)]), order: 2)
            // walks are dots, fainter below ground and where the way is only a guess
            case .walk: add("line", Self.walk, Self.dots, order: 4, dash: Self.apart)
            case .under: add("line", Self.walk, Self.dots, strong: 0.5, order: 4, dash: Self.apart)
            case .guess: add("line", Self.walk, Self.dots, strong: 0.6, order: 4, dash: Self.apart)
            // under a roof a thin line joins them
            case .covered: add(
                    "roof",
                    Self.walk,
                    .init([(14.9, 0), (15, 1), (17, 1.5)]),
                    strong: 0.6,
                    order: 3,
                    cap: .butt
                )
            }
        }
        surface?.setShapes(shapes)
    }

    /// Where a line goes on the level that is shown, and where on another. A ride's is faint there, and nowhere cut off; a walk's is not seen: a platform's way over an underpass lay on the solid ground beside it. For a
    /// walk the whole station counts: a platform above solid ground lies outside the narrow cut of the underpass.
    private func stretches(of l: JourneyMapParts.Line, in parts: JourneyMapParts) -> LevelStretches {
        let levels = app.map.levels
        guard let scene = levels.scene, levels.level != nil else { stretches = [:]; return .whole }
        if stretched != (scene.key, levels.level) { (stretches, stretched) = ([:], (scene.key, levels.level)) }
        if let hit = stretches[l.id], hit.points == l.coordinates.count { return hit.on }
        // (a walk of which no levels are known is on the street)
        var line = l.coordinates, measure = l.measure
        var at = l.levels.count == l.coordinates.count ? zip(l.levels, l.coordinates).map(scene.level) : Array(
            repeating: 0,
            count: l.coordinates.count
        ), under = 0.0
        if l.kind == .ride {
            // (it calls here at one platform, or goes through: a train where the others stop, all else on the street)
            let calls = parts.stops.filter { $0.step == l.step && scene.holds($0.coordinate) },
                call = calls.first(where: \.end) ?? calls.first
            guard let on = call.map({ Self.level($0, in: scene) }) ?? (l.mode == .train ? scene.trains : 0)
            else { return .whole }
            line = LevelStretches.fine(line, round: scene.frame.place(.zero), isIn: levels.covers)
            if line.count != l.coordinates.count { measure = .init(line) }
            at = Array(repeating: on, count: line.count)
            under = 0.6
        }
        let isRide = l.kind == .ride
        var on = LevelStretches(
            line,
            levels: at,
            share: { measure.share(at: $0) },
            other: isRide ? LevelStretches.other : 0,
            isIn: isRide ? levels.covers : scene.holds,
            isOn: levels.isOn,
            height: { scene.height(ofLevel: $0) - under }
        )
        if line.count != l.coordinates.count, !on.heights.isEmpty { on.line = line }
        stretches[l.id] = (l.coordinates.count, on)
        return on
    }

    private static func level(_ s: JourneyMapParts.Stop, in scene: LevelScene) -> Double? {
        scene.level(
            of: s.mode,
            platform: s.platform,
            at: s.coordinate
        )
    }

    /// A marker of the journey in a station whose levels are looked at: on its own level it stands there; without a height the map hides it with the land.
    private func stand(_ m: inout MapMarker, on level: Double?) {
        let levels = app.map.levels
        guard let scene = levels.scene, levels.level != nil, let level, levels.isOn(level),
              levels.covers(m.coordinate) else { return }
        m.height = scene.height(ofLevel: level) + 0.2
    }
    /// The same by the journey's own numbers (`LevelNumbers`): of several, the first that is shown.
    private func stand(_ m: inout MapMarker, numbered all: Double...) {
        let own = all.compactMap { n in app.map.levels.scene?.level(numbered: n, at: m.coordinate) }
        stand(&m, on: own.first(where: app.map.levels.isOn))
    }

    /// The outline of a line that needs one, light and dark: one colour for each line, so that an unchanged outline is equal to the last one.
    private static func edge(_ bg: UInt32) -> UIColor {
        if let hit = edges[bg] { return hit }
        let c = UIColor {
            JourneyMapParts.edge(bg, dark: $0.userInterfaceStyle == .dark).map { UIColor(hex: $0) } ?? .clear
        }
        edges[bg] = c
        return c
    }
    private static var edges: [UInt32: UIColor] = [:]
    private static let walk = UIColor(Palette.walk), dots = ZoomCurve([(10, 3.5), (17, 6)]), apart = [0.01, 1.75]
    private static let friendInk = UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? 0x8E8E8E : 0x767676) }

    private func drawMarkers() {
        guard let surface else { return }
        guard let parts, let view = surface.viewport else {
            steady.clear()
            // (no journeys go to where the pin was moved, or not yet: it is there already)
            surface.setMarkers(moved.map { m in [pin(m.end, at: m.place.coordinate, name: nil)] } ?? [])
            tell(boards: [])
            return
        }
        let box = view.bounds.padded(0.2), z = steady.zoom(view.zoom, in: box)
        var out: [MapMarker] = []
        func strength(_ step: Int, _ done: Bool = false, dim: Double = 0.4) -> Double {
            JourneyMapParts.strength(
                done: done,
                step: step,
                focus: focus,
                dim: dim
            )
        }

        for (n, s) in parts.stops.enumerated() where (s.next || z >= s.showAt) && box.contains(s.coordinate) {
            let radius = (ZoomCurve(s.end ? [(9, 4), (14, 5), (17, 5.5)] : [(9, 2), (14, 3), (17, 3.5)])
                .value(at: z) * 2).rounded() / 2
            var m = MapMarker(
                id: "stop\(n)",
                coordinate: s.coordinate,
                icon: .rideStop(s.color, radius: radius, stroke: s.end ? 2.5 : 2)
            )
            m.band = .stops
            m.order = s.end ? 0.9 : s.next ? 0.8 : 0.4
            m.alpha = strength(s.step, s.done)
            m.spoken = s.name
            stand(&m, on: app.map.levels.scene.flatMap { Self.level(s, in: $0) })
            // (the pin at the end has the name of the stop it stands at)
            let hasPin = (vias.map(\.place.coordinate) + [parts.end].compactMap { $0 }).contains { LiveGeo.distM(
                $0,
                s.coordinate
            ) < 80 }
            if let name = s.name, !hasPin, !s.done, z >= 14 || s.end || s.next {
                m.name = name
                m.nameStyle = MapNameStyle(
                    size: s.end ? 14 : s.next ? 13 : 12,
                    weight: s.end || s.next ? .semibold : .medium,
                    maxWidth: 150,
                    lines: 2,
                    sides: s.end ? [.below, .above, .right, .left] : s.next ? [.right, .left, .above] : [
                        .below,
                        .above,
                        .right,
                        .left
                    ]
                )
                m.importance = -1000 + (s.end ? 0 : s.next ? 1 : 2) + (focus == nil || focus == s.step ? 0 : 3)
            }
            out.append(m)
        }
        if z >= 13 {
            for s in parts.signs where !s.label.isEmpty && box.contains(s.coordinate) {
                var m = MapMarker(id: "sign\(s.step)", coordinate: s.coordinate, icon: .board(s.label, noun: s.noun))
                m.band = is3D ? .pins : .stops // (in the world no café covers it, and vehicles make room)
                m.order = 1
                m.alpha = strength(s.step)
                m.spoken = "\(s.noun) \(s.label)"
                stand(
                    &m,
                    on: app.map.levels.scene.flatMap { $0.level(of: s.mode, platform: s.label, at: s.coordinate) }
                )
                out.append(m)
            }
        }
        if z >= 15.5 {
            // which way the walk goes, once there is room between its dots
            let every = 70 * MapZoom.metresPerPoint(zoom: z, latitude: view.center.latitude)
            for l in parts.lines where l.kind == .walk || l.kind == .under {
                for a in JourneyMapParts.arrows(l.coordinates, every: every, in: box) {
                    var m = MapMarker(id: "arrow\(l.id).\(a.n)", coordinate: a.coordinate, icon: .chevron)
                    m.band = .journey
                    m.rotation = a.bearing
                    m.alpha = strength(l.step, a.share <= l.passed)
                    stand(&m, numbered: l.levels.isEmpty ? 0 : l.levels[min(a.point, l.levels.count - 1)])
                    out.append(m)
                }
            }
        }
        if z >= 15, let door = parts.door {
            var m = MapMarker(id: "door", coordinate: door, icon: .door)
            m.band = .stops
            stand(&m, numbered: 0)
            out.append(m)
        }
        if z >= 16 {
            for (n, l) in parts.levels.enumerated() where box.contains(l.coordinate) {
                var m = MapMarker(id: "level\(n)", coordinate: l.coordinate, icon: .level(l))
                m.band = .stops
                m.order = 0.5
                m.alpha = strength(l.step, l.done)
                m.spoken = Self.spoken(l)
                // (seen from both of its ends)
                stand(&m, numbered: l.from, l.to)
                out.append(m)
            }
        }
        isAtStart = atStart
        if let start = parts.start, !isAtStart || moved?.end == .from {
            var m = pin(.from, at: start, name: nil)
            if moved?.end != .from { stand(&m, numbered: parts.lines.first?.levels.first ?? 0) }
            out.append(m)
        }
        for (i, via) in vias where ![isAtStart ? nil : parts.start, parts.end].contains(where: { $0.map { LiveGeo.distM(
            $0,
            via.coordinate
        ) < 25 } ?? false }) {
            out.append(pin(.via(i), at: via.coordinate, name: via.title))
        }
        if let end = parts.end {
            var m = pin(.to, at: end, name: endName)
            if moved?.end == .to {} else if let l = parts.lines.last?.levels.last { stand(&m, numbered: l) } else {
                stand(
                    &m,
                    on: app.map.levels.scene.flatMap { s in parts.stops.last.flatMap { Self.level($0, in: s) } } ?? 0
                )
            }
            out.append(m)
        }
        surface.setMarkers(out)
        tell(boards: app.map.levels.scene.map { s in
            Set(z >= 13 ? parts.signs.filter { $0.mode == .train && s.holds($0.coordinate) }.map(\.label) : [])
        } ?? [])
    }
    /// The platforms of the station near by that have a board here (told only when they are others: the levels' own signs are drawn anew for it).
    private func tell(boards: Set<String>) {
        guard boards != told else { return }
        told = boards
        app.map.levels.boards = boards
    }
    private var told: Set<String> = []

    /// A pin of the trip: where it was moved to, it has no name until journeys go there.
    private func pin(_ end: TripEnd, at c: CLLocationCoordinate2D, name: String?) -> MapMarker {
        let to = moved?.end == end ? moved?.place.coordinate : nil, name = to == nil ? name : nil
        var m = MapMarker(id: Self.id(end), coordinate: to ?? c, icon: .start)
        m.name = name
        m.isMovable = movable.contains(end)
        switch end {
        case .from:
            m.band = .stops
            m.order = 0.7
            m.spoken = String(localized: "Starting point")
        case .via:
            m.icon = .pin(symbol: "smallcircle.filled.circle")
            m.nameStyle = MapNameStyle(size: 13, weight: .bold, maxWidth: 140, lines: 2, sides: [.below, .right, .left])
            m.importance = -1500
        case .to:
            m.icon = .end
            m.spoken = name ?? String(localized: "Destination")
            m.nameStyle = MapNameStyle(
                size: 13,
                weight: .semibold,
                maxWidth: 140,
                lines: 2,
                sides: [.below, .right, .left]
            )
            m.importance = -2000
        }
        return m
    }

    private static func id(_ end: TripEnd)
        -> String
    {
        switch end { case .from: "start"; case .via(let i): "via\(i)"; case .to: "end" }
    }

    func moved(_ id: String, to coordinate: CLLocationCoordinate2D) -> Bool {
        guard let search, let end = movable.first(where: { Self.id($0) == id }) else { return false }
        return tracking.movePin(end, to: coordinate, isFollowed: isFollowed, search)
    }

    private static func spoken(_ l: JourneyMapParts.Level) -> String {
        let way = switch l.way {
        case .stairs: String(localized: "Stairs")
        case .escalator: String(localized: "Escalator")
        case .lift: String(localized: "Lift")
        case .ramp: String(localized: "Ramp")
        }
        let floor = SignedNumber.spoken(l.level)
        return l
            .up ? String(localized: "\(way) up to level \(floor)") : String(localized: "\(way) down to level \(floor)")
    }

    /// Shows a journey, or one step of it, in the free part of the map.
    static func fit(_ journey: Journey, app: AppModel, part: Int? = nil) {
        let segments = JourneyGeometry.segments(of: journey)
        let step = part.map { p in segments.filter { $0.index == p }.flatMap(\.coordinates) } ?? []
        if step.isEmpty { app.map.fit(segments.flatMap(\.coordinates), maxZoom: 17, padding: padding(app)) }
        else { app.map.fit(
            step,
            maxZoom: 17
        ) }
    }

    /// A trip that is not planned yet: its ends, with room for a way that goes round.
    static func fit(ends: [CLLocationCoordinate2D], app: AppModel) {
        app.map.fit(ends, maxZoom: 17, padding: padding(app) + 24)
    }

    /// The whole journey is seen well already.
    static func shows(_ journey: Journey, app: AppModel) -> Bool {
        app.map.shows(JourneyGeometry.segments(of: journey).flatMap(\.coordinates), maxZoom: 17, padding: padding(app))
    }

    /// Between the trip's card and the sheet the free part is low, and nothing stands in it: the way fills it, with room for the pin and the names.
    /// Without the card the whole journey stays clear of the buttons at the side.
    private static func padding(_ app: AppModel) -> CGFloat {
        app.showsTrip ? 38 : 72
    }
}
