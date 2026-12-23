import SwiftUI

/// The screen for each place the sheet can go. Each feature replaces its placeholder with its own view.
struct SheetDestination: View {
    let route: SheetRoute

    var body: some View {
        switch route {
        case .place(let place): PlaceSheet(place: place).id(place.id) // (another place is another card, with nothing of the last one)
        case .journeys: JourneysScreen()
        case .journeyDetail(let id): JourneyDetailScreen(journeyID: id)
        case .tracking(let id): TrackingScreen(journeyID: id)
        case .departures(let stop): DeparturesScreen(stop: stop)
        case .events: EventsScreen()
        case .languageCourses: EventsScreen(topic: .language)
        case .event(let id): EventDetailScreen(eventID: id)
        case .station3D(let id): Station3DScreen(stationID: id)
        case .station3DWalk(let request): Station3DScreen(request: request)
        case .addons: AddonsScreen()
        case .vehicle(let key): VehicleCardScreen(key: key)
        case .line: LineCardScreen()
        case .outdoor(let route): OutdoorDestination(route: route)
        }
    }
}
