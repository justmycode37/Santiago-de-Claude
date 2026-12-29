import SwiftUI

/// The screen for each route, in the sheet over the map or as a page (`EnvironmentValues.page` says which).
struct SheetDestination: View {
    let route: SheetRoute
    @Environment(\.page) private var page

    var body: some View { screen.environment(\.route, route) }

    @ViewBuilder private var screen: some View {
        switch route {
        case .place(let place): PlaceSheet(place: place)
            .id(place.id) // (another place is another card, with nothing of the last one)
        case .journeys: if page == .map { JourneysScreen() } else { TimetablePage() }
        case .journeyDetail(let id): JourneyDetailScreen(journeyID: id)
            .id(id) // (the next one instead of one that is cancelled: from its top)
        case .tracking(let id): TrackingScreen(journeyID: id)
        case .departures(let stop): DeparturesScreen(stop: stop)
        case .events: EventsScreen()
        case .languageCourses: EventsScreen(topic: .language)
        case .event(let id): EventDetailScreen(eventID: id)
        case .station3D, .station3DWalk: EmptyView() // (over the whole screen: AppModel.open)
        case .addons: AddonsScreen()
        case .vehicle(let key): VehicleCardScreen(key: key)
        case .stations3D: StationsScreen()
        case .line: LineCardScreen()
        case .outdoor(let route): OutdoorDestination(route: route)
        case .explore(let list): ExploreListScreen(list: list)
        case .suggestion(let s): SuggestionScreen(suggestion: s)
        }
    }
}
