import CoreLocation
import MapKit
import SwiftUI

/// The chosen journey on the map (src/app/journey-map.ts): rides along their rails and roads in the colour the line is
/// known by, walks in sun, their stops, the board where each ride is boarded, a pin at the end. It is drawn while the sheet
/// shows the journeys, a journey or its tracking; the step the traveller looks at keeps its colour and the others fade, and
/// so does what lies behind them on the way.
final class JourneyMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore
    private var surface: MapSurface?
    private var parts: JourneyMapParts?
    private var focus: Int?
    private var endName = ""
    /// The stop on the way that was asked for, and the trip of the friend who is joined.
    private var via: (name: String, coordinate: CLLocationCoordinate2D)?
    private var friend: [[CLLocationCoordinate2D]] = []

    init(app: AppModel, tracking: TrackingStore) {
        self.app = app
        self.tracking = tracking
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in self?.read() }
    }

    func detach() { surface = nil }
    func cameraSettled(_ viewport: MapViewport) { drawMarkers() }

    /// The chosen journey while the sheet shows journeys; the followed one over its own screen, and whatever else the sheet shows.
    private var shown: Journey? {
        let open = app.path.contains { route in
            switch route {
            case .journeys, .journeyDetail: return true
            default: return false
            }
        }
        var isFollowing = false
        if case .tracking? = app.path.last { isFollowing = true }
        return open && !isFollowing ? app.journeys.selected : tracking.trip?.journey ?? (isFollowing ? app.journeys.selected : nil)
    }

    private func read() {
        let journey = shown
        focus = app.journeys.focusedPart
        let isFollowed = journey != nil && journey?.id == tracking.trip?.journey.id
        endName = (isFollowed ? tracking.trip?.destination : app.journeys.plannedTo?.name) ?? String(localized: "Destination")
        via = journey == nil ? nil : app.journeys.via.map { ($0.place.title, .init(latitude: $0.place.latitude, longitude: $0.place.longitude)) }
        friend = journey == nil ? [] : app.journeys.join?.friend.rides.map(JourneyGeometry.ridePath).filter { $0.count > 1 } ?? []
        if let journey {
            var progress: JourneyMapParts.Progress?, rerouted: [Int: [CLLocationCoordinate2D]] = [:]
            if isFollowed { (progress, rerouted) = (tracking.drawing.progress, tracking.drawing.ways) }
            parts = JourneyMapParts(journey, progress: progress, rerouted: rerouted)
        } else {
            parts = nil
        }
        surface?.setQuiet(parts != nil)
        surface?.setStops(parts != nil ? .edges : nil) // (the journey's own stops have the names)
        drawLines()
        drawMarkers()
    }

    private func drawLines() {
        guard let parts else { surface?.setShapes([]); return }
        var shapes = friend.enumerated().map { n, line in
            MapShape(id: "friend\(n)", geometry: .line(line), stroke: Self.friendInk, width: .init([(10, 4), (17, 6)]), alpha: 1, dash: [1.6, 1.4], cap: .butt, band: .journey, order: 0)
        }
        for l in parts.lines {
            /// The way ahead and the way behind you are one line in two strengths.
            func add(_ name: String, _ color: UIColor, _ width: ZoomCurve, dim: Double = 0.4, on: Double = 1, order: Double, dash: [Double]? = nil, cap: CGLineCap = .round) {
                func part(_ id: String, _ trim: ClosedRange<Double>?, done: Bool) {
                    shapes.append(MapShape(id: "\(l.id)\(name)\(id)", geometry: .line(l.coordinates), stroke: color, width: width,
                                           alpha: JourneyMapParts.strength(done: done, step: l.step, focus: focus, dim: dim, on: on),
                                           dash: dash, cap: cap, band: .journey, trim: trim, order: order))
                }
                if l.passed > 0 { part("done", l.passed < 1 ? 0...l.passed : nil, done: true) }
                if l.passed < 1 { part("", l.passed > 0 ? l.passed...1 : nil, done: false) }
            }
            let ink = UIColor(hex: MapDraw.ink), sun = UIColor(hex: MapDraw.walk)
            switch l.kind {
            case .ride:
                let bg = l.color?.bg ?? LineColors.plain.bg
                let edge = Self.edge(bg)
                add("edge", edge, .init([(10, 12), (17, 13)]), dim: 0.5, order: 1)
                add("line", UIColor(hex: bg), .init([(10, 7), (17, 8)]), order: 2)
            case .walk:
                add("edge", ink, .init([(10, 5), (17, 10.5)]), dim: 0.3, on: 0.75, order: 3)
                add("line", sun, .init([(10, 3.5), (17, 8)]), order: 4)
            case .under:
                add("edge", ink, .init([(10, 5), (17, 10.5)]), dim: 0.3, on: 0.75, order: 3)
                add("line", UIColor(hex: 0xFFE199), .init([(10, 3.5), (17, 8)]), order: 4, dash: [2.5, 0.85], cap: .butt)
            case .guess:
                add("line", sun, .init([(10, 3.5), (17, 8)]), order: 4, dash: [1, 1.2], cap: .butt)
            case .covered:
                add("roof", ink, .init([(14.9, 0), (15, 1.6), (17, 2.2)]), dim: 0.3, on: 0.8, order: 5, dash: [2, 2], cap: .butt)
            }
        }
        surface?.setShapes(shapes)
    }

    /// A line's outline, light and dark: one colour for each line, so that an unchanged outline is equal to the last one.
    private static func edge(_ bg: UInt32) -> UIColor {
        if let hit = edges[bg] { return hit }
        let c = UIColor { UIColor(hex: JourneyMapParts.edge(bg, dark: $0.userInterfaceStyle == .dark)) }
        edges[bg] = c
        return c
    }
    private static var edges: [UInt32: UIColor] = [:]
    private static let friendInk = UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? 0x8997A8 : 0x717784) }

    private func drawMarkers() {
        guard let surface else { return }
        guard let parts, let view = surface.viewport else { surface.setMarkers([]); return }
        let z = view.zoom, box = view.bounds.padded(0.2)
        var out: [MapMarker] = []
        func strength(_ step: Int, _ done: Bool = false, dim: Double = 0.4) -> Double { JourneyMapParts.strength(done: done, step: step, focus: focus, dim: dim) }

        for (n, s) in parts.stops.enumerated() where (s.next || z >= s.showAt) && box.contains(s.coordinate) {
            let radius = (ZoomCurve(s.end ? [(9, 5), (14, 6), (17, 7)] : [(9, 2.5), (14, 4), (17, 4.5)]).value(at: z) * 2).rounded() / 2
            var m = MapMarker(id: "stop\(n)", coordinate: s.coordinate, icon: .rideStop(s.color, radius: radius, stroke: s.end ? 3 : 2.5))
            m.band = .stops
            m.order = s.end ? 0.9 : s.next ? 0.8 : 0.4
            m.alpha = strength(s.step, s.done)
            m.spoken = s.name
            if let name = s.name, !s.done, z >= 14 || s.end || s.next, !(s.end && parts.end != nil && name == endName) { // (the pin says it)
                m.name = name
                m.nameStyle = MapNameStyle(size: s.end ? 15 : s.next ? 14 : 12, weight: .bold, ink: 0x121A28, maxWidth: 150, lines: 2,
                                           sides: s.end ? [.below, .above, .right, .left] : s.next ? [.right, .left, .above] : [.below, .above, .right, .left])
                m.importance = -1000 + (s.end ? 0 : s.next ? 1 : 2) + (focus == nil || focus == s.step ? 0 : 3)
            }
            out.append(m)
        }
        if z >= 13 {
            for s in parts.signs where box.contains(s.coordinate) {
                var m = MapMarker(id: "sign\(s.step)", coordinate: s.coordinate, icon: .board(s.label, noun: s.noun))
                m.band = .stops
                m.order = 1
                m.alpha = strength(s.step)
                m.spoken = s.label.isEmpty ? nil : "\(s.noun) \(s.label)"
                out.append(m)
            }
        }
        if z >= 14 {
            for (n, p) in parts.portals.enumerated() where box.contains(p.coordinate) {
                var m = MapMarker(id: "portal\(n)", coordinate: p.coordinate, icon: .portal)
                m.band = .journey
                m.order = 0.6
                m.alpha = strength(p.step)
                out.append(m)
            }
        }
        if z >= 14.5 {
            let every = ZoomCurve([(14.5, 18), (18, 30)]).value(at: z) * MapZoom.metresPerPoint(zoom: z, latitude: view.center.latitude)
            for l in parts.lines where l.kind == .walk || l.kind == .under {
                for a in JourneyMapParts.arrows(l.coordinates, every: every, in: box) {
                    var m = MapMarker(id: "arrow\(l.id).\(a.n)", coordinate: a.coordinate, icon: .arrow)
                    m.band = .journey
                    m.rotation = a.bearing
                    m.alpha = strength(l.step, a.share <= l.passed)
                    out.append(m)
                }
            }
        }
        if z >= 15, let door = parts.door {
            var m = MapMarker(id: "door", coordinate: door, icon: .door)
            m.band = .stops
            out.append(m)
        }
        if z >= 16 {
            for (n, l) in parts.levels.enumerated() where box.contains(l.coordinate) {
                var m = MapMarker(id: "level\(n)", coordinate: l.coordinate, icon: .level(l))
                m.band = .stops
                m.order = 0.5
                m.alpha = strength(l.step, l.done)
                m.spoken = Self.spoken(l)
                out.append(m)
            }
        }
        if let start = parts.start {
            var m = MapMarker(id: "start", coordinate: start, icon: .start)
            m.band = .stops
            m.order = 0.7
            m.spoken = String(localized: "Start")
            out.append(m)
        }
        if let via {
            var m = MapMarker(id: "via", coordinate: via.coordinate, icon: .pin(symbol: "smallcircle.filled.circle", fill: UIColor(Palette.navy), ink: .white, key: "via"))
            m.name = via.name
            m.nameStyle = MapNameStyle(size: 13, weight: .bold, maxWidth: 140, lines: 2, sides: [.below, .right, .left])
            m.importance = -1500
            out.append(m)
        }
        if let end = parts.end {
            var m = MapMarker(id: "end", coordinate: end, icon: .pin(symbol: "mappin", fill: UIColor(Palette.pin), ink: UIColor(Palette.onAccent), key: "end"))
            m.name = endName
            m.spoken = endName
            m.nameStyle = MapNameStyle(size: 13, weight: .bold, maxWidth: 140, lines: 2, sides: [.below, .right, .left])
            m.importance = -2000
            out.append(m)
        }
        surface.setMarkers(out)
    }

    private static func spoken(_ l: JourneyMapParts.Level) -> String {
        let way = switch l.way {
        case .stairs: String(localized: "Stairs")
        case .escalator: String(localized: "Escalator")
        case .lift: String(localized: "Lift")
        case .ramp: String(localized: "Ramp")
        }
        return l.up ? String(localized: "\(way) up to level \(l.level)") : String(localized: "\(way) down to level \(l.level)")
    }

    /// Shows a journey, or one step of it, in the free part of the map.
    static func fit(_ journey: Journey, app: AppModel, part: Int? = nil) {
        let segments = JourneyGeometry.segments(of: journey)
        let step = part.map { p in segments.filter { $0.index == p }.flatMap(\.coordinates) } ?? []
        // (the whole journey clear of the buttons at the side)
        if step.isEmpty { app.map.fit(segments.flatMap(\.coordinates), maxZoom: 17, padding: 72) } else { app.map.fit(step, maxZoom: 17) }
    }
}
