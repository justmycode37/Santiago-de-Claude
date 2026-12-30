import Foundation

/// A switch under "Events and places" in Settings (apps/web/src/map-layers.ts GROUPS): `events` is the community events, the
/// others are groups of places. The raw values are the web app's keys, which `Settings.mapHidden` keeps.
nonisolated enum MapGroup: String, CaseIterable, Identifiable, Sendable {
    case events, toilets, water, health, help, food, shops, money, rest, access
    case transit, mobility, kids, learn, sport, culture, stay, faith, recycling, business

    var id: String { rawValue }

    /// The switches that are on at first on a device that has not chosen: the rest waits to be switched on.
    static let firstLayers: Set<MapGroup> = Set(StartupPolicy.visibleLayers.map { MapGroup(rawValue: $0)! })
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
    nonisolated func shows(_ group: MapGroup) -> Bool {
        !mapHidden.contains(group.rawValue)
    }

    nonisolated mutating func show(_ group: MapGroup, _ on: Bool) {
        let hidden = mapHidden.filter { $0 != group.rawValue } + (on ? [] : [group.rawValue])
        mapHidden = MapGroup.allCases.map(\.rawValue).filter(hidden.contains)
    }
}

/// Glyph names of the web app's icon set (apps/web/src/map-layers.ts GLYPHS) → SF Symbols. (Its star, for sights, is none here: a star saves a place.)
nonisolated enum PlaceGlyph {
    static func symbol(_ glyph: String) -> String {
        table[glyph] ?? "mappin"
    }

    /// …and back, for what has only a symbol. Outlined ones have the same glyph; one that has none is a pin.
    static func name(ofSymbol symbol: String) -> String {
        others[symbol] ?? names[symbol] ?? names[symbol + ".fill"] ?? "pin"
    }

    private static let names = Dictionary(table.map { ($1, $0) }) { a, b in min(a, b) }
    /// Symbols of the search and of events that no kind of place has.
    private static let others = [
        "building.2": "city", "mountain.2": "mountain", "water.waves": "waves", "leaf": "tree", "house": "home",
        "house.fill": "home", "dumbbell": "weights", "figure.run": "weights", "binoculars": "star", "eye": "star",
        "theatermasks": "star", "snowflake": "icecream", "tent": "shelter", "bubble.left": "people",
        "scalemass": "sign", "figure.stand.dress.line.vertical.figure": "wc",
    ]

    private static let table: [String: String] = [
        "calendar": "calendar", "wc": "toilet.fill", "drop": "drop.fill", "cross": "cross.fill",
        "hospital": "cross.case.fill",
        "aed": "bolt.heart.fill", "tooth": "mouth.fill", "phone": "phone.fill", "shield": "shield.fill", "info": "info",
        "people": "person.2.fill", "heart": "heart.fill", "building": "building.columns.fill", "book": "book.fill",
        "wifi": "wifi", "mail": "envelope.fill", "plug": "powerplug.fill", "lock": "lock.fill", "fork": "fork.knife",
        "cup": "cup.and.saucer.fill", "glass": "wineglass.fill", "icecream": "birthday.cake.fill", "bag": "bag.fill",
        "cart": "cart.fill", "stall": "storefront.fill", "cash": "banknote.fill", "bench": "chair.lounge.fill",
        "shelter": "house.lodge.fill", "wheelchair": "figure.roll", "elevator": "arrow.up.arrow.down",
        "tactile": "square.grid.3x3.fill", "sound": "speaker.wave.2.fill", "ticket": "ticket.fill", "bus": "bus.fill",
        "train": "tram.fill", "sign": "signpost.right.fill", "bike": "bicycle", "wrench": "wrench.fill",
        "car": "car.fill",
        "parking": "parkingsign", "bolt": "bolt.fill", "swing": "figure.and.child.holdinghands",
        "child": "figure.child",
        "school": "graduationcap.fill", "ball": "sportscourt.fill", "tree": "tree.fill", "swim": "figure.pool.swim",
        "star": "binoculars.fill", "brush": "paintbrush.fill", "bed": "bed.double.fill", "worship": "building.fill",
        "bin": "trash.fill", "briefcase": "briefcase.fill",
    ]
}

/// Why "Events and places" is on and the map shows none, in this order (apps/web/src/app/overlays.ts `toggleOverlays`).
nonisolated enum OverlayHint: Equatable {
    /// A trip is on show, which has the map to itself.
    case trip
    /// No kind of them is switched on.
    case noKind
    /// The map is too far out.
    case zoom

    /// - Parameters:
    ///   - hidden: the groups switched off (`Settings.mapHidden`)
    ///   - events, places: which of the two add-ons is on
    init?(showsTrip: Bool, hidden: [String], events: Bool, places: Bool, zoom: Double) {
        let isThere = MapGroup.allCases.contains { ($0 == .events ? events : places) && !hidden.contains($0.rawValue) }
        if showsTrip { self = .trip } else if !isThere { self = .noKind }
        else if zoom < PlaceLayout.minZoom { self = .zoom } else { return nil }
    }

    var text: String {
        switch self {
        case .trip: String(localized: "Events and places come back when you close the journey.")
        case .noKind: String(localized: "Nothing is switched on for events and places in Settings › Add-ons.")
        case .zoom: String(localized: "Zoom into a town or neighbourhood to see events and places.")
        }
    }
}
