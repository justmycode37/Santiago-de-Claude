import SwiftUI

/// A switch under "Events and places" in Settings (src/map-layers.ts GROUPS): `events` is the community events, the
/// others are groups of places. The raw values are the web app's keys, which `Settings.mapHidden` keeps.
enum MapGroup: String, CaseIterable, Identifiable, Sendable {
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
        case .events: return "Filtered by “Events for you”"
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

    var color: MapColor {
        switch self {
        case .events, .shops, .mobility, .culture, .stay: return .rose
        case .toilets, .water, .help, .access, .transit, .learn, .faith, .business: return .navy
        case .health, .food, .recycling: return .tang
        case .money, .rest, .kids, .sport: return .sun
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

/// One of the palette's four colours as the map layers use them.
enum MapColor: String, Sendable {
    case navy, rose, sun, tang

    var fill: Color {
        switch self {
        case .navy: return Palette.navy
        case .rose: return Palette.rose
        case .sun: return Palette.sun
        case .tang: return Palette.tang
        }
    }

    /// The glyph on the fill: navy on sun, white on the others.
    var ink: Color { self == .sun ? Color(hex: 0x344D77) : .white }
}

/// Glyph names of the web app's icon set (src/map-layers.ts GLYPHS) → SF Symbols.
enum PlaceGlyph {
    static func symbol(_ glyph: String) -> String {
        table[glyph] ?? "mappin"
    }

    private static let table: [String: String] = [
        "calendar": "calendar", "wc": "toilet.fill", "drop": "drop.fill", "cross": "cross.fill", "hospital": "cross.case.fill",
        "aed": "bolt.heart.fill", "tooth": "mouth.fill", "phone": "phone.fill", "shield": "shield.fill", "info": "info",
        "people": "person.2.fill", "heart": "heart.fill", "building": "building.columns.fill", "book": "book.fill",
        "wifi": "wifi", "mail": "envelope.fill", "plug": "powerplug.fill", "lock": "lock.fill", "fork": "fork.knife",
        "cup": "cup.and.saucer.fill", "glass": "wineglass.fill", "icecream": "birthday.cake.fill", "bag": "bag.fill",
        "cart": "cart.fill", "stall": "storefront.fill", "cash": "banknote.fill", "bench": "chair.lounge.fill",
        "shelter": "house.lodge.fill", "wheelchair": "figure.roll", "elevator": "arrow.up.arrow.down",
        "tactile": "square.grid.3x3.fill", "sound": "speaker.wave.2.fill", "ticket": "ticket.fill", "bus": "bus.fill",
        "train": "tram.fill", "sign": "signpost.right.fill", "bike": "bicycle", "wrench": "wrench.fill", "car": "car.fill",
        "parking": "parkingsign", "bolt": "bolt.fill", "swing": "figure.and.child.holdinghands", "child": "figure.child",
        "school": "graduationcap.fill", "ball": "sportscourt.fill", "tree": "tree.fill", "swim": "figure.pool.swim",
        "star": "star.fill", "brush": "paintbrush.fill", "bed": "bed.double.fill", "worship": "building.fill",
        "bin": "trash.fill", "briefcase": "briefcase.fill",
    ]
}
