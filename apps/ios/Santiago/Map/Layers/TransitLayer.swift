import CoreLocation
import SwiftUI
import UIKit

/// A pin as the map's engine gets it. The fields are those of `Pin` in engine/rust/crates/map/src/transit/mod.rs.
nonisolated struct TransitPin: Encodable, Equatable, Sendable {
    var id: String
    var at: [Double]
    /// Its name on the map, and what VoiceOver says of it if that is more.
    var name = "", spoken = ""
    /// Of shared/map-glyphs.json.
    var glyph = ""
    /// Words for what it is, the last one in the app's language: a name that only says that gives way to others.
    var kinds: [String] = []
    var selected = false, movable = false
    /// So many events are there.
    var count = 0

    init(_ id: String, _ at: [Double], name: String = "") {
        (self.id, self.at, self.name) = (id, at, name)
    }
}

nonisolated extension CLLocationCoordinate2D {
    /// Longitude, latitude, as the engine has places.
    var pair: [Double] { [longitude, latitude] }
    init(pair: [Double]) {
        self.init(latitude: pair[1], longitude: pair[0])
    }
}

extension MapEngineView {
    /// One of the things the engine's layer of stops, pins and the route goes by. Each replaces what it was before; nil takes it away.
    func transit(_ key: String, _ value: (some Encodable)?) {
        guard let data = try? JSONEncoder().encode([key: value]) else { return }
        update(channel: "transit.\(key)", json: String(decoding: data, as: UTF8.self))
    }
}

/// The stops of Switzerland, the pins of a search, and the places and events of the add-ons. The map's engine chooses which of them are drawn, how, and which
/// one a finger means (engine/rust/crates/map/src/transit, docs/map-engine.md). Here is what they are, and what a tap on one opens.
final class TransitLayer: MapLayer {
    private let app: AppModel, stops: StopStore?, search: SearchStore, places: PlacesStore, events: EventsStore
    private weak var surface: MapSurface?
    /// Nothing is drawn on it: VoiceOver finds there what the engine shows.
    private var ground: MapGround?
    private var elements: [String: SpokenMark] = [:]
    /// What was found under a finger or is read by VoiceOver, by the ids the map has for it.
    private var known: [String: MapMark] = [:]

    init(app: AppModel, stops: StopStore?, search: SearchStore, places: PlacesStore, events: EventsStore) {
        (self.app, self.stops, self.search, self.places, self.events) = (app, stops, search, places, events)
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        ground = surface.ground(band: .stops)
        ground?.elements = { [weak self] in self?.spoken(in: $0) ?? [] }
        app.map.onLongPress(self) { [search] in search.dropPin(at: $0) }
        surface.observe { [weak self] in self?.sendStops() }
        surface.observe { [weak self] in self?.sendPins() }
        surface.observe { [weak self] in self?.sendPlaces() }
        surface.observe { [weak self] in self?.choose() }
        Task { [weak self] in
            await self?.stops?.load()
            guard let file = await Self.pack() else { return }
            self?.surface?.engine.transit("pack", file)
        }
    }

    @concurrent private nonisolated static func pack() async -> String? {
        PlatformStore.file()?.base64EncodedString()
    }

    func detach() {
        app.map.pickPoint = nil
        ground?.close()
        ground = nil
        guard let engine = surface?.engine else { return }
        for key in ["search", "places", "events"] { engine.transit(key, [TransitPin]()) }
        engine.transit("stops", Stops(mode: Stops.mode(.none)))
        surface = nil
    }

    // MARK: What there is

    private struct Stops: Encodable {
        var mode = "", open = "", platform = "", hidden: [String] = []
        static func mode(_ left: MapStops) -> String {
            switch left { case .all: "all"; case .edges: "edges"; case .none: "none" }
        }
    }

    private func sendStops() {
        var s = Stops(mode: Stops.mode(app.map.shownStops))
        // (a station of which one level is looked at has its own signs: `LevelsMapLayer`)
        if app.map.levels.level != nil { s.hidden = (app.map.levels.scene?.stops ?? []).sorted() }
        if let p = openPlace, p.id.hasPrefix(Self.stop) {
            (s.open, s.platform) = (String(p.id.dropFirst(Self.stop.count)), p.info?["platform"] ?? "")
        }
        surface?.engine.transit("stops", s)
        surface?.host.marksChanged()
    }
    private static let stop = "stop:"

