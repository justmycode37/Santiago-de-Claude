import CoreLocation
import SwiftUI

/// The chosen journey on the map (`routeLayers` in src/app/journey-map.ts): rides along their rails and roads in the colour the line is known by,
/// walks in yellow, their stops, the platform where each ride is boarded, a pin at the end. From further away it is drawn as on a plan: the ground
/// steps back under a veil, and the stops have their names. It is there while the sheet shows the journeys, a journey or its tracking; the step the
/// traveller looks at keeps its colour and the others fade, and so does what lies behind them on the way.
final class JourneyMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore
    private var surface: MapSurface?
    private var drawing = JourneyMapDrawing()
    private var parts: JourneyMapParts? { drawing.parts }
    /// What is drawn is the journey they are on.
    private var isFollowed = false
    /// The rides' tunnels, by their line's id, and the journey they are of.
    private var tunnels: [String: [ClosedRange<Double>]] = [:], tunnelled = "", looks = 0, journeyID = ""
    /// How high the floors are of the stations it goes through, and which were asked for.
    private var stations: [String: [Station3D.Level]] = [:], asked: Set<String> = []
    /// The world in 3D draws the journey, and takes its rides through the mountains and its walks over the floors of the stations; on the flat map, or with
    /// "Your route in 3D when tilted" off, they are dashed there.
    private var is3D: Bool { goesDeep && surface.map { !$0.host.showsFlat } ?? false }
    private var goesDeep = true
    /// It is drawn as on a plan.
    private var isPlan = false
    /// How the lines were drawn last.
    private var drawnPlan = false, drawn3D = false, drawnZoom = 0.0
    private var focus: Int?
    private var endName = ""
    /// The stops on the way that were asked for, and the trip of the friend who is joined.
    private var vias: [JourneyEnd] = []
    private var friend: [[CLLocationCoordinate2D]] = []
    /// What the map's model has been told (read there, this layer would draw again for its own news).
    private var isShowing = false
    /// You are where it starts: your dot is there, and no pin.
    private var isAtStart = false
    /// What there is from near by stays as a tilted map comes to lie on the land.
    private var steady = StopIndex.Steady()

    init(app: AppModel, tracking: TrackingStore) {
        self.app = app
        self.tracking = tracking
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in self?.read() }
        surface.observe { [weak self] in // (by itself as well: they go on every second, the journey stays)
            guard let self, advance() else { return }
            drawMarkers()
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
        look()
        drawMarkers()
    }
    func groundChanged() {
        look()
        drawMarkers()
    }

    /// As on a plan or not, flat or in 3D: the lines are drawn anew when that is another than it was.
    private func look() {
        isPlan = surface?.viewport.flatMap { v in parts?.isPlan(focus: focus, zoom: v.zoom) } ?? false
        surface?.setPlan(isPlan)
        findTunnels()
        findFloors()
        if (isPlan, is3D) != (drawnPlan, drawn3D) || markZoom != drawnZoom { drawLines() }
    }
    /// What the marks on a station's floors are sized for: each half step, as they are metres in size.
    private var markZoom: Double {
        guard is3D, parts?.lines.contains(where: { $0.floors != nil }) == true, let z = surface?.viewport?.zoom else { return 0 }
        return (z * 2).rounded() / 2
    }

    /// The chosen journey while the sheet shows journeys; the followed one over its own screen, and whatever else the sheet shows.
    private var shown: Journey? {
        let selected = app.journeys.selected, path = app.path
        if let followed = tracking.trip?.journey, Self.showsFollowed(path, hasSelected: selected != nil) { return followed }
        return path.contains { route in if case .tracking = route { true } else { route.isTrip } } ? selected : nil
    }

    /// While a trip is followed its line stays on the map, whatever else is open but journeys of the planner's.
    nonisolated static func showsFollowed(_ path: [SheetRoute], hasSelected: Bool) -> Bool {
        let top = path.last { route in if case .tracking = route { true } else { route.isTrip } }
        return top?.isTrip != true || !hasSelected
    }

    private var position: CLLocationCoordinate2D?
    private var atStart: Bool { parts?.start.flatMap { start in position.map { LiveGeo.distM($0, start) <= 60 } } ?? false }

    private func read() {
        let journey = shown
        goesDeep = app.settings.settings.stations3dMap
        if isShowing != (journey != nil) {
            isShowing.toggle()
            app.map.showsJourney = isShowing
        }
        // (what the planner has beside the followed journey may be another trip's by now)
        isFollowed = journey != nil && journey?.id == tracking.trip?.journey.id
        let isPlanned = journey.flatMap { app.journeys.journey(id: $0.id) } != nil
        focus = app.journeys.selected?.id == journey?.id ? app.journeys.focusedPart : isFollowed ? tracking.focus.flatMap { tracking.trip?.part(ofStep: $0.step) } : nil
        endName = (isFollowed ? tracking.trip?.destination : app.journeys.plannedTo?.shownName) ?? String(localized: "Destination")
        vias = (isFollowed ? tracking.vias : isPlanned ? app.journeys.vias : []).map(\.place)
        friend = !isPlanned ? [] : app.journeys.join?.friend.rides.map(JourneyGeometry.ridePath).filter { $0.count > 1 } ?? []
        if let journey {
            var progress: JourneyMapParts.Progress?, rerouted: [Int: [CLLocationCoordinate2D]] = [:]
            // (not `mapProgress`, which would have all of this read again every second: `advance` follows that)
            if isFollowed { (progress, rerouted) = (tracking.follower?.mapProgress(now: tracking.now), tracking.mapWays) }
            drawing.show(journey, rerouted: rerouted, fromTraveller: isFollowed ? tracking.mapFromTraveller : [], progress: progress)
            _ = drawing.go(to: progress, metresPerPoint: surface?.camera.metresPerPoint ?? 0)
            if isFollowed, let parts {
                app.map.keeper.journey(journey.id) {
                    MapKept.journey(rides: parts.lines.filter { $0.kind == .ride }.map(\.coordinates), walks: parts.lines.filter { $0.kind != .ride }.map(\.coordinates),
                                    stops: parts.stops.filter(\.end).map(\.coordinate))
                }
            }
        } else { drawing.show(nil) }
        journeyID = journey?.id ?? ""
        findTracks()
        surface?.setStops(parts != nil ? .edges : nil) // (the journey's own stops have the names)
        look()
        drawLines()
        drawMarkers()
    }

    /// Draws the way behind them up to where they are. True: what stands along it looks different too.
    private func advance() -> Bool {
        // (behind another page the map would not come to rest)
        let p = tracking.mapProgress, isAway = app.map.isAway, isBehind = app.map.isBehind // (all read each time, or their news would not come)
        guard isFollowed, !isAway, !isBehind, let surface else { return false }
        let was = parts?.lines ?? [], new = drawing.go(to: p, metresPerPoint: surface.camera.metresPerPoint)
        guard new.lines else { return new.marks }
        drawLines()
        // (a tunnel's portals fade once they are passed)
        return new.marks || zip(was, parts?.lines ?? []).contains { a, b in
            (tunnels[a.id] ?? []).contains { t in [t.lowerBound, t.upperBound].contains { ($0 <= a.passed) != ($0 <= b.passed) } }
        }
    }

    /// Its trains go over the points to their platforms, and the line with them: looked up away from the main thread, once for each way.
    private func findTracks() {
        let rides = drawing.takeNew()
        guard !rides.isEmpty else { return }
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
        guard is3D || !isPlan else { return }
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

    /// How high the floors of its stations are: until that is known, and where there is no model, a floor is as high as most are.
    private func findFloors() {
        guard is3D else { return }
        for key in Set((parts?.lines ?? []).compactMap(\.floors).compactMap(Self.station)) where asked.insert(key).inserted {
            Task(priority: .utility) { [weak self] in
                let model = try? await Station3DLoader.shared.model(key)
                guard let self else { return }
                // (without a network: again when the map comes to rest next)
                guard let model else { asked.remove(key); return }
                stations[key] = model.levels
                drawLines()
            }
        }
    }
    private static func station(_ f: JourneyMapParts.Line.Floors) -> String? { f.stops.lazy.compactMap { Station3DCatalog.modelKey(for: $0) }.first }
    private func floors(of l: JourneyMapParts.Line) -> [WalkFloors] {
        guard is3D, let f = l.floors else { return [] }
        let levels = Self.station(f).flatMap { stations[$0] } ?? []
        return WalkFloors.of(f.levels, l.measure, lifts: f.lifts) { Station3D.height(of: $0, levels: levels) }
    }

    @concurrent private nonisolated static func tunnels(of rides: [JourneyMapParts.Line]) async -> [String: [ClosedRange<Double>]] {
        guard let t = await RailTunnels.load() else { return [:] }
        var out: [String: [ClosedRange<Double>]] = [:]
        for l in rides { if let mode = l.mode, case let s = t.stretches(of: l.coordinates, mode), !s.isEmpty { out[l.id] = s } }
        return out
    }

    private func drawLines() {
        (drawnPlan, drawn3D, drawnZoom) = (isPlan, is3D, markZoom)
        guard let parts else { surface?.setShapes([]); return }
        var shapes = friend.enumerated().map { n, line in
            MapShape(id: "friend\(n)", geometry: .line(line), stroke: Self.friendInk, width: Self.wide(4, 6), alpha: 1, dash: [1.6, 1.4], cap: .butt, band: .journey, order: 0)
        }
        for l in parts.lines {
            let under = tunnels[l.id] ?? [], cut = l.pieces(tunnels: isPlan || is3D ? [] : under), floors = floors(of: l)
            /// - Parameter inTunnels: only there, or only elsewhere
            func add(_ name: String, _ color: UIColor, _ width: ZoomCurve, dim: Double = 0.4, on: Double = 1, order: Double, dash: [Double]? = nil, inTunnels: Bool? = nil, from: Double = 0, marks: WalkFloors.Marks? = nil) {
                shapes += cut.filter { inTunnels == nil || $0.isUnder == inTunnels }.map { p, _ in
                    MapShape(id: "\(l.id)\(name)\(p.id)", geometry: marks.map { .marks(l.coordinates, $0) } ?? .line(l.coordinates), stroke: color, width: width,
                             // (over a station's floors all of it is as strong)
                             alpha: floors.isEmpty ? JourneyMapParts.strength(done: p.isDone, step: l.step, focus: focus, dim: dim, on: on) : on,
                             dash: dash, cap: dash == nil ? .round : .butt, band: .journey, trim: p.trim, tunnels: is3D ? under : [], floors: floors, on: l.way, zooms: ZoomSpan(from: from), order: order)
                }
            }
            switch l.kind {
            case .ride:
                let bg = l.color?.bg ?? LineColors.plain.bg, color = UIColor(hex: bg)
                add("edge", Self.edge(bg), Self.wide(12, 13), dim: 0.5, order: 1)
                add("line", color, Self.wide(7, 8), order: 2, inTunnels: false)
                add("tunnel", color, Self.wide(7, 8), dim: 0.32, on: 0.76, order: 2, dash: [2, 1], inTunnels: true)
            case .walk, .under:
                add("edge", Self.walkEdge, Self.wide(5, 10.5), dim: 0.3, on: floors.isEmpty ? 0.75 : 1, order: 3)
                if l.kind == .walk { add("line", Self.walk, Self.wide(3.5, 8), order: 4) } else { add("line", Self.walkUnder, Self.wide(3.5, 8), order: 5, dash: floors.isEmpty ? [2.5, 0.85] : nil) }
                if !floors.isEmpty, drawnZoom > 0, let at = l.coordinates.first {
                    let point = MapZoom.metresPerPoint(zoom: drawnZoom, latitude: at.latitude)
                    add("treads", Self.walkEdge, 1.4, on: 0.75, order: 5.5, marks: .treads(half: Self.wide(3.5, 8).value(at: drawnZoom) / 2 * point))
                    add("arrows", Self.walkEdge, ZoomCurve([(14.5, 1.44), (17, 2.4)]), on: 0.8, order: 5.6,
                        marks: .arrows(every: Self.arrowsApart.value(at: drawnZoom) * point, arm: 6 * Self.arrowScale.value(at: drawnZoom) * point))
                }
            case .guess: add("line", Self.walk, Self.wide(3.5, 8), order: 6, dash: [1, 1.2])
            // (a roof is a thin line on the walk)
            case .covered: add("roof", Self.walkEdge, Self.wide(1, 2.2), dim: 0.3, on: 0.8, order: 7, dash: [2, 2], from: 15)
            }
        }
        surface?.setShapes(shapes)
    }
    /// Points between two arrows of a walk, and how large they are.
    private static let arrowsApart = ZoomCurve([(14.5, 18), (18, 30)]), arrowScale = ZoomCurve([(14.5, 0.6), (17, 1)])
    private static func wide(_ far: Double, _ near: Double) -> ZoomCurve { ZoomCurve([(10, far), (17, near)]) }

    /// The outline of a line, light and dark: one colour for each line, so that an unchanged outline is equal to the last one.
    private static func edge(_ bg: UInt32) -> UIColor {
        if let hit = edges[bg] { return hit }
        let c = UIColor { UIColor(hex: JourneyMapParts.edge(bg, dark: $0.userInterfaceStyle == .dark)) }
        edges[bg] = c
        return c
    }
    private static var edges: [UInt32: UIColor] = [:]
    private static let walk = UIColor(hex: 0xFFD34B), walkUnder = UIColor(hex: 0xFFE199), walkEdge = UIColor(hex: 0x14161A)
    private static let friendInk = UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? 0x8997A8 : 0x717784) }

    /// How a stop is called on the plan, and where: what the traveller gets on or off at, the next one, those between.
    private static func name(_ s: JourneyMapParts.Stop) -> MapNameStyle {
        let size: CGFloat = s.end ? 16 : s.next ? 15 : 13
        let at: [(MapNameStyle.Side, CGFloat)] = s.isAlighting ? [(.above, 2.6), (.below, 1.1)] : s.end ? [(.below, 1.1), (.above, 2.6)]
            : s.next ? [(.right, 1.2), (.left, 1.2), (.above, 1.3)] : [(.below, 1.1), (.above, 1.1), (.right, 1.1), (.left, 1.1)]
        return MapNameStyle(size: size, weight: .bold, ink: 0x121A28, maxWidth: 11 * size, lines: 3, sides: at.map(\.0), away: at.map { $0.1 * size }, rim: 2.5, darkRim: 0x0B0D10, isSameOnPhotos: true)
    }

    private func drawMarkers() {
        guard let surface else { return }
        guard let parts, let view = surface.viewport else {
            steady.clear()
            surface.setMarkers([])
            return
        }
        let box = view.bounds.padded(0.2), z = steady.zoom(view.zoom, in: box)
        var out: [MapMarker] = []
        func strength(_ step: Int, _ done: Bool = false, dim: Double = 0.4) -> Double { JourneyMapParts.strength(done: done, step: step, focus: focus, dim: dim) }

        for (n, s) in parts.stops.enumerated() where (s.next || z >= s.showAt) && box.contains(s.coordinate) {
            if isPlan, s.isChange || s.next {
                var m = MapMarker(id: "change\(n)", coordinate: s.coordinate, icon: .change)
                m.band = .stops
                out.append(m)
            }
            let radius = (ZoomCurve(s.end ? [(9, 5), (14, 6), (17, 7)] : [(9, 2.5), (14, 4), (17, 4.5)]).value(at: z) * 2).rounded() / 2
            var m = MapMarker(id: "stop\(n)", coordinate: s.coordinate, icon: .rideStop(s.color, radius: radius, stroke: s.end ? 3 : 2.5))
            m.band = .stops
            m.order = s.end ? 0.5 : s.next ? 0.4 : 0.3
            m.alpha = strength(s.step, s.done)
            m.spoken = s.name
            if isPlan, let name = s.name, !s.done, z >= 14 || s.end || s.next {
                m.name = name
                m.nameStyle = Self.name(s)
                m.importance = -1000 + (s.end ? 0 : s.next ? 1 : 2)
            }
            out.append(m)
        }
        func sign(_ id: String, _ at: CLLocationCoordinate2D, _ icon: MapIcon, order: Double, alpha: Double = 1, spoken: String? = nil) -> MapMarker {
            var m = MapMarker(id: id, coordinate: at, icon: icon)
            (m.band, m.order, m.alpha, m.spoken) = (.stops, order, alpha, spoken)
            return m
        }
        if z >= 14.5 {
            // which way the walk goes, on its line
            let every = Self.arrowsApart.value(at: z) * MapZoom.metresPerPoint(zoom: z, latitude: view.center.latitude)
            for l in parts.lines where l.kind == .walk || l.kind == .under {
                // (there they are drawn with the line)
                let floors = floors(of: l)
                for a in JourneyMapParts.arrows(l.coordinates, every: every, in: box) where !floors.contains(where: { $0.range.contains(a.share) }) {
                    var m = MapMarker(id: "arrow\(l.id).\(a.n)", coordinate: a.coordinate, icon: .arrow)
                    m.band = .journey
                    m.scale = Self.arrowScale
                    m.rotation = a.bearing
                    m.alpha = strength(l.step, a.share <= l.passed)
                    out.append(m)
                }
            }
        }
        if z >= 14, !isPlan {
            for (n, p) in parts.portals.enumerated() where box.contains(p.coordinate) { out.append(sign("portal\(n)", p.coordinate, .portal, order: 0.6, alpha: strength(p.step))) }
            for l in parts.lines {
                for t in tunnels[l.id] ?? [] {
                    for (n, s) in [t.lowerBound, t.upperBound].enumerated() where s > 0 && s < 1 {
                        guard let at = MapOutline.part(of: l.coordinates, 0...s).last, box.contains(at) else { continue }
                        out.append(sign("portal\(l.id).\(t.lowerBound).\(n)", at, .portal, order: 0.6, alpha: strength(l.step, s <= l.passed)))
                    }
                }
            }
        }
        if z >= 16 {
            for (n, l) in parts.levels.enumerated() where box.contains(l.coordinate) {
                out.append(sign("level\(n)", l.coordinate, .level(l), order: 0.65, alpha: strength(l.step, l.done), spoken: Self.spoken(l)))
            }
        }
        if let start = parts.start { out.append(sign("from", start, .from, order: 0.7, spoken: String(localized: "Starting point"))) }
        if z >= 15, let door = parts.door {
            var m = sign("door", door, .door, order: 0.75)
            m.scale = ZoomCurve([(15, 0.6), (18, 1)])
            out.append(m)
        }
        if z >= 13, !isPlan {
            for s in parts.signs where box.contains(s.coordinate) {
                var m = sign("sign\(s.step)", s.coordinate, .board(s.label, noun: s.noun), order: 0, spoken: s.label.isEmpty ? nil : "\(s.noun) \(s.label)")
                m.band = .pins // (no café covers it, and vehicles make room)
                m.scale = ZoomCurve([(14, 0.85), (16.6, 1), (18.5, 1.15)])
                out.append(m)
            }
        }
        isAtStart = atStart
        func pin(_ id: String, _ at: CLLocationCoordinate2D, _ icon: MapIcon, _ spoken: String?) {
            var m = MapMarker(id: id, coordinate: at, icon: icon)
            (m.order, m.spoken) = (1, spoken)
            out.append(m)
        }
        if let start = parts.start, !isAtStart { pin("start", start, .start, nil) }
        for (n, via) in vias.enumerated() { pin("via\(n)", via.coordinate, .via, via.title) }
        if let end = parts.end { pin("end", end, .end, endName) }
        surface.setMarkers(out)
    }

    private static func spoken(_ l: JourneyMapParts.Level) -> String {
        let way = switch l.way {
        case .stairs: String(localized: "Stairs")
        case .escalator: String(localized: "Escalator")
        case .lift: String(localized: "Lift")
        case .ramp: String(localized: "Ramp")
        }
        let floor = SignedNumber.spoken(l.level)
        return l.up ? String(localized: "\(way) up to level \(floor)") : String(localized: "\(way) down to level \(floor)")
    }

    /// Shows a journey, or one step of it, in the free part of the map.
    static func fit(_ journey: Journey, app: AppModel, part: Int? = nil) {
        let segments = JourneyGeometry.segments(of: journey)
        let step = part.map { p in segments.filter { $0.index == p }.flatMap(\.coordinates) } ?? []
        if step.isEmpty { app.map.fit(segments.flatMap(\.coordinates), maxZoom: nearest(journey)) } else { app.map.fit(step, maxZoom: 17) }
    }

    /// A trip that is not planned yet: its ends.
    static func fit(ends: [CLLocationCoordinate2D], app: AppModel) {
        app.map.fit(ends, maxZoom: JourneyTimeline.rideZoom)
    }

    /// The whole journey is seen well already.
    static func shows(_ journey: Journey, app: AppModel) -> Bool {
        app.map.shows(JourneyGeometry.segments(of: journey).flatMap(\.coordinates), maxZoom: nearest(journey))
    }

    private static func nearest(_ j: Journey) -> Double { j.parts.contains { $0.ride != nil } ? JourneyTimeline.rideZoom : JourneyTimeline.walkZoom }
}
