import CoreLocation
import UIKit

/// A ski or bike add-on on the map: runs or trails in their colours, lifts, places to eat and (bikes) shops, with names from near;
/// from further out a sign for each area. A tap on a lift, a place or a sign opens its card (apps/web/src/extensions/sport-area.ts
/// `buildSportLayers`).
final class SportMapLayer: MapLayer {
    private let app: AppModel, store: SportStore
    /// The ski map, for the bikes': it knows which of the lifts they share are closed. nil: this is the ski map.
    private let ski: SportStore?
    private weak var surface: MapSurface?
    /// Of the areas shown, each on its own: worked out once.
    private var parts: [ObjectIdentifier: SportMapParts] = [:]
    /// The signs at each step of the zoom, and the list they are of.
    private var signs: (areas: [SportAreaInfo], byStep: [Int: [SportAreaInfo]]) = ([], [:])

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
        var list: [SportAreaInfo] = []
        var closed: [String: Set<Int>] = [:]
        /// Quieter while a way or a journey lies over it.
        var look = SportMapLook.full
        var open: OutdoorRoute?
        /// The area whose card, or whose lift's or place's, is open: its roads are there too.
        var openArea: String?
    }
    private var shown = Shown()

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.observe { [weak self] in self?.read() }
    }

    func detach() {
        surface = nil
    }
    func cameraSettled(_ viewport: MapViewport) {
        drawMarkers()
    }
    func themeChanged(_ theme: MapTheme) {
        drawLines(); drawMarkers()
    }

    private func read() {
        var now = Shown()
        if store.isOn {
            now.areas = store.inView
            now.list = store.areas
            if case .outdoor(let route) = app.mapPath.last { now.open = route }
            now.look = SportMapLook(
                hasWay: store.isWayOnMap(app) && store.way?.route != nil,
                hasJourney: app.map.showsJourney,
                isOpen: now.open?.card == sport
            )
            now.openArea = now.open?.area(of: sport)
            // (the open area is there however far out the map must go to show it whole, with all its trails: it comes first)
            if case .area(sport, let id) = now.open,
               let a = store.loaded[id] { now.areas = [a] + now.areas.filter { $0 !== a } }
            if let lifts = (ski ?? store).lifts {
                for a in now
                    .areas
                {
                    now.closed[a.id] = ski
                        .map { lifts.closed(in: a, asOf: $0.loaded.values) } ??
                        Set(a.lifts.indices.filter { lifts.isClosed(
                            a.id,
                            $0
                        ) })
                }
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
        if signs.areas != now.list { signs = (now.list, [:]) }
        drawLines()
        drawMarkers()
    }

    // MARK: Lines

    static let from = 10.0, openFrom = 8.0, places = 13.2, names = 14.0

    private func drawLines() {
        guard let surface else { return }
        let night = surface.theme.night, dim = shown.look.lines
        var out: [MapShape] = []
        for (a, p) in zip(shown.areas, shown.parts) {
            let from = ZoomSpan(from: shown.open == .area(sport, a.id) ? Self.openFrom : Self.from)
            if shown.openArea == a.id, !p.roads.isEmpty {
                out.append(MapShape(
                    id: "\(a.id)|roads",
                    geometry: .lines(p.roads),
                    stroke: .init(sport.ink(nil), night: night),
                    width: .init([(10, 0.5), (15, 1)]),
                    alpha: 0.5 * dim,
                    band: .lines,
                    zooms: from,
                    order: -2
                ))
            }
            for w in p.ways {
                // (trails without a rating are paths: thinner)
                let faint = sport == .mtb && w.grade == nil
                out.append(MapShape(
                    id: "\(a.id)|way\(w.grade ?? -1)",
                    geometry: .lines(w.lines),
                    stroke: .init(sport.ink(w.grade), night: night),
                    width: faint ? .init([(10, 0.6), (15, 2)]) : .init([(10, 1.2), (15, 4)]),
                    alpha: (faint ? 0.8 : 1) * dim,
                    dash: sport.isDashed(w.grade) ? [2, 1.2] : nil,
                    cap: sport.isDashed(w.grade) ? .butt : .round,
                    band: .lines,
                    zooms: from,
                    order: Double(w.grade ?? -1)
                ))
            }
            let closed = shown.closed[a.id] ?? []
            for isClosed in [false, true] {
                let lines = a.lifts.indices.filter { closed.contains($0) == isClosed }
                    .map { a.lifts[$0].path.map(\.coordinate) }
                guard !lines.isEmpty else { continue }
                out.append(MapShape(
                    id: "\(a.id)|lifts\(isClosed ? "-closed" : "")",
                    geometry: .lines(lines),
                    stroke: .init(.lift, night: night),
                    width: .init([(10, 0.8), (15, 2)]),
                    alpha: (isClosed ? 0.3 : 1) * dim,
                    band: .lines,
                    on: .rope,
                    isClosed: isClosed,
                    zooms: from,
                    order: 20
                ))
            }
            if case .lift(sport, a.id, let i) = shown.open, a.lifts.indices.contains(i) {
                out.append(MapShape(
                    id: "\(a.id)|open",
                    geometry: .line(a.lifts[i].path.map(\.coordinate)),
                    stroke: UIColor(Palette.accent),
                    width: .init([(10, 2.5), (15, 4)]),
                    band: .lines,
                    order: 21
                ))
            }
        }
        surface.setShapes(out)
    }

    // MARK: Signs, places, names

    private func drawMarkers() {
        guard let surface else { return }
        guard store.isOn, let view = surface.viewport else { surface.setMarkers([]); return }
        let z = view.zoom, box = SportBox(view.bounds.padded(0.15))
        var out: [MapMarker] = []
        if z >= 8.4, z < 12.5 {
            for (n, a) in areaSigns(z).enumerated() where box.contains(a.box.center) {
                let isOpen = shown.open == .area(sport, a.id)
                var m = MapMarker(
                    id: "area|\(a.id)",
                    coordinate: a.box.center.coordinate,
                    icon: .sport(sport.symbol, isOpen: isOpen, size: 28)
                )
                m.name = shown.look.hasNames || isOpen ? a.shortName : nil
                m.spoken = a.shortName
                m.nameStyle = MapNameStyle(maxWidth: 110, lines: 2, sides: [.below, .above, .right, .left])
                m.importance = -500 + Double(n)
                m.band = .places
                m.order = 0.95
                m.zooms = .init(from: 8.5, to: 12.5)
                m.alpha = shown.look.areaSigns
                m.selected = isOpen
                m.rank = .place
                out.append(m)
            }
        }
        let near = z >= Self.places - 0.5, named = z >= Self.names
        for (a, parts) in zip(shown.areas, shown.parts) {
            for (i, p) in a.places.enumerated() where box.contains(p.point) {
                let isOpen = shown.open == .place(sport, a.id, i)
                guard near || isOpen else { continue }
                var m = MapMarker(id: "place|\(a.id)|\(i)", coordinate: p.point.coordinate,
                                  icon: .sport(sport.placeSymbol(p.kind), isOpen: isOpen, size: 22))
                m.name = (named && shown.look != .underJourney) || isOpen ? p.name : nil
                m.spoken = p.name
                m.importance = 200 + sport.placeRank(p.kind)
                m.band = .places
                m.order = 0.3
                m.zooms = .init(from: isOpen ? 0 : Self.places)
                m.alpha = isOpen ? 1 : shown.look.placeSigns
                m.selected = isOpen
                m.rank = .place
                out.append(m)
            }
            guard named, shown.look.hasNames else { continue }
            for n in parts.names where box.contains(n.at) {
                var m = MapMarker(
                    id: "name|\(a.id)|\(n.text)|\(n.at.lon),\(n.at.lat)",
                    coordinate: n.at.coordinate,
                    icon: .nothing
                )
                m.name = n.text
                m.nameStyle = MapNameStyle(
                    size: 11,
                    weight: .medium,
                    ink: SportInk.name.light,
                    darkInk: SportInk.name.dark,
                    sides: [.above, .below, .right, .left]
                )
                m.importance = 1000 - n.metres / 100
                m.band = .lines
                m.zooms = .init(from: Self.names)
                out.append(m)
            }
        }
        surface.setMarkers(out)
    }

    /// In steps of half a zoom: while the map is pinched the signs do not change places all the time.
    private func areaSigns(_ zoom: Double) -> [SportAreaInfo] {
        let step = Int((zoom * 2).rounded(.down))
        if let have = signs.byStep[step] { return have }
        let list = SportAreas.signs(signs.areas, zoom: Double(step) / 2)
        signs.byStep[step] = list
        return list
    }

    // MARK: Taps

    /// The lifts near the finger: they are drawn together, so the map cannot tell them apart.
    func hits(at point: CGPoint) -> [MapHit<String>] {
        guard let surface, store.isOn, surface.camera.zoom >= Self.from else { return [] }
        let at = SportPoint(surface.coordinate(at: point)),
            reach = MapTapPicker.reach * 2 * surface.camera.metresPerPoint / SportGeo.mPerDeg
        return shown.areas.flatMap { a -> [MapHit<String>] in
            guard a.box.contains(at, margin: reach) else { return [] }
            return a.lifts.enumerated().compactMap { i, l in
                guard SportGeo.beside(l.path, at).d < reach * SportGeo.mPerDeg * 2 else { return nil }
                let d = MapTapPicker.distance(point, toLine: l.path.map { surface.point(for: $0.coordinate) }) - 4
                return d <= MapTapPicker.reach ? MapHit(
                    rank: .line,
                    distance: max(0, d),
                    target: "lift|\(a.id)|\(i)",
                    centre: d + 4
                ) : nil
            }
        }
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let p = id.split(separator: "|").map(String.init)
        switch p.first {
        case "area" where p.count == 2: app.openCard(.area(sport, p[1]))
        case "place" where p.count == 3: if let i = Int(p[2]) { app.openCard(.place(sport, p[1], i)) }
        case "lift" where p.count == 3: if let i = Int(p[2]) { app.openCard(.lift(sport, p[1], i)) }
        default: break
        }
    }
}

/// The way asked for: its options, the chosen one in the colours of its runs, where it starts and ends.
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

    func detach() {
        surface = nil
    }
    func themeChanged(_ theme: MapTheme) {
        draw()
    }

    private func draw() {
        guard let surface else { return }
        let onMap = store.isWayOnMap(app), way = onMap ? store.way : nil, own = way != nil && store.isShown
        surface.setStops(own ? .edges : nil)
        surface.setShapes(way.map { shapes($0, night: surface.theme.night) } ?? [])
        surface.setMarkers(markers(way))
        if !store.isShown { fitted = nil }
        if let way, own, way.route != nil, fitted != way.fit {
            fitted = way.fit
            app.map.fit(
                way.options.flatMap { $0.legs.flatMap { $0.path.map(\.coordinate) } },
                maxZoom: 16,
                padding: Outdoors.mapPadding
            )
        }
    }

    private func shapes(_ way: SportStore.Way, night: Bool) -> [MapShape] {
        var out: [MapShape] = []
        for (n, r) in way.options.enumerated() where n != way.chosen {
            out.append(MapShape(
                id: "option|\(n)",
                geometry: .lines(r.legs.map { $0.path.map(\.coordinate) }),
                stroke: .init(SportInk(0x9A9AA0, dark: 0x8E8E93), night: night),
                width: .init([(10, 4), (15, 8)]),
                alpha: 0.8,
                band: .journey,
                order: 10,
                rank: .line
            ))
        }
        guard let r = way.route else { return out }
        out.append(MapShape(
            id: "halo",
            geometry: .lines(r.legs.map { $0.path.map(\.coordinate) }),
            stroke: .init(SportInk(0xFFFFFF, dark: 0x0B0D10), night: night),
            width: .init([(10, 5.5), (15, 10)]),
            band: .journey,
            order: 11
        ))
        let looks = Dictionary(grouping: r.legs) { l in
            l.kind == .walk ? "walk" : l.kind == .lift ? "lift" : "way\(l.grade ?? -1)"
        }
        for (look, legs) in looks.sorted(by: { $0.key < $1.key }) {
            // (the three greys: a lift is a whole line, a walk dots, a run or trail without a grade dashes)
            let first = legs[0], walk = first.kind == .walk,
                dashed = first.kind == .way && (first.grade == nil || sport.isDashed(first.grade))
            let ink = first.kind == .lift ? SportInk.lift : walk ? .walk : sport.ink(first.grade)
            out.append(MapShape(
                id: "leg|\(look)",
                geometry: .lines(legs.map { $0.path.map(\.coordinate) }),
                stroke: .init(ink, night: night),
                width: .init([(10, 2.5), (15, 5)]),
                dash: walk ? [0.01, 1.75] : dashed ? [2, 1.2] : nil,
                cap: dashed ? .butt : .round,
                band: .journey,
                order: 12
            ))
        }
        return out
    }

    private func markers(_ way: SportStore.Way?) -> [MapMarker] {
        var out: [MapMarker] = []
        func start(_ name: String?, _ p: SportPoint) {
            var m = MapMarker(id: "start", coordinate: p.coordinate, icon: .start)
            m.name = name
            m.nameStyle = MapNameStyle(
                size: 12,
                weight: .bold,
                maxWidth: 140,
                lines: 2,
                sides: [.below, .right, .left, .above]
            )
            m.importance = -900
            m.band = .pins
            m.order = 0.2
            out.append(m)
        }
        if let way, way.route != nil {
            // (your own position has its blue dot)
            if way.trip != .end, case .place(let name, let p)? = way.from { start(name, p) }
            if way.trip != .start {
                var m = MapMarker(id: "end", coordinate: way.to.point.coordinate, icon: .pin(symbol: sport.symbol))
                m.name = way.to.title
                m.nameStyle = MapNameStyle(
                    size: 13,
                    weight: .bold,
                    maxWidth: 140,
                    lines: 2,
                    sides: [.below, .right, .left]
                )
                m.importance = -1000
                m.band = .pins
                m.order = 0.5
                out.append(m)
            }
        } else if way == nil, store.isOn, case .place(let name, let p)? = store.picked {
            start(name, p)
        }
        return out
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        let p = id.split(separator: "|")
        if p.first == "option", p.count == 2, let n = Int(p[1]) { store.choose(n) }
    }
}

