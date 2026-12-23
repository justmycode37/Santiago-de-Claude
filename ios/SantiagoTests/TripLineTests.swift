// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// The trip as a slim line (src/app/pill.ts `barLayout`).
final class TripLineTests: XCTestCase {
    private let ic = ShownLine(category: "IC", number: "8", operator: "SBB"), s3 = ShownLine(category: "S", number: "3", operator: "SBB")

    /// Walk 6 min, IC 30 min, change 10 min, S3 20 min, walk 3 min.
    private var trip: TripLine { TripLine(departure: 240, arrival: 4380, rides: [(ic, 600, 2400), (s3, 3000, 4200)]) }

    func testItsPartsFollowEachOther() {
        let t = trip
        XCTAssertEqual(t.parts.map { $0.line?.label ?? "-" }, ["-", "IC 8", "-", "S3", "-"])
        XCTAssertEqual(t.parts.map(\.start), [240, 600, 2400, 3000, 4200])
        XCTAssertEqual(t.parts.last?.end, 4380)
    }

    func testTheyFillTheLineAndTheShortOnesCanBeSeen() {
        let t = trip
        for width in [40.0, 120, 200, 600] {
            let s = t.spans(width: width)
            XCTAssertEqual(s.first?.from, 0)
            XCTAssertEqual(Double(s.last!.to), width, accuracy: 0.001)
            for (a, b) in zip(s, s.dropFirst()) { XCTAssertEqual(a.to, b.from) }
            if width >= 120 { XCTAssertTrue(zip(t.parts, s).allSatisfy { $1.to - $1.from >= ($0.line == nil ? 15.99 : 25.99) }, "\(width)") }
        }
        let wide = t.spans(width: 600).map { $0.to - $0.from }
        XCTAssertGreaterThan(wide[1], wide[3]) // (30 minutes are longer than 20)
    }

    func testAPlaceOnIt() {
        let t = trip, s = t.spans(width: 300)
        XCTAssertEqual(t.place(of: 0, in: s), 0)
        XCTAssertEqual(Double(t.place(of: 1500, in: s)), Double(s[1].from + s[1].to) / 2, accuracy: 0.001)
        XCTAssertEqual(t.place(of: 9999, in: s), s.last?.to)
        let along = stride(from: 200.0, through: 4500, by: 50).map { t.place(of: $0, in: s) }
        XCTAssertEqual(along, along.sorted())
    }

    /// A ride so late that the next has gone, a walk alone, and a last ride that arrives after the planned end.
    func testLateRidesAndWalksAlone() {
        let late = TripLine(departure: 0, arrival: 1000, rides: [(ic, 0, 900), (s3, 600, 1200)])
        XCTAssertEqual(late.parts.map(\.start), [0, 900, 900])
        XCTAssertEqual(late.arrival, 1200)
        let walk = TripLine(departure: 0, arrival: 600, rides: [])
        XCTAssertEqual(walk.parts.count, 1)
        XCTAssertEqual(walk.spans(width: 100), [.init(from: 0, to: 100)])
        XCTAssertEqual(walk.place(of: 300, in: walk.spans(width: 100)), 50)
    }

    // MARK: Where you are on it

    private func at(_ km: Double) -> CLLocationCoordinate2D { .init(latitude: 46.9 + km / 111.195, longitude: 7.4) }

    /// A walk of 10 minutes to a change without a way, then a ride of 4 km in 20 minutes, planned to arrive 3 minutes earlier.
    private var plan: TripPlan {
        var walk = TripStep(index: 0, kind: .walk, line: LiveLine([at(0), at(1)]))
        (walk.t0, walk.t1) = (0, 600)
        var change = TripStep(index: 1, kind: .change, line: LiveLine([at(1), at(1)]))
        (change.t0, change.t1) = (600, 900)
        var ride = TripStep(index: 2, kind: .ride, line: LiveLine([at(1), at(5)]))
        (ride.t0, ride.t1, ride.shown) = (900, 2100, ic)
        ride.stops = [TripStop(name: "A", station: "a", km: 0, dep: 900, aimedDep: 900, live: true, platform: "", position: at(1)),
                      TripStop(name: "B", station: "b", km: 4, arr: 2100, aimedArr: 1920, live: true, platform: "", position: at(5))]
        return TripPlan(steps: [walk, change, ride], destination: at(5), destinationName: "B")
    }

    func testTheTimeAPlaceStandsFor() {
        let p = plan
        func time(_ place: TripPlace?) -> Double { TripLine.time(of: place, on: p, now: 1234) }
        XCTAssertEqual(time(nil), 1234, "the clock, while nothing better is known")
        XCTAssertEqual(time(TripPlace(i: 9, kmIn: 0)), 1234)
        XCTAssertEqual(time(TripPlace(i: 0, kmIn: p.lens[0] / 2)), 300, accuracy: 0.01)
        XCTAssertEqual(time(TripPlace(i: 2, kmIn: p.lens[2] / 4)), 1200, accuracy: 0.01)
        XCTAssertEqual(time(TripPlace(i: 2, kmIn: 99)), 2100, "never past the end of its step")
        XCTAssertEqual(time(TripPlace(i: 1, kmIn: 0)), 900, "a change on the spot is over")
        XCTAssertEqual(time(TripPlace(i: 2, kmIn: 0, ended: true)), 2100)
    }

    func testAStepWithoutTimesGoesByTheClock() {
        var walk = TripStep(index: 0, kind: .walk, line: LiveLine([at(0), at(1)]))
        walk.t0 = 0
        XCTAssertEqual(TripLine.time(of: TripPlace(i: 0, kmIn: 0.5), on: TripPlan(steps: [walk], destination: nil, destinationName: ""), now: 77), 77)
    }

    func testHowLateItArrives() {
        XCTAssertEqual(TripLine(plan)?.late, 3)
        XCTAssertEqual(trip.late, 0)
        XCTAssertEqual(TripLine(departure: 0, arrival: 60, late: -2, rides: []).late, 0, "early is not late")
    }
}
