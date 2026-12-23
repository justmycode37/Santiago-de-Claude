import CoreLocation
import MapKit
import SwiftUI

/// The chosen journey on the map (src/app/journey-map.ts): rides along their rails and roads in the colour the line is
/// known by, walks as dots, their stops, the platform where each ride is boarded, a pin at the end. It is drawn while the sheet
/// shows the journeys, a journey or its tracking; the step the traveller looks at keeps its colour and the others fade, and
/// so does what lies behind them on the way.
final class JourneyMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore
    private var surface: MapSurface?
    private var parts: JourneyMapParts?
    private var focus: Int?
    private var endName = ""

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

    private var shown: Journey? {
        let open = app.path.contains { route in
            switch route {
            case .journeys, .journeyDetail, .tracking: return true
            default: return false
            }
        }
        return open ? app.journeys.selected : nil
    }

    private func read() {
        let journey = shown
        focus = app.journeys.focusedPart
        endName = app.journeys.plannedTo?.name ?? String(localized: "Destination")
        if let journey {
            var progress: JourneyMapParts.Progress?, rerouted: [Int: [CLLocationCoordinate2D]] = [:]
            if tracking.journeyID == journey.id {
                // (in steps of 10 m: the line behind you need not be drawn anew for less)
                progress = tracking.place.map { .init(step: $0.i, km: ($0.kmIn * 100).rounded() / 100) }
                rerouted = tracking.rerouted
            }
            parts = JourneyMapParts(journey, progress: progress, rerouted: rerouted)
        } else {
            parts = nil
        }
        surface?.setStops(parts != nil ? .edges : nil) // (the journey's own stops have the names)
        drawLines()
        drawMarkers()
    }

    private func drawLines() {
        guard let parts else { surface?.setShapes([]); return }
        var shapes: [MapShape] = []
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
            switch l.kind {
            case .ride:
                let bg = l.color?.bg ?? LineColors.fallbackNavy.bg
                if JourneyMapParts.edge(bg, dark: false) != nil || JourneyMapParts.edge(bg, dark: true) != nil {
                    add("edge", Self.edge(bg), .init([(10, 9), (17, 10.5)]), dim: 0.5, order: 1)
                }
                add("line", UIColor(hex: bg), .init([(10, 6.5), (17, 8)]), order: 2)
            // walks are dots, fainter below ground and where the way is only a guess
            case .walk: add("line", Self.walk, Self.dots, order: 4, dash: Self.apart)
            case .under: add("line", Self.walk, Self.dots, on: 0.5, order: 4, dash: Self.apart)
            case .guess: add("line", Self.walk, Self.dots, on: 0.6, order: 4, dash: Self.apart)
            case .covered: break
            }
        }
        surface?.setShapes(shapes)
    }

    /// The outline of a line that needs one, light and dark: one colour for each line, so that an unchanged outline is equal to the last one.
    private static func edge(_ bg: UInt32) -> UIColor {
        if let hit = edges[bg] { return hit }
        let c = UIColor { JourneyMapParts.edge(bg, dark: $0.userInterfaceStyle == .dark).map { UIColor(hex: $0) } ?? .clear }
        edges[bg] = c
        return c
    }
    private static var edges: [UInt32: UIColor] = [:]
    private static let walk = UIColor(Palette.walk), dots = ZoomCurve([(10, 3.5), (17, 6)]), apart = [0.01, 1.75]

    private func drawMarkers() {
        guard let surface else { return }
        guard let parts, let view = surface.viewport else { surface.setMarkers([]); return }
        let z = view.zoom, box = view.bounds.padded(0.2)
        var out: [MapMarker] = []
        func strength(_ step: Int, _ done: Bool = false, dim: Double = 0.4) -> Double { JourneyMapParts.strength(done: done, step: step, focus: focus, dim: dim) }

        for (n, s) in parts.stops.enumerated() where (s.next || z >= s.showAt) && box.contains(s.coordinate) {
            let radius = (ZoomCurve(s.end ? [(9, 4), (14, 5), (17, 5.5)] : [(9, 2), (14, 3), (17, 3.5)]).value(at: z) * 2).rounded() / 2
            var m = MapMarker(id: "stop\(n)", coordinate: s.coordinate, icon: .rideStop(s.color, radius: radius, stroke: s.end ? 2.5 : 2))
            m.band = .stops
            m.order = s.end ? 0.9 : s.next ? 0.8 : 0.4
            m.alpha = strength(s.step, s.done)
            m.spoken = s.name
            // (the pin at the end has the name of the stop it stands at)
            let hasPin = parts.end.map { LiveGeo.distM($0, s.coordinate) < 80 } ?? false
            if let name = s.name, !hasPin, !s.done, z >= 14 || s.end || s.next {
                m.name = name
                m.nameStyle = MapNameStyle(size: s.end ? 14 : s.next ? 13 : 12, weight: s.end || s.next ? .semibold : .medium, maxWidth: 150, lines: 2,
                                           sides: s.end ? [.below, .above, .right, .left] : s.next ? [.right, .left, .above] : [.below, .above, .right, .left])
                m.importance = -1000 + (s.end ? 0 : s.next ? 1 : 2) + (focus == nil || focus == s.step ? 0 : 3)
            }
            out.append(m)
        }
        if z >= 13 {
            for s in parts.signs where !s.label.isEmpty && box.contains(s.coordinate) {
                var m = MapMarker(id: "sign\(s.step)", coordinate: s.coordinate, icon: .board(s.label, noun: s.noun))
                m.band = .stops
                m.order = 1
                m.alpha = strength(s.step)
                m.spoken = "\(s.noun) \(s.label)"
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
        // (where you are there is already your dot)
        if let start = parts.start, app.location.location.map({ LiveGeo.distM($0.coordinate, start) > 60 }) ?? true {
            var m = MapMarker(id: "start", coordinate: start, icon: .start)
            m.band = .stops
            m.order = 0.7
            m.spoken = String(localized: "Start")
            out.append(m)
        }
        if let end = parts.end {
            var m = MapMarker(id: "end", coordinate: end, icon: .end)
            m.name = endName
            m.spoken = endName
            m.nameStyle = MapNameStyle(size: 13, weight: .semibold, maxWidth: 140, lines: 2, sides: [.below, .right, .left])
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
        app.map.fit(step.isEmpty ? segments.flatMap(\.coordinates) : step, maxZoom: 17)
    }
}