extension UIColor {
    /// On the map: light ink on the dark map and on satellite pictures.
    convenience init(_ ink: SportInk, night: Bool) {
        self.init(hex: night ? ink.dark : ink.light)
    }
}

extension MapIcon {
    /// Holds a name and shows nothing itself.
    static let nothing = MapIcon(key: "nothing", size: CGSize(width: 2, height: 2)) { _, _, _ in }

    /// An area or one of its places: a sign like the map's other places, the open one in the accent.
    static func sport(_ symbol: String, isOpen: Bool, size: CGFloat) -> MapIcon {
        .place(symbol: symbol, selected: isOpen, size: size)
    }

    /// The start of a hike (a ring in the accent) and its end (the other way round).
    static func hikeEnd(start: Bool) -> MapIcon {
        MapIcon(key: "hike-\(start)", size: CGSize(width: 18, height: 18), bleed: 4) { g, r, _ in
            let c = CGPoint(x: r.midX, y: r.midY), accent = UIColor(Palette.accent), ground = UIColor(Palette.onAccent)
            MapDraw.shadow(g) { MapDraw.disc(g, c, 9, start ? accent : ground) }
            MapDraw.disc(g, c, 6.5, start ? ground : accent)
        }
    }

    /// Where the finger is on the height profile.
    static let hikePoint = MapIcon(key: "hike-point", size: CGSize(width: 22, height: 22), bleed: 5) { g, r, _ in
        let c = CGPoint(x: r.midX, y: r.midY)
        MapDraw.shadow(g, blur: 4) { MapDraw.disc(g, c, 11, UIColor(Palette.onAccent)) }
        MapDraw.disc(g, c, 8, UIColor(Palette.accent))
    }
}
