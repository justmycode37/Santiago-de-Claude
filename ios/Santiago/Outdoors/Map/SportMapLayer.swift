import CoreLocation
import UIKit

/// A ski or bike add-on on the map: runs or trails in their colours, lifts, places to eat and (bikes) shops as dots, with names from near.
/// A tap on a lift or a place opens its card (src/extensions/sport-area.ts `buildSportLayers`).
final class SportMapLayer: MapLayer {
    private let app: AppModel, store: SportStore
    /// The ski map, for the bikes': it knows which of the lifts they share are closed. nil: this is the ski map.
    private let ski: SportStore?
    private weak var surface: MapSurface?
    /// Of the areas shown, each on its own: worked out once.
    private var parts: [ObjectIdentifier: SportMapParts] = [:]

    private var sport: Sport { store.sport }

    init(app: AppModel, store: SportStore, ski: SportStore? = nil) {
        self.app = app
        self.store = store
        self.ski = ski
    }

    /// What was read of the stores when something changed; the map's moves draw from it again.
    private struct Shown {
        var areas: [SportArea] = []
        /// What is drawn of each of them.
        var parts: [SportMapParts] = []
        var closed: [String: Set<Int>] = [:]
        /// Quieter while a way or a journey lies over it.
        var look = SportMapLook.full
        var open: OutdoorRoute?
        /// The area all of which is shown (`OutdoorRoute.whole`).
        var whole: String?
        /// The area whose card, or whose lift's or place's, is open: its roads are there too.
        var openArea: String?
    }
    private var shown = Shown()

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in self?.read() }
    }

    func detach() { surface = nil }
    func cameraSettled(_ viewport: MapViewport) { drawMarkers() }
    func themeChanged(_ theme: MapTheme) { drawLines(); drawMarkers() }

    private func read() {
        var now = Shown()
        if store.isOn {
            now.areas = store.inView
            if case .outdoor(let route) = app.path.last { now.open = route }
            now.look = SportMapLook(hasWay: store.isWayOnMap(app) && store.way?.route != nil, hasJourney: app.map.showsJourney, isOpen: now.open?.card == sport)
            now.openArea = now.open?.area(of: sport)
            now.whole = now.open?.whole(of: sport)
            // (it is there however far out the map must go for that, with all its trails: it comes first)
            if let id = now.whole, let a = store.loaded[id] { now.areas = [a] + now.areas.filter { $0 !== a } }
            if let lifts = (ski ?? store).lifts {
                for a in now.areas { now.closed[a.id] = ski.map { lifts.closed(in: a, asOf: $0.loaded.values) } ?? Set(a.lifts.indices.filter { lifts.isClosed(a.id, $0) }) }
            }
        }
        let ids = Set(now.areas.map(ObjectIdentifier.init))
        parts = parts.filter { ids.contains($0.key) }
        now.parts = SportMapParts.apart(now.areas.map { a in
            if let have = parts[ObjectIdentifier(a)] { return have }
            let new = SportMapParts(a)
            parts[ObjectIdentifier(a)] = new
            return new
        })
        shown = now
        drawLines()
        drawMarkers()
    }

    // MARK: Lines

    static let from = 10.0, wholeFrom = 8.0, places = 12.0, names = 14.0

    private func drawLines() {
        guard let surface else { return }
        let night = surface.theme.night, dim = shown.look.strength
        var out: [MapShape] = []
        for (a, p) in zip(shown.areas, shown.parts) {
            let from = ZoomSpan(from: shown.whole == a.id ? Self.wholeFrom : Self.from)
            if shown.openArea == a.id, !p.roads.isEmpty {
                out.append(MapShape(id: "\(a.id)|roads", geometry: .lines(p.roads), stroke: .init(sport.ink(nil), night: night),
                                    width: .init([(10, 0.5), (15, 1)]), alpha: 0.5 * dim, band: .lines, zooms: from, order: -2))
            }
            for w in p.ways {
                // (trails without a rating are paths: thinner)
                let faint = sport == .mtb && w.grade == nil
                out.append(MapShape(id: "\(a.id)|way\(w.grade ?? -1)", geometry: .lines(w.lines), stroke: .init(sport.ink(w.grade), night: night),
                                    width: faint ? .init([(10, 0.6), (15, 2)]) : .init([(10, 1.2), (15, 4)]), alpha: (faint ? 0.8 : 1) * dim,
                                    dash: sport.isDashed(w.grade) ? [2, 1.2] : nil, cap: sport.isDashed(w.grade) ? .butt : .round,
                                    band: .lines, zooms: from, order: Double(w.grade ?? -1)))
            }
            let closed = shown.closed[a.id] ?? []
            for isClosed in [false, true] {
                let lines = a.lifts.indices.filter { closed.contains($0) == isClosed }.map { a.lifts[$0].path.map(\.coordinate) }
                guard !lines.isEmpty else { continue }
                out.append(MapShape(id: "\(a.id)|lifts\(isClosed ? "-closed" : "")", geometry: .lines(lines), stroke: .init(.lift, night: night),
                                    width: .init([(10, 0.8), (15, 2)]), alpha: (isClosed ? 0.3 : 1) * dim, band: .lines, on: .rope, isClosed: isClosed, zooms: from, order: 20))
            }
            if case .lift(sport, a.id, let i, _) = shown.open, a.lifts.indices.contains(i) {
                out.append(MapShape(id: "\(a.id)|open", geometry: .line(a.lifts[i].path.map(\.coordinate)), stroke: UIColor(Palette.accent),
                                    width: .init([(10, 2.5), (15, 4)]), band: .lines, order: 21))
            }
        }
        surface.setShapes(out)
    }

    // MARK: Places, names

    /// They are drawn at their largest.
    private static let placeSize = ZoomCurve([(12, 6.0 / 9), (16, 1)])
    private static let nameStyle = MapNameStyle(size: 11, ink: SportInk.name.light, darkInk: SportInk.name.dark)

    private func drawMarkers() {
        guard let surface else { return }
        guard store.isOn, let view = surface.viewport else { surface.setMarkers([]); return }
        let z = view.zoom, box = SportBox(view.bounds.padded(0.15))
        var out: [MapMarker] = []
        let near = z >= Self.places - 0.5, named = z >= Self.names
        for (a, parts) in zip(shown.areas, shown.parts) {
            for (i, p) in a.places.enumerated() where near && box.contains(p.point) {
                var m = MapMarker(id: "place|\(a.id)|\(i)", coordinate: p.point.coordinate, icon: .dot(sport.placeInk(p.kind), radius: 7, ring: 2))
                m.name = named && shown.look != .underJourney ? p.name : nil
                m.spoken = p.name
                m.nameStyle = Self.nameStyle
                m.importance = 200
                m.band = .places
                m.order = 0.3
                m.zooms = .init(from: Self.places)
                m.scale = Self.placeSize
                m.alpha = shown.look.strength
                m.rank = .place
                out.append(m)
            }
            guard named, shown.look.hasNames else { continue }
            for n in parts.names where box.contains(n.at) {
                var m = MapMarker(id: "name|\(a.id)|\(n.text)|\(n.at.lon),\(n.at.lat)", coordinate: n.at.coordinate, icon: .nothing)
                m.name = n.text
                m.nameStyle = Self.nameStyle
                m.nameStyle.sides = [.above, .below, .right, .left]
                m.importance = 1000 - n.metres / 100
                m.band = .lines
                m.zooms = .init(from: Self.names)
                out.append(m)
            }
        }
        surface.setMarkers(out)
    }

    // MARK: Taps

    /// The lifts near the finger: they are drawn together, so the map cannot tell them apart.
    func hits(at point: CGPoint) -> [MapHit<String>] {
        guard let surface, store.isOn, surface.camera.zoom >= Self.from else { return [] }
        let at = SportPoint(surface.coordinate(at: point)), reach = MapTapPicker.reach * 2 * surface.camera.metresPerPoint / SportGeo.mPerDeg
        return shown.areas.flatMap { a -> [MapHit<String>] in
            guard a.box.contains(at, margin: reach) else { return [] }
            return a.lifts.enumerated().compactMap { i, l in
                guard SportGeo.beside(l.path, at).d < reach * SportGeo.mPerDeg * 2 else { return nil }
                let d = MapTapPicker.distance(point, toLine: l.path.map { surface.point(for: $0.coordinate) }) - 4
                return d <= MapTapPicker.reach ? MapHit(rank: .line, distance: max(0, d), target: "lift|\(a.id)|\(i)", centre: d + 4) : nil
            }
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let p = id.split(separator: "|").map(String.init)
        switch p.first {
        case "place" where p.count == 3:
            if let i = Int(p[2]), let at = store.place(i, in: p[1])?.point { app.open(.outdoor(.place(sport, p[1], i, at: at))) }
        case "lift" where p.count == 3: if let i = Int(p[2]) { app.open(.outdoor(.lift(sport, p[1], i, at: SportPoint(coordinate)))) }
        default: break
        }
    }
}

