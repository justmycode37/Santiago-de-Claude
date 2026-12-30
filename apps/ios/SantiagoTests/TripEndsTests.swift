// LOGIC_TEST
import XCTest
@testable import Santiago

/// The trip's ends as the search sets them, and what is remembered of it (`choose`, `chooseTrip`, `startHere` of apps/web/src/app/trip-ends.ts).
final class TripEndsTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private final class Trip: TripHost {
        var from: AppPlace?, to: AppPlace?, resets = 0, isTripOpen = true
        func resetTime() {
            resets += 1
        }
    }
    private let trip = Trip()
    private lazy var history = SearchHistory(defaults: {
        let d = UserDefaults(suiteName: "trip-ends-tests")!
        d.removePersistentDomain(forName: "trip-ends-tests")
        return d
    }())
    private var ends: TripEnds { TripEnds(trip: trip, history: history) }
    private var remembered: [String] {
        history.recent(9).map { e in
            switch e.item {
            case .place(let p): p.title
            case .category(let c): c.label
            case .trip(let f, let t): "\(f.title) → \(t.title)"
            }
        }
    }

    private func place(_ name: String, _ lon: Double, _ kind: AppPlace.Kind = .address) -> AppPlace {
        AppPlace(id: name, name: name, coordinate: .init(latitude: 46.95, longitude: lon), kind: kind)
    }

    func testADestinationIsRememberedAndTheTripWithIt() {
        XCTAssertTrue(ends.choose(place("Bern", 7.44)))
        XCTAssertEqual(trip.to?.name, "Bern")
        XCTAssertEqual(remembered, ["Bern"], "from where you are is no trip to remember")
        XCTAssertEqual(trip.resets, 1, "the first destination leaves now")
        trip.from = place("Thun", 7.63)
        XCTAssertTrue(ends.choose(place("Olten", 7.90)))
        XCTAssertEqual(trip.resets, 1, "another destination keeps the time")
        XCTAssertEqual(Set(remembered), ["Bern", "Olten", "Thun → Olten"])
    }

    /// The trip is open on another page: a search here begins a new one.
    func testASearchOnAnotherPageBeginsANewTrip() {
        trip.from = place("Thun", 7.63)
        trip.to = place("Bern", 7.44)
        trip.isTripOpen = false
        XCTAssertTrue(ends.choose(place("Thun", 7.63)), "the old start is not this trip's")
        XCTAssertNil(trip.from)
        XCTAssertEqual(trip.to?.name, "Thun")
        XCTAssertEqual(trip.resets, 1, "leaving now, by no stop on the way")
        // a start alone is not a trip yet, and stays
        trip.from = place("Olten", 7.90)
        trip.to = nil
        XCTAssertTrue(ends.choose(place("Bern", 7.44)))
        XCTAssertEqual(trip.from?.name, "Olten")
    }

    func testARecentTripLeavesNowAndAddsNoPlace() {
        trip.to = place("Basel", 7.59)
        XCTAssertTrue(ends.choose(from: place("Bern", 7.44), to: place("Thun", 7.63)))
        XCTAssertEqual([trip.from?.name, trip.to?.name], ["Bern", "Thun"])
        XCTAssertEqual(trip.resets, 1)
        XCTAssertEqual(remembered, ["Bern → Thun"])
    }

    func testWhatIsOpenedFromOutsideStartsWhereYouAreNow() {
        (trip.from, trip.to) = (place("Thun", 7.63), place("Basel", 7.59))
        ends.startAfresh()
        XCTAssertNil(trip.from)
        XCTAssertEqual(trip.resets, 1)
        XCTAssertTrue(ends.choose(place("Dropped pin", 7.44, .pin)))
        XCTAssertEqual(remembered, [], "neither a pin nor the trip left behind")
    }

    func testAFieldKeepsTheTimeThatIsChosen() {
        XCTAssertTrue(ends.fill(start: false, with: place("Bern", 7.44)))
        XCTAssertTrue(ends.fill(start: true, with: place("Thun", 7.63)))
        XCTAssertEqual([trip.from?.name, trip.to?.name], ["Thun", "Bern"])
        XCTAssertEqual(Set(remembered), ["Bern", "Thun", "Thun → Bern"])
        XCTAssertFalse(ends.fill(start: true, with: place("Bern", 7.44)), "both ends at one spot")
        XCTAssertFalse(ends.fill(from: place("Bern", 7.44), to: place("Bern", 7.44)))
        XCTAssertEqual(trip.from?.name, "Thun")
        XCTAssertTrue(ends.fill(from: place("Olten", 7.90), to: place("Basel", 7.59)))
        XCTAssertEqual([trip.from?.name, trip.to?.name], ["Olten", "Basel"])
        XCTAssertEqual(trip.resets, 0)
    }

    func testTheWayBack() {
        let here = AppPlace.currentLocation(.init(latitude: 46.95, longitude: 7.30))
        (trip.from, trip.to) = (place("Bern", 7.44), place("Thun", 7.63))
        XCTAssertEqual(ends.swap(here: here), .trip)
        XCTAssertEqual([trip.from?.name, trip.to?.name], ["Thun", "Bern"])
        XCTAssertEqual(remembered, ["Thun → Bern"])
        XCTAssertEqual(trip.resets, 0, "the time stays")
        // from where you are, and back again
        (trip.from, trip.to) = (nil, place("Thun", 7.63))
        XCTAssertEqual(ends.swap(here: here), .trip)
        XCTAssertEqual([trip.from?.name, trip.to?.kind.rawValue], ["Thun", "currentLocation"])
        XCTAssertEqual(ends.swap(here: here), .trip)
        XCTAssertNil(trip.from, "from where you are now, not where you were")
        XCTAssertEqual(trip.to?.name, "Thun")
        XCTAssertEqual(remembered, ["Thun → Bern"], "where you are is no trip to remember")
        // nobody knows where you are: the destination is asked for
        XCTAssertEqual(ends.swap(here: nil), .asksDestination)
        XCTAssertEqual(trip.from?.name, "Thun")
        XCTAssertNil(trip.to)
        XCTAssertEqual(ends.swap(here: nil), .trip, "and back into the destination")
        XCTAssertNil(trip.from)
        XCTAssertEqual(trip.to?.name, "Thun")
        (trip.from, trip.to) = (place("Bern", 7.44), place("Bern", 7.44))
        XCTAssertEqual(ends.swap(here: here), .sameSpot)
    }

    func testBothEndsAtOneSpotAreRefused() {
        trip.from = place("Bern", 7.44)
        XCTAssertFalse(ends.choose(place("Bern again", 7.4401)))
        XCTAssertFalse(ends.choose(from: place("Thun", 7.63), to: place("Thun", 7.63)))
        XCTAssertNil(trip.to)
        XCTAssertEqual(trip.from?.name, "Bern")
        XCTAssertEqual(trip.resets, 0)
        XCTAssertEqual(remembered, [])
    }
}
