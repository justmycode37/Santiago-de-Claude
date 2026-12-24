import Foundation

/// A switch under "Events and places" in Settings (src/map-layers.ts GROUPS): `events` is the community events, the
/// others are groups of places. The raw values are the web app's keys, which `Settings.mapHidden` keeps.
nonisolated enum MapGroup: String, CaseIterable, Identifiable, Sendable {
    case events, toilets, water, health, help, food, shops, money, rest, access
    case transit, mobility, kids, learn, sport, culture, stay, faith, recycling, business

    var id: String { rawValue }

    /// The switches that are on at first on a device that has not chosen: the rest waits to be switched on.
    static let firstLayers: Set<MapGroup> = [.events, .toilets, .water]
    /// What a fresh `Settings.mapHidden` holds.
    static var defaultHidden: [String] { allCases.filter { !firstLayers.contains($0) }.map(\.rawValue) }
    /// The groups of places (every group but the events).
    static var placeGroups: [MapGroup] { allCases.filter { $0 != .events } }

    var label: String {
        switch self {
        case .events: return "Community events"
        case .toilets: return "Toilets"
        case .water: return "Drinking water"
        case .health: return "Health & emergency"
        case .help: return "Help & public services"
        case .food: return "Food & drink"
        case .shops: return "Shops & markets"
        case .money: return "Money"
        case .rest: return "Benches & shelter"
        case .access: return "Accessibility"
        case .transit: return "Tickets & stops"
        case .mobility: return "Bikes, cars & taxis"
        case .kids: return "Kids & families"
        case .learn: return "Schools & learning"
        case .sport: return "Sport & parks"
        case .culture: return "Sights & culture"
        case .stay: return "Places to stay"
        case .faith: return "Places of worship"
        case .recycling: return "Recycling"
        case .business: return "Other businesses"
        }
    }

    /// The small print under the switch's name.
    var note: String? {
        switch self {
        case .events: return "Filtered by “Events for you” below"
        case .water: return "Fountains, taps and showers"
        case .health: return "Pharmacies, doctors, hospitals, defibrillators"
        case .help: return "Social services, libraries, Wi-Fi, post, offices"
        case .food: return "Restaurants, cafés, food sharing"
        case .money: return "Cash machines, banks, money transfer"
        case .access: return "Lifts, disabled parking, tactile paving, sound signals"
        case .mobility: return "Bike share, parking, repair, car sharing, charging"
        case .kids: return "Playgrounds, daycare, kindergartens"
        case .culture: return "Museums, theatres, public art"
        default: return nil
        }
    }

    var glyph: String {
        switch self {
        case .events: return "calendar"
        case .toilets: return "wc"
        case .water: return "drop"
        case .health: return "cross"
        case .help: return "info"
        case .food: return "fork"
        case .shops: return "bag"
        case .money: return "cash"
        case .rest: return "bench"
        case .access: return "wheelchair"
        case .transit: return "ticket"
        case .mobility: return "bike"
        case .kids: return "swing"
        case .learn: return "school"
        case .sport: return "ball"
        case .culture: return "star"
        case .stay: return "bed"
        case .faith: return "worship"
        case .recycling: return "bin"
        case .business: return "briefcase"
        }
    }
}

extension Settings {
    /// Whether a group's icons are on the map.
    nonisolated func shows(_ group: MapGroup) -> Bool { !mapHidden.contains(group.rawValue) }

    nonisolated mutating func show(_ group: MapGroup, _ on: Bool) {
        let hidden = mapHidden.filter { $0 != group.rawValue } + (on ? [] : [group.rawValue])
        mapHidden = MapGroup.allCases.map(\.rawValue).filter(hidden.contains)
    }

    /// All or none of the groups of places; the events stay as they are.
    nonisolated mutating func showPlaces(_ on: Bool) { for group in MapGroup.placeGroups { show(group, on) } }
}

/// "Events and places": what the add-ons that are on put on the map while its button is on (src/app/overlays.ts).
nonisolated enum MapOverlays: Equatable, Sendable {
    case both, events, places

    init?(events: Bool, places: Bool) {
        guard events || places else { return nil }
        self = !places ? .events : !events ? .places : .both
    }

    var name: String {
        switch self {
        case .both: String(localized: "Events and places")
        case .events: String(localized: "Events")
        case .places: String(localized: "Places")
        }
    }

    private var nameInSentence: String {
        switch self {
        case .both: String(localized: "events and places")
        case .events: String(localized: "events")
        case .places: String(localized: "places")
        }
    }

    /// Why the map shows none though they were just switched on (`toggleOverlays`).
    /// - Parameter hidden: the groups switched off (`Settings.mapHidden`)
    func hint(showsTrip: Bool, hidden: [String], zoom: Double) -> String? {
        let isThere = MapGroup.allCases.contains { ($0 == .events ? self != .places : self != .events) && !hidden.contains($0.rawValue) }
        if showsTrip { return String(localized: "\(name) come back when you end the journey.") }
        if !isThere { return String(localized: "Nothing is switched on under “Events and places” in Settings.") }
        return zoom < PlaceLayout.minZoom ? String(localized: "Zoom into a town or neighbourhood to see \(nameInSentence).") : nil
    }
}