/// The way asked for: its options, the chosen one in the colours of its runs, and a dot where it ends.
final class SportWayLayer: MapLayer {
    private let app: AppModel, store: SportStore
    private weak var surface: MapSurface?
    /// The `fit` the map has moved for.
    private var fitted: Int?

    private var sport: Sport { store.sport }

    init(app: AppModel, store: SportStore) {
        self.app = app
        self.store = store
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in self?.draw() }
    }

    func detach() { surface = nil }
    func themeChanged(_ theme: MapTheme) { draw() }

    private func draw() {
        guard let surface else { return }
        let onMap = store.isWayOnMap(app), way = onMap ? store.way : nil, own = way != nil && store.isShown
        surface.setStops(own ? .edges : nil)
        surface.setShapes(way.map { shapes($0, night: surface.theme.night) } ?? [])
        surface.setMarkers(way.map { $0.route == nil ? [] : [end($0)] } ?? [])
        if !store.isShown { fitted = nil }
        if let way, own, way.route != nil, fitted != way.fit {
            fitted = way.fit
            let all = way.options.flatMap { $0.legs.flatMap { $0.path.map(\.coordinate) } }
            Task { [app] in
                try? await Task.sleep(for: .milliseconds(50)) // (its card is as high as it will be then)
                app.map.fit(all, maxZoom: 16)
            }
        }
    }

    private func shapes(_ way: SportStore.Way, night: Bool) -> [MapShape] {
        var out: [MapShape] = []
        for (n, r) in way.options.enumerated() where n != way.chosen {
            out.append(MapShape(id: "option|\(n)", geometry: .lines(r.legs.map { $0.path.map(\.coordinate) }), stroke: .init(SportInk(0x9A9AA0, dark: 0x8E8E93), night: night),
                                width: .init([(10, 4), (15, 8)]), alpha: 0.8, band: .journey, order: 10, rank: .line))
        }
        guard let r = way.route else { return out }
        out.append(MapShape(id: "halo", geometry: .lines(r.legs.map { $0.path.map(\.coordinate) }), stroke: .init(SportInk(0xFFFFFF, dark: 0x0B0D10), night: night),
                            width: .init([(10, 5.5), (15, 10)]), band: .journey, order: 11))
        let looks = Dictionary(grouping: r.legs) { l in l.kind == .walk ? "walk" : l.kind == .lift ? "lift" : "way\(l.grade ?? -1)" }
        for (look, legs) in looks.sorted(by: { $0.key < $1.key }) {
            // (the three greys: a lift is a whole line, a walk dots, a run or trail without a grade dashes)
            let first = legs[0], walk = first.kind == .walk, dashed = first.kind == .way && (first.grade == nil || sport.isDashed(first.grade))
            let ink = first.kind == .lift ? SportInk.lift : walk ? .walk : sport.ink(first.grade)
            out.append(MapShape(id: "leg|\(look)", geometry: .lines(legs.map { $0.path.map(\.coordinate) }), stroke: .init(ink, night: night),
                                width: .init([(10, 2.5), (15, 5)]), dash: walk ? [0.01, 1.75] : dashed ? [2, 1.2] : nil, cap: dashed ? .butt : .round, band: .journey, order: 12))
        }
        return out
    }

    private static let endSize = ZoomCurve([(10, 7.5 / 10.5), (16, 1)])

    private func end(_ way: SportStore.Way) -> MapMarker {
        var m = MapMarker(id: "end", coordinate: way.to.point.coordinate, icon: .dot(.end, radius: 8, ring: 2.5))
        m.band = .pins
        m.order = 0.5
        m.scale = Self.endSize
        return m
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let p = id.split(separator: "|")
        if p.first == "option", p.count == 2, let n = Int(p[1]) { store.choose(n) }
    }
}