    /// The place whose card or board is open.
    private var openPlace: AppPlace? {
        switch app.mapPath.last { case .departures(let p), .place(let p): p; default: nil }
    }

    private func sendPins() {
        // (while Home, Work or a place of the trip waits for a spot, a tap picks it)
        app.map.pickPoint = search.pickingOnMap == nil ? nil : { [search] in search.mapTapped($0) }
        let open = search.selectedID
        surface?.engine.transit("search", search.mapPins.map { r in
            var pin = TransitPin(r.id, r.coordinate.pair, name: r.title)
            (pin.glyph, pin.selected) = (PlaceGlyph.name(ofSymbol: r.icon.symbol), r.id == open)
            pin.kinds = r.category.map { [$0, OwnName.kind(word: $0).shown] } ?? []
            return pin
        })
        surface?.host.marksChanged()
    }

    private func sendPlaces() {
        let open = openPlace?.id, event: String? = if case .event(let id)? = app.mapPath.last { id } else { nil }
        surface?.engine.transit("places", places.shown.map { p in
            var pin = TransitPin(p.id, p.coordinate.pair, name: p.title)
            (pin.glyph, pin.selected) = (p.category.glyph, p.id == open)
            pin.kinds = [p.category.label, OwnName.kind(word: p.category.label).shown]
            return pin
        })
        surface?.engine.transit("events", events.venues.map { v in
            var pin = TransitPin(v.id, v.coordinate.pair, name: v.first.title)
            (pin.glyph, pin.count) = (PlaceGlyph.name(ofSymbol: v.first.cat.symbol), v.events.count)
            pin.selected = v.first.id == event
            return pin
        })
        surface?.host.marksChanged()
    }

    /// What is open comes out from under the sheet, and stays out.
    private func choose() {
        if let r = search.mapPins.first(where: { $0.id == search.selectedID }) {
            surface?.choose(r.id, at: r.coordinate)
        } else if case .event(let id)? = app.mapPath.last {
            surface?.choose(id, at: events.venues.first { $0.first.id == id }?.coordinate)
        } else if let p = openPlace, p.id.hasPrefix(Self.stop) || places.shown.contains(where: { $0.id == p.id }) {
            surface?.choose(p.id, at: p.coordinate)
        } else { surface?.choose(nil) }
    }

    // MARK: What is under a finger

    func hits(at point: CGPoint) -> [MapHit<String>] {
        guard let mark = surface?.mark(at: point), let rank = self.rank(of: mark) else { return [] }
        known[mark.key] = mark
        return [MapHit(
            rank: rank,
            distance: mark.distance ?? 0,
            target: mark.key,
            centre: hypot(point.x - mark.area.midX, point.y - mark.area.midY)
        )]
    }

    func marks() -> [MapMark] {
        let all = surface?.engineMarks() ?? []
        known = Dictionary(all.map { ($0.key, $0) }) { a, _ in a }
        return all
    }

    /// What a tap on it means next to others; nil: it cannot be tapped.
    private func rank(of mark: MapMark) -> MapTapRank? {
        mark.kind == .endpoint ? end(at: mark).map { _ in .pin } : mark.rank
    }
    /// The place of the trip a pin stands for. (Beside a followed journey the planner may have another trip's by now.)
    private func end(at mark: MapMark) -> AppPlace? {
        let place = switch mark.id {
        case "start": app.journeys.plannedFrom
        case "end": app.journeys.plannedTo
        case let id where id.hasPrefix("via"):
            // (`JourneyMapLayer.id`: which of the stops on the way it is)
            Int(id.dropFirst(3)).flatMap { i in
                app.journeys.vias.indices.contains(i) ? app.journeys.vias[i].place.place : nil
            }
        default: nil as AppPlace?
        }
        guard let place, GuidanceMath.distance(place.coordinate, mark.coordinate) < 25 else { return nil }
        return place
    }

