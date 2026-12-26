import Foundation
import Observation

/// "Ski day" as the search opens it (src/extensions/ski/day-sheet.ts): the ski areas to choose from, and the day in the one chosen
/// (`SkiDayStore`). Where from and when go along from one area to the next.
@Observable
final class SkiDays {
    /// What is typed in the list's search field.
    var query = ""
    /// The day in the area chosen last.
    private(set) var day: SkiDayStore?
    /// Where from, for the first area; nil: where you are.
    private var start: JourneyEnd?
    /// When, from the day before this one.
    @ObservationIgnored private var at: Date?
    /// Until they are there, the areas are found by their own names.
    private var stops: [SkiDay.NamedStop] = []
    private let ski: SportStore
    private let services: SkiDayStore.Services

    init(ski: SportStore, services: SkiDayStore.Services) { (self.ski, self.services) = (ski, services) }

    /// The list is opened: the start picked for the trip is the one here.
    func open(from place: JourneyEnd?) {
        day?.close()
        (start, at, query, day) = (place, day?.at ?? at, "", nil)
        if stops.isEmpty { Task { stops = await services.named() } }
    }

    /// The day in an area.
    func day(_ id: String) -> SkiDayStore? {
        if let day, day.areaID == id { return day }
        guard let lifts = ski.lifts else { return nil }
        day?.close()
        let new = SkiDayStore(id, from: from, at: day?.at ?? at, lifts: lifts, services: services)
        day = new
        return new
    }

    private var from: JourneyEnd? { if let day { day.from } else { start } }

    /// The areas to choose from, the nearest to the start, to you or to the middle of the map first.
    func areas(mapCentre: SportPoint) -> [(area: SportAreaInfo, km: Double)] {
        SkiDay.areas(ski.areas, named: query, near: from.map { SportPoint($0.coordinate) } ?? ski.position ?? mapCentre, stops: stops)
    }
}
