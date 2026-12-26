// LOGIC_TEST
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

    /// `drawBarArt` of src/app/pill.ts.
    func testWhatIsDrawnOfIt() {
        let t = trip, art = t.art(width: 312), s = art.spans
        XCTAssertEqual([s.first?.from, s.last?.to], [6, 306])
        XCTAssertEqual(art.rides, [.init(part: 1, from: s[1].from + 4, to: s[1].to - 4), .init(part: 3, from: s[3].from + 4, to: s[3].to - 4)])
        XCTAssertEqual(art.stops, [s[1].from + 4, s[1].to - 4, s[3].from + 4, s[3].to - 4, 306], "a round end at each stop, and at the end")
        // each way between has a dot at least, and they are 8 apart around its middle (of the first and the last the free part's)
        for (n, middle) in [(0, (s[0].from + s[0].to) / 2 + 2), (2, (s[2].from + s[2].to) / 2), (4, (s[4].from + s[4].to) / 2 - 2)] {
            let dots = art.dots.filter { $0 > s[n].from && $0 < s[n].to }
            XCTAssertFalse(dots.isEmpty)
            XCTAssertEqual(Double(dots.reduce(0, +)) / Double(dots.count), Double(middle), accuracy: 0.001)
            for (a, b) in zip(dots, dots.dropFirst()) { XCTAssertEqual(Double(b - a), 8, accuracy: 0.001) }
        }
        // a ride alone fills it
        let one = TripLine(departure: 0, arrival: 600, rides: [(ic, 0, 600)]).art(width: 100)
        XCTAssertEqual(one.rides, [.init(part: 0, from: 6, to: 94)])
        XCTAssertEqual([one.stops, one.dots], [[94], []])
    }

    func testWhereTheTravellerIsOnIt() {
        let t = trip, art = t.art(width: 312)
        XCTAssertEqual([240, 4380].map { t.here(at: $0, in: art, width: 312) }, [0, 312], "at the edge before it, past it afterwards")
        XCTAssertEqual(Double(t.here(at: 1500, in: art, width: 312)), Double(art.spans[1].from + art.spans[1].to) / 2, accuracy: 0.001)
        XCTAssertEqual([240, 241, 4379, 4380].map { t.showsTraveller(at: $0, isByPosition: false) }, [false, true, true, false])
        XCTAssertEqual([240, 4380].map { t.showsTraveller(at: $0, isByPosition: true) }, [true, false], "with a position already at the start")
    }

    /// What `barTargets` of src/geom2d.ts answers for the same line.
    func testWhatIsTappedAsOneOnTheLine() {
        typealias T = TripLine.Target
        func targets(_ isRide: [Bool], _ widths: [CGFloat]) -> [T] {
            var x: CGFloat = 6
            let spans = widths.map { w in defer { x += w }; return TripLine.Span(from: x, to: x + w) }
            let rides = isRide.indices.filter { isRide[$0] }.map { (line: s3, start: Double($0) * 60, end: Double($0) * 60 + 60) }
            let line = TripLine(departure: 0, arrival: Double(isRide.count) * 60, rides: rides)
            XCTAssertEqual(line.parts.map { $0.line != nil }, isRide)
            return line.targets(in: spans, width: x + 6)
        }
        let way = false, ride = true
        // short ways go to the ride
        XCTAssertEqual(targets([way, ride, way], [17, 167, 17]), [T(from: 0, to: 213, isRide: true, parts: [1])])
        XCTAssertEqual(targets([way, ride, way, ride, way], [50, 60, 30, 70, 17]),
                       [T(from: 0, to: 56, isRide: false, parts: [0]), T(from: 56, to: 131, isRide: true, parts: [1]), T(from: 131, to: 239, isRide: true, parts: [3])])
        // short rides are one
        XCTAssertEqual(targets([way, ride, way, ride, way, ride, way], [17, 26, 16, 26, 16, 60, 17]),
                       [T(from: 0, to: 99, isRide: true, parts: [1, 3]), T(from: 99, to: 190, isRide: true, parts: [5])])
        // or take from the way that has more of it
        XCTAssertEqual(targets([way, ride, way], [90, 30, 60]),
                       [T(from: 0, to: 82, isRide: false, parts: [0]), T(from: 82, to: 126, isRide: true, parts: [1]), T(from: 126, to: 192, isRide: false, parts: [2])])
        XCTAssertEqual(targets([ride, way, ride], [26, 120, 30]),
                       [T(from: 0, to: 44, isRide: true, parts: [0]), T(from: 44, to: 144, isRide: false, parts: [1]), T(from: 144, to: 188, isRide: true, parts: [2])])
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
