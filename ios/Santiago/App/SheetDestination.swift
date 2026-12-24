import SwiftUI

/// The screen for each route, in the sheet over the map, on a card at its place, or as a page over everything (`SheetRoute` says which).
struct SheetDestination: View {
    let route: SheetRoute

    var body: some View { screen.environment(\.route, route) }

    @ViewBuilder private var screen: some View {
        switch route {
        case .place(let place): PlaceSheet(place: place).id(place.id) // (another place is another card, with nothing of the last one)
        case .journeys: JourneysScreen()
        case .journeyDetail(let id): JourneyDetailScreen(journeyID: id).id(id) // (the next one instead of one that is cancelled: from its top)
        case .tracking(let id): TrackingScreen(journeyID: id)
        case .departures(let stop): StopBoard(stop: stop)
        case .events: EventsScreen()
        case .languageCourses: EventsScreen(topic: .language)
        case .event(let id): EventDetailScreen(eventID: id)
        case .station3D, .station3DWalk: EmptyView() // (over the whole screen: AppModel.open)
        case .vehicle(let key): VehicleCardScreen(key: key)
        case .stations3D: StationsScreen()
        case .line: LineCardScreen()
        case .mapPlace(let place): MapPlaceCard(place: place)
        case .pinMenu(let place): PinMenu(place: place)
        case .outdoor(let route): OutdoorDestination(route: route)
        }
    }
}
