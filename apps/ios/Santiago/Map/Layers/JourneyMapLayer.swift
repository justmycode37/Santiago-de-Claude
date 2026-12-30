import CoreLocation
import SwiftUI

/// The chosen journey on the map (apps/web/src/app/journey-map.ts): rides along their rails and roads in the colour the line is
/// known by, walks as dots, their stops, the platform where each ride is boarded, a pin at the end. It is there while the sheet
/// shows the journeys, a journey or its tracking. The map's engine draws it, and chooses what of it is seen
/// (engine/rust/crates/map/src/transit/route.rs); here it hears which journey, how far the traveller is, and which step they look at.
/// The world in 3D draws the lines by itself.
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
    private var focus: Int?
    private var endName = ""
    /// The stops on the way that were asked for, and the trip of the friend who is joined.
    private var vias: [(i: Int, place: JourneyEnd)] = []
    private var friend: [[CLLocationCoordinate2D]] = []
    /// What the map's model has been told (read there, this layer would draw again for its own news).
    private var isShowing = false
    /// A pin that was let go at another place, and those that can be.
    private var moved: MovedPin?, movable: Set<TripEnd> = []
    /// The lines through it, by their ids.
    private var stretches: [String: (points: Int, on: LevelStretches)] = [:], stretched: (key: String?, level: Double?)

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
        lead.went = { [weak self] in self?.send(progress: $0) }
        surface.observe { [weak self] in self?.read() }
        // (by itself as well: they go on every second, the journey stays)
        surface.observe { [weak self] in self?.advance() }
        surface.observe { [weak self] in // (by itself: another level of the station)
            guard let self else { return }
            _ = app.map.levels.level
            if parts != nil { draw() }
        }
        surface.observe { [weak self] in // (read by itself: a new position draws nothing else again)
            guard let self, isShowing, let here = app.location.location?.coordinate else { return }
            engine?.transit("location", here.pair)
        }
    }
    private var engine: MapEngineView? { surface?.engine }

    func detach() {
        engine?.transit("route", [TransitLeg]())
        engine?.transit("endpoints", [TransitPin]())
        (surface, sent) = (nil, [])
    }
    func cameraSettled(_ viewport: MapViewport) {
        findTunnels()
        tell()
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
            drawing.show(journey, rerouted: rerouted, fromTraveller: isFollowed ? tracking.mapFromTraveller : [])
            if drawing.builds != builds { stretches = [:] }
            lead.show(parts?.lines ?? [])
            lead.go(to: progress, now: CACurrentMediaTime())
            if isFollowed, let parts {
                app.map.keeper.journey(journey.id) {
                    MapFilesWire.Journey(
                        rides: parts.lines.filter { $0.kind == .ride }.map { .line($0.coordinates) },
                        stops: parts.legs.flatMap { [$0.calls.first, $0.calls.last] }
                            .compactMap { $0.map { .init(CLLocationCoordinate2D(pair: $0.at)) } },
                        walks: parts.lines.filter { $0.kind != .ride }.map { .line($0.coordinates) }
                    )
                }
            }
        } else { drawing.show(nil) }
        journeyID = journey?.id ?? ""
        findTracks()
        findTunnels()
        surface?.setStops(parts != nil ? .edges : nil) // (the journey's own stops have the names)
        draw()
    }

    /// The way behind them is pale up to where they are.
    private func advance() {
        // (behind another page the map would not come to rest, and in the background nothing is drawn)
        let p = tracking.mapProgress, isAway = app.map.isAway,
            isBehind = app.map.isBehind // (all read each time, or their news would not come)
        guard isFollowed, !isAway, !isBehind, let surface else { return }
        lead.go(to: p, now: CACurrentMediaTime())
        surface.linesMoved()
        tell()
    }

    private struct Progress: Encodable { var step: Int?, km: Double?, fraction: Double?, focus: Int? }
    /// What the engine heard of it last.
    private(set) var went: JourneyMapParts.Progress?
    /// - Parameter at: where the lines are pale up to; nil: nobody goes along them
    private func send(progress at: JourneyMapParts.Progress?) {
        went = at
        // (a ride's line that was led over the points is measured as the engine's is not: it hears the share)
        let ride = at.flatMap { p in parts?.lines.first { $0.step == p.step && $0.kind == .ride }?.measure.cum.last }
        engine?.transit("progress", Progress(
            step: at?.step,
            km: ride == nil ? at?.km : nil,
            fraction: at.flatMap { p in ride.map { $0 > 0 ? min(1, p.km / $0) : 0 } },
            focus: focus
        ))
    }

    /// All of it, as the engine and the world in 3D have it.
    private func draw() {
        drawLines()
        let waiting = drawing.waiting
        var legs = friend.map { TransitLeg(step: 0, kind: "friend", path: $0) }
        for var l in parts?.legs ?? [] {
            if l.kind == "ride" {
                l.waiting = waiting.contains(l.step)
                let line = parts?.lines.first { $0.step == l.step && $0.kind == .ride }
                l.tunnels = (line.flatMap { tunnels[$0.id] } ?? []).map { [$0.lowerBound, $0.upperBound] }
            } else { l.raised = elsewhere(l) }
            legs.append(l)
        }
        if legs != sent { sent = legs; engine?.transit("route", legs) }
        send(progress: isFollowed ? lead.at(CACurrentMediaTime()) : nil)
        sendPins()
        surface?.host.marksChanged()
        tell()
    }
    private var sent: [TransitLeg] = []

    /// The stretches of a walk on another level of a station than the one looked at: they are not seen.
    private func elsewhere(_ l: TransitLeg) -> [[Int]] {
        let levels = app.map.levels
        guard let scene = levels.scene, levels.level != nil else { return [] }
        // (a walk of which no levels are known is on the street)
        let floors = l.floors.count == l.path.count ? l.floors : Array(repeating: 0, count: l.path.count)
        let isOff = zip(floors, l.path).map { floor, p in
            let c = CLLocationCoordinate2D(pair: p)
            return scene.holds(c) && !levels.isOn(scene.level(numbered: floor, at: c))
        }
        var out: [[Int]] = []
        for i in isOff.indices.dropFirst() where isOff[i - 1] && isOff[i] {
            if out.last?[1] == i - 1 { out[out.count - 1][1] = i } else { out.append([i - 1, i]) }
        }
        return out
    }

    /// Its trains go over the points to their platforms, and the line with them: looked up away from the main thread, once for each way.
    private func findTracks() {
        let rides = drawing.takeNew()
        guard !rides.isEmpty else { return }
        patience?.cancel()
        patience = drawing.waiting.isEmpty ? nil : Task { [weak self] in
            guard (try? await Task.sleep(for: Self.waits)) != nil, let self, drawing.stopWaiting() else { return }
            draw()
        }
        Task { [weak self] in
            let lines = await TrackWays.app.lines(rides)
            guard let self, drawing.lay(lines, of: rides) else { return }
            findTunnels()
            draw()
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
            draw()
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
                flows: true,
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
            let all = parts.legs.first { $0.step == l.step }?.calls ?? []
            let ends = [all.first, all.last].compactMap(\.self), isHere = { (c: TransitLeg.Call) in
                scene.holds(CLLocationCoordinate2D(pair: c.at))
            }
            let end = ends.first(where: isHere), call = end ?? all.first(where: isHere)
            guard let on = call.map({ c in
                scene.level(of: l.mode, platform: end?.platform ?? "", at: CLLocationCoordinate2D(pair: c.at))
            }) ?? (l.mode == .train ? scene.trains : 0)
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

    /// The platforms of the station near by that have a board here (told only when they are others: the levels' own signs are drawn anew for it).
    private func tell() {
        var boards: Set<String> = []
        if let scene = app.map.levels.scene, let parts, (surface?.camera.zoom ?? 0) >= 13 {
            let p = isFollowed ? tracking.mapProgress : nil
            for l in parts.legs where l.mode == .train {
                guard let c = l.calls.first, !c.platform.isEmpty,
                      p.map({ l.step > $0.step || l.step == $0.step && $0.km <= 0 }) ?? true,
                      scene.holds(CLLocationCoordinate2D(pair: c.at)) else { continue }
                boards.insert(c.platform)
            }
        }
        guard boards != told else { return }
        told = boards
        app.map.levels.boards = boards
    }
    private var told: Set<String> = []

    // MARK: Its pins

    /// Those the engine has.
    private(set) var pins: [TransitPin] = []

    private func sendPins() {
        pins = []
        // (where one was moved to, it has no name until journeys go there)
        func add(_ end: TripEnd, _ at: [Double]?, name: String = "", spoken: String = "") {
            let to = moved?.end == end ? moved?.place.coordinate.pair : nil
            guard let at = to ?? at else { return }
            var pin = TransitPin(Self.id(end), at, name: to == nil ? name : "")
            (pin.spoken, pin.movable) = (spoken, movable.contains(end))
            pins.append(pin)
        }
        if let legs = parts?.legs {
            if legs.first?.kind == "walk" {
                add(.from, legs.first?.path.first, spoken: String(localized: "Starting point"))
            }
            for (i, via) in vias { add(.via(i), via.coordinate.pair, name: via.title) }
            add(.to, legs.last?.path.last, name: endName,
                spoken: moved?.end == .to ? String(localized: "Destination") : "")
        } else if let moved { add(moved.end, nil) } // (no journeys go there, or not yet: it is there already)
        engine?.transit("endpoints", pins)
    }

    func grip(at point: CGPoint) -> (id: String, at: CLLocationCoordinate2D)? {
        surface?.mark(at: point).flatMap { $0.movable ? ($0.id, $0.coordinate) : nil }
    }
    func held(_ id: String, at coordinate: CLLocationCoordinate2D?) {
        engine?.transit("drag", coordinate.map { TransitPin(id, $0.pair) })
    }

    private static func id(_ end: TripEnd)
        -> String
    {
        switch end { case .from: "start"; case .via(let i): "via\(i)"; case .to: "end" }
    }

    func moved(_ id: String, to coordinate: CLLocationCoordinate2D) -> Bool {
        guard let search, let end = movable.first(where: { Self.id($0) == id }) else { return false }
        guard tracking.movePin(end, to: coordinate, isFollowed: isFollowed, search) else { return false }
        // (at once: it is let go in this very frame)
        moved = search.movedPin
        sendPins()
        return true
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
