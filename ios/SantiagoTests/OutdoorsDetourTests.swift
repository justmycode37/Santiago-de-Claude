import XCTest
@testable import Santiago

/// `JourneyStore.detour`: the journeys start or end elsewhere while an add-on covers the rest of the trip.
final class OutdoorsDetourTests: XCTestCase {
    private let valley = SportPoint(8, 46), top = SportPoint(8, 46.0178), away = SportPoint(7.44, 46.95)

    private func place(_ name: String, _ p: SportPoint) -> AppPlace { AppPlace(id: name, name: name, coordinate: p.coordinate, kind: .pin) }

    func testADetourIsOverWithItsTrip() {
        let app = AppModel(kante: KanteClient(baseURL: URL(string: "http://127.0.0.1:9")!)), j = app.journeys
        j.take(TripDetour(from: place("Valley", valley)))
        XCTAssertNil(j.detour, "no trip")
        app.from = place("Top", top)
        app.to = place("Bern", away)
        let detour = TripDetour(from: place("Valley", valley), leaving: Date(kante: Fx.noon))
        j.take(detour)
        XCTAssertEqual(j.detour, detour)
        j.plan(keepSelection: true)
        XCTAssertEqual(j.detour, detour)
        app.to = place("Zürich", SportPoint(8.54, 47.38))
        j.plan()
        XCTAssertNil(j.detour)
        j.clear()
    }

    /// The engine cannot be reached: the detour goes, and the whole trip is asked for.
    func testADetourThatFailsGivesTheWholeTripBack() async {
        let app = AppModel(kante: KanteClient(baseURL: URL(string: "http://127.0.0.1:9")!)), j = app.journeys
        app.from = place("Top", top)
        app.to = place("Bern", away)
        j.take(TripDetour(from: place("Valley", valley), leaving: Date(kante: Fx.noon)))
        for _ in 0..<500 {
            if case .failed = j.phase { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(j.detour)
        guard case .failed = j.phase else { return XCTFail("\(j.phase)") }
        j.clear()
    }
}