extension UIColor {
    /// On the map: light ink on the dark map and on satellite pictures.
    convenience init(_ ink: SportInk, night: Bool) { self.init(hex: night ? ink.dark : ink.light) }
}

extension MapIcon {
    /// Holds a name and shows nothing itself.
    static let nothing = MapIcon(key: "nothing", size: CGSize(width: 2, height: 2)) { _, _, _ in }

    /// A dot with a ring in the ground's colour round it.
    static func dot(_ ink: SportInk, radius: CGFloat, ring: CGFloat) -> MapIcon {
        let r = radius + ring
        return MapIcon(key: "dot|\(ink.light)|\(radius)", size: CGSize(width: 2 * r, height: 2 * r)) { g, box, theme in
            let c = CGPoint(x: box.midX, y: box.midY)
            MapDraw.disc(g, c, r, theme.dark ? UIColor(hex: 0x1C1C1E) : .white)
            MapDraw.disc(g, c, radius, UIColor(ink, night: theme.dark))
        }
    }

    /// The start of a hike (a ring in the accent) and its end (the other way round).
    static func hikeEnd(start: Bool) -> MapIcon {
        MapIcon(key: "hike-\(start)", size: CGSize(width: 20, height: 20), bleed: 4) { g, r, _ in
            let c = CGPoint(x: r.midX, y: r.midY), ink = UIColor(hex: HikeMapLayer.ink)
            MapDraw.disc(g, c, 10, start ? ink : .white)
            MapDraw.disc(g, c, 7, start ? .white : ink)
        }
    }

    /// Where the finger is on the height profile.
    static let hikePoint = MapIcon(key: "hike-point", size: CGSize(width: 22, height: 22), bleed: 5) { g, r, _ in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.shadow(g, blur: 4) { MapDraw.disc(g, c, 11, UIColor(Palette.onAccent)) }
        MapDraw.disc(g, c, 8, UIColor(hex: HikeMapLayer.ink))
    }
}
