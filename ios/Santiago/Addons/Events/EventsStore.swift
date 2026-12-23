import CoreLocation
import Foundation
import MapKit
import Observation

/// A venue on the map: one or several events at the same point.
nonisolated struct EventVenue: Identifiable, Hashable {
    var id: String
    var coordinate: CLLocationCoordinate2D
    /// Soonest-ending first.
    var events: [CommunityEvent]
    var first: CommunityEvent { events[0] }

    static func == (a: EventVenue, b: EventVenue) -> Bool { a.id == b.id && a.events.map(\.id) == b.events.map(\.id) }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// The community events: the bundled listings, which of them to show for the settings, and the venues to draw on the map.
@Observable
final class EventsStore {
    /// Every event, past ones included (`EventFilter` leaves those out).
    private(set) var all: [CommunityEvent] = []
    /// The venues the map draws now.
    private(set) var venues: [EventVenue] = []
    private(set) var zoom = 0.0

    @ObservationIgnored private var loaded = false

    init(events: [CommunityEvent]? = nil) {
        if let events { all = events; loaded = true }
    }

    /// Reads the bundled listings beside the main thread, for the map and the list.
    func load() async {
        guard !loaded else { return }
        let list = await Task.detached(priority: .userInitiated) { Self.bundled() }.value
        guard !loaded else { return }
        loaded = true
        all = list
    }

    /// Reads them now, when somebody asks before `load` is done.
    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        all = Self.bundled()
    }

    nonisolated private static func bundled() -> [CommunityEvent] {
        if let url = Bundle.main.url(forResource: "community-events", withExtension: "bin")
                ?? Bundle.main.url(forResource: "community-events", withExtension: "bin", subdirectory: "Data/Events"),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           let decoded = CommunityEvent.decodeBinary(data) {
            return decoded
        }
        guard let url = Bundle.main.url(forResource: "community-events", withExtension: "json"), let data = try? Data(contentsOf: url) else { return [] }
        return parse(data)
    }

    nonisolated static func parse(_ data: Data) -> [CommunityEvent] {
        if let binary = CommunityEvent.decodeBinary(data) { return binary }
        return (try? JSONDecoder().decode([CommunityEvent].self, from: data)) ?? []
    }

    /// The events matching "Events for you" (src/extensions/events `visibleEvents`).
    func visible(for settings: Settings, now: Date = AppClock.now) -> [CommunityEvent] {
        loadIfNeeded()
        return EventFilter.visible(all, tags: settings.eventTags, newcomer: settings.newcomer, now: now)
    }

    /// The events of a subject that are not over, whatever "Events for you" says.
    func about(_ topic: EventTopic, now: Date = AppClock.now) -> [CommunityEvent] {
        loadIfNeeded()
        return all.filter { topic.includes($0) && !$0.isOver(at: now) }
    }

    func event(id: String) -> CommunityEvent? {
        loadIfNeeded()
        return all.first { $0.id == id }
    }

    /// The events at the same point as `event`, soonest end first (the page lists them).
    func events(at event: CommunityEvent, now: Date = AppClock.now) -> [CommunityEvent] {
        loadIfNeeded()
        return all.filter { $0.pinKey == event.pinKey && EventFilter.matches($0, tags: [], now: now) }.sorted(by: Self.deadlineOrder)
    }

    /// Soonest end first; events without an end after those with one.
    nonisolated static func deadlineOrder(_ a: CommunityEvent, _ b: CommunityEvent) -> Bool {
        let (x, y) = (a.end ?? .distantFuture, b.end ?? .distantFuture)
        return x == y ? a.id < b.id : x < y
    }

    // MARK: On the map

    /// Cards on the map are spaced out like the web app's: where venues would crowd, those of support programmes and with
    /// the nearest deadline win.
    nonisolated private static let supportTags: Set<String> = ["newcomers", "language", "free-food", "blind-low-vision", "deaf", "wheelchair", "adaptive-sport"]

    nonisolated static func venueOrder(_ a: CommunityEvent, _ b: CommunityEvent) -> Bool {
        let (sa, sb) = (a.tags.contains { supportTags.contains($0) }, b.tags.contains { supportTags.contains($0) })
        if sa != sb { return sa }
        if (a.areaOnly == true) != (b.areaOnly == true) { return a.areaOnly != true }
        return deadlineOrder(a, b)
    }

    /// Chooses the venues to draw for what the map shows: those of "Events for you", or of a topic while its list is open.
    func update(region: MKCoordinateRegion?, zoom: Double, settings: Settings, enabled: Bool, topic: EventTopic? = nil,
                now: Date = AppClock.now) {
        guard enabled, let region, topic != nil || !settings.mapHidden.contains(MapGroup.events.rawValue),
              zoom >= PlaceLayout.minZoom else {
            if !venues.isEmpty { venues = [] }
            return
        }
        let box = GeoBox(center: region.center, latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta)
        let list = topic.map { about($0, now: now) } ?? visible(for: settings, now: now)
        venues = Self.venues(of: list, in: box, zoom: zoom, limit: topic == nil ? 60 : 6)
        self.zoom = zoom
    }

    /// The venues of the events inside the box, thinned so cards do not overlap; the events at a venue sorted by the
    /// order above. At close zoom a hidden neighbour's events are folded into the one that is shown.
    nonisolated static func venues(of events: [CommunityEvent], in box: GeoBox, zoom: Double, width: Double = 390, limit: Int = 60) -> [EventVenue] {
        var byPin: [String: [CommunityEvent]] = [:]
        for e in events where box.contains(lon: e.lon, lat: e.lat) { byPin[e.pinKey, default: []].append(e) }
        var venues = byPin.map { key, list -> EventVenue in
            let sorted = list.sorted(by: venueOrder)
            return EventVenue(id: key, coordinate: .init(latitude: sorted[0].lat, longitude: sorted[0].lon), events: sorted)
        }
        venues.sort { venueOrder($0.first, $1.first) || (!venueOrder($1.first, $0.first) && $0.id < $1.id) }
        let lonSpan = box.east - box.west
        guard lonSpan > 0 else { return [] }
        let pointsPerDegree = width / lonSpan
        let room = 44.0 // a marker's width plus a little air
        var shown: [(venue: EventVenue, x: Double, y: Double)] = []
        for v in venues {
            let x = (v.coordinate.longitude - box.west) * pointsPerDegree
            let y = (box.north - v.coordinate.latitude) * pointsPerDegree / max(cos(v.coordinate.latitude * .pi / 180), 0.2)
            if let i = shown.firstIndex(where: { abs($0.x - x) < room && abs($0.y - y) < room }) {
                // at the closest zoom keep even adjacent doors reachable from the event page
                if zoom >= 20 { shown[i].venue.events.append(contentsOf: v.events) }
                continue
            }
            if shown.count < limit { shown.append((v, x, y)) }
        }
        return shown.map(\.venue)
    }
}
