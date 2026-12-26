import SwiftUI

/// The outdoor add-ons' screens in the sheet (`SheetRoute.outdoor`).
enum OutdoorRoute: Hashable {
    case area(Sport, String)
    /// An area, the lift's or place's index in its file, and where on the map its card stands.
    case lift(Sport, String, Int, at: SportPoint)
    case place(Sport, String, Int, at: SportPoint)
    /// The way asked for, or the add-on's part of a journey (`SportStore.way`).
    case way(Sport)
    /// "Ski day": the areas to choose from, or to which valley station of the one chosen, and when.
    case skiDay(String?)
    case hikes
    case hike(String)

    var spot: SheetRoute.Spot {
        switch self {
        case .area: .sheet(.place)
        case .lift(_, _, _, let at), .place(_, _, _, let at): .card(at.coordinate)
        case .way: .panel
        case .skiDay: .sheet(.skiDay)
        case .hikes, .hike: .sheet(.hikes)
        }
    }

    /// Whose area, lift or place it is the card of.
    var card: Sport? {
        switch self {
        case .area(let s, _), .lift(let s, _, _, _), .place(let s, _, _, _): return s
        case .way, .skiDay, .hikes, .hike: return nil
        }
    }

    /// The area it is the card of, or a day on skis in: all of it is on the map, however far out that must go.
    func whole(of sport: Sport) -> String? {
        switch self {
        case .area(sport, let id): return id
        case .skiDay(let id) where sport == .ski: return id
        default: return nil
        }
    }

    /// The area it is the card of, or of a lift or place in it.
    func area(of sport: Sport) -> String? {
        switch self {
        case .area(sport, let id), .lift(sport, let id, _, _), .place(sport, let id, _, _): return id
        default: return nil
        }
    }
}

extension SheetRoute {
    var isHike: Bool { if case .outdoor(.hike) = self { return true } else { return false } }
    var isSkiDay: Bool { if case .outdoor(.skiDay) = self { return true } else { return false } }
}

struct OutdoorDestination: View {
    let route: OutdoorRoute

    var body: some View {
        switch route {
        case .area(let sport, let id): SportAreaScreen(sport: sport, id: id)
        case .lift(let sport, let area, let i, _): SportLiftCard(sport: sport, areaID: area, index: i)
        case .place(let sport, let area, let i, _): SportPlaceCard(sport: sport, areaID: area, index: i)
        case .way(let sport): SportWayScreen(sport: sport)
        case .skiDay(let id): if let id { SkiDayScreen(id: id) } else { SkiAreasScreen() }
        case .hikes: HikesScreen()
        case .hike(let id): HikeScreen(id: id)
        }
    }
}

extension AppModel {
    /// Closes a card, and what was opened from it.
    func close(_ route: OutdoorRoute) { if let i = path.lastIndex(of: .outdoor(route)) { path.removeSubrange(i...) } }

    /// The head of a lift's or place's card was tapped: the area's card, in place of the last area's.
    func openArea(_ sport: Sport, _ id: String) {
        closeMapCard()
        guard path.last != .outdoor(.area(sport, id)) else { return }
        if case .outdoor(.area) = path.last { path.removeLast() }
        open(.outdoor(.area(sport, id)))
    }

    /// A way on skis or by bike to a place, on its screen.
    func openWay(_ store: SportStore, to end: SportStore.End) {
        if let i = path.lastIndex(of: .outdoor(.way(store.sport))) { path.removeSubrange((i + 1)...) } else { open(.outdoor(.way(store.sport))) }
        store.go(to: end)
    }

    /// A start for a way: the one shown is worked out again from there, else the map waits for a place to go to.
    func startWay(_ store: SportStore, at title: String, _ p: SportPoint) {
        let hadWay = store.way != nil && store.way?.trip == nil
        store.start(at: title, p)
        if hadWay, let i = path.lastIndex(of: .outdoor(.way(store.sport))) { path.removeSubrange((i + 1)...) } else if mapCard != nil { closeMapCard() } else { popToRoot() }
    }

    /// Whether the map's sheet shows a journey: an add-on's part of it is on the map then.
    var showsJourney: Bool {
        path.contains { route in
            switch route {
            case .journeys, .journeyDetail, .tracking: return true
            default: return false
            }
        }
    }
}

extension SportStore {
    /// The way is on the map: its card is open, or it is part of the journey on screen.
    func isWayOnMap(_ app: AppModel) -> Bool { isOn && way != nil && (isShown || (way?.trip != nil && app.showsJourney)) }
}

extension Color {
    /// As drawn on the sheet, light or dark.
    init(_ ink: SportInk) { self.init(light: ink.light, dark: ink.dark) }
}
