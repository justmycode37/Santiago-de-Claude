// LOGIC_TEST
import XCTest
@testable import Santiago

/// The trip as a slim line (apps/web/src/app/pill.ts `barLayout`).
final class TripLineTests: XCTestCase {
    private let ic = ShownLine(category: "IC", number: "8", operator: "SBB"), s3 = ShownLine(
        category: "S",
        number: "3",
        operator: "SBB"
    )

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
            if width >= 120 { XCTAssertTrue(
                zip(t.parts, s).allSatisfy { $1.to - $1.from >= ($0.line == nil ? 15.99 : 25.99) },
                "\(width)"
            ) }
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

    func testAShareOfItAsATime() {
        XCTAssertEqual(trip.time(at: 0), 240)
        XCTAssertEqual(trip.time(at: 0.5), 2310)
        XCTAssertEqual(trip.time(at: 1.4), 4380, "never past its end")
    }

    func testHowLateItArrives() {
        XCTAssertEqual(TripLine(departure: 0, arrival: 60, late: 3, rides: []).late, 3)
        XCTAssertEqual(trip.late, 0)
        XCTAssertEqual(TripLine(departure: 0, arrival: 60, late: -2, rides: []).late, 0, "early is not late")
    }
}