    func tapped(_ id: String, at coordinate: CLLocationCoordinate2D) {
        guard let mark = known[id] else { return }
        switch mark.kind {
        case .stop:
            guard let stop = Int(mark.id).flatMap({ stops?.pack?.stop(uic: $0) }) else { return }
            open(stop.place(edge: mark.edge.flatMap { stop.edges.indices.contains($0) ? stop.edges[$0] : nil }))
        case .call:
            // (a stop of the journey: the board of its station)
            guard let stop = Station.uic(of: mark.id).flatMap(Int.init).flatMap({ stops?.pack?.stop(uic: $0) })
            else { return }
            open(stop.place(edge: stop.edges.first { !$0.ref.isEmpty && $0.ref == mark.platform }))
        case .search:
            if let r = search.pins.first(where: { $0.id == mark.id }) { search.select(r) }
        case .place:
            if let p = places.shown.first(where: { $0.id == mark.id }) {
                app.open(.place(p.appPlace(sources: places.sources)))
            }
        case .event:
            if let v = events.venues.first(where: { $0.id == mark.id }) { app.open(.event(v.first.id)) }
        case .zoom: surface?.host.nearer(coordinate)
        case .endpoint:
            guard let p = end(at: mark) else { return }
            if p.kind == .stop { open(p) } else { app.open(.place(p)) }
        case .change: break
        }
    }

    // MARK: VoiceOver

    private func spoken(in container: UIView) -> [UIAccessibilityElement] {
        var now: [String: SpokenMark] = [:]
        let all = marks().compactMap { m -> SpokenMark? in
            // (a ride's first stop and its board are two of one key)
            var key = m.key
            while now[key] != nil { key += "+" }
            guard !m.spoken.isEmpty else { return nil }
            let isTappable = self.rank(of: m) != nil
            let e = elements[key] ?? SpokenMark(accessibilityContainer: container)
            (e.mark, e.host, e.accessibilityLabel) = (m, surface?.host, m.spoken)
            e.accessibilityTraits = isTappable ? .button : .staticText
            e.activate = { [weak self] in
                guard let self, let surface, isTappable else { return false }
                known[m.key] = m
                surface.host.activated(m.key, of: surface, at: m.coordinate)
                return true
            }
            now[key] = e
            return e
        }
        elements = now
        return all
    }

    private final class SpokenMark: UIAccessibilityElement {
        var mark: MapMark?
        weak var host: MapHost?
        var activate: () -> Bool = { false }
        override var accessibilityFrame: CGRect {
            get {
                guard let mark, let host else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(
                    mark.nameArea.map(mark.area.union) ?? mark.area,
                    in: host.view
                )
            }
            set {}
        }
        override func accessibilityActivate() -> Bool {
            activate()
        }
    }

    private func open(_ place: AppPlace) {
        if case .departures? = app.path.last { app.path.removeLast() }
        app.open(.departures(place))
    }
}

/// What the engine shows of stops, pins and the journey (`Hit` in engine/rust/crates/map/src/transit/mod.rs).
nonisolated struct MapMark: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case stop, call, search, place, event, endpoint
        /// Stairs, a lift … of a walk.
        case change
        /// Several lie too close to each other to tell which one was meant.
        case zoom
    }
    var kind: Kind
    var id: String
    var at: [Double]
    var name: String
    /// What VoiceOver says.
    var spoken: String
    /// Which of a stop's edges, as in its file; nil: the stop itself.
    var edge: Int?
    var platform: String
    var movable: Bool
    /// Left, top, right, bottom, in points of the map's view: the mark, and its name while that is shown.
    var rect: [Double]
    var label: [Double]?
    /// Points from the finger.
    var distance: Double?

    /// (a ride may call twice at a station)
    var key: String { "\(kind.rawValue):\(id):\(edge.map(String.init) ?? platform):\(at)" }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(pair: at) }
    var area: CGRect { Self.box(rect) }
    var nameArea: CGRect? { label.map(Self.box) }
    private static func box(_ r: [Double]) -> CGRect {
        CGRect(x: r[0], y: r[1], width: r[2] - r[0], height: r[3] - r[1])
    }
    /// What a tap on it means next to others; nil: by itself it cannot be tapped.
    var rank: MapTapRank? {
        switch kind {
        case .stop, .call, .zoom: .stop
        case .search: .pin
        case .place, .event: .place
        case .endpoint, .change: nil
        }
    }
}

extension MapSurface {
    var engine: MapEngineView { host.view.engine }

    /// What the engine has at a point of the map.
    func mark(at p: CGPoint) -> MapMark? {
        engine.hit(channel: "transit", at: p).flatMap { try? JSONDecoder().decode(MapMark.self, from: Data($0.utf8)) }
    }
    /// All it showed in its last frame, the most important first.
    func engineMarks() -> [MapMark] {
        engine.hit(channel: "transit", at: CGPoint(x: -1, y: -1))
            .flatMap { try? JSONDecoder().decode([MapMark].self, from: Data($0.utf8)) } ?? []
    }
}
