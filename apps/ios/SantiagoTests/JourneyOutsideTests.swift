// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

final class JourneyOutsideTests: XCTestCase {
    /// A journey: a walk of `walkS` s to a stop, a wait, then a ride; `stop` is the boarding point (sloid).
    private func journey(
        _ id: String,
        walkS: Int = 120,
        waitS: Int = 300,
        rideMin: Int = 20,
        quay: String = "q1",
        base: Int = 0,
        covered: [Kante_V1_Covered] = []
    ) -> Journey {
        let walkStart = Fx.at(base), walkEnd = Fx.at(base, walkS)
        var walk = Fx.walk(.access, dep: walkStart, arr: walkEnd, metres: 150)
        if !covered.isEmpty {
            walk.walk.geometry = Polyline.encode([
                .init(latitude: 46.95, longitude: 7.44),
                .init(latitude: 46.9505, longitude: 7.44),
                .init(latitude: 46.951, longitude: 7.44)
            ])
            walk.walk.covered = covered
        }
        let dep = Fx.at(base, walkS + waitS)
        let from = Fx.call(1, "A", label: "1", dep: dep, quay: quay)
        let to = Fx.call(2, "B", label: "2", arr: Fx.at(base, walkS + waitS + rideMin * 60))
        return Journey(Fx.journey(id, [walk, Fx.ride("t-\(id)", line: Fx.ic, headsign: "B", from: from, to: to)]))
    }

    private func shelter(_ q: [String: (Cover, Double?)]) -> Shelter {
        Shelter(covers: q)
    }

    func testWaitingAtAnOpenStopCountsAsOutsideAndRidingDoesNot() {
        let o = OutsideModel.outside(of: journey("a", walkS: 120, waitS: 300, rideMin: 20), shelter: .empty)
        XCTAssertEqual(o.secs, 120 + 300, accuracy: 0.001, "the walk in the open and the wait at an open stop")
        XCTAssertEqual(o.cost, 420, accuracy: 0.001)
        XCTAssertEqual(o.minutes, 7)
        XCTAssertEqual(o.waits.count, 1)
        XCTAssertEqual(o.waits[0].secs, 300, accuracy: 0.001)
    }

    func testARoofHalvesAndIndoorsAndUndergroundCostLess() {
        let j = journey("a", walkS: 0, waitS: 600, quay: "q1")
        XCTAssertEqual(OutsideModel.outside(of: j, shelter: shelter(["q1": (.roof, nil)])).cost, 300, accuracy: 0.001)
        XCTAssertEqual(OutsideModel.outside(of: j, shelter: shelter(["q1": (.under, nil)])).cost, 150, accuracy: 0.001)
        XCTAssertEqual(OutsideModel.outside(of: j, shelter: shelter(["q1": (.indoor, nil)])).cost, 0, accuracy: 0.001)
        // a roof is still outside in the minutes it counts
        XCTAssertEqual(OutsideModel.outside(of: j, shelter: shelter(["q1": (.roof, nil)])).secs, 600, accuracy: 0.001)
    }

    func testAStopTheDataSaysNothingAboutIsOpenAndTheStopsNumberStandsForItsPlatforms() {
        let s = shelter(["8507000": (.roof, 40)])
        XCTAssertEqual(s.cover(of: "ch:1:sloid:9999:0:7").0, .open, "a stop the data says nothing about is open")
        let t = shelter(["7000": (.roof, 40), "7000:0:7": (.indoor, nil)])
        XCTAssertEqual(t.cover(of: "ch:1:sloid:7000:0:7").0, .indoor)
        XCTAssertEqual(t.cover(of: "ch:1:sloid:7000:0:8").0, .roof, "the stop's, where the platform has none")
        XCTAssertEqual(t.cover(of: nil).0, .open)
    }

    func testALongWaitIsSpentInsideWhenAnIndoorSpaceIsNear() {
        // 10 min wait, 40 s walk to a waiting room: 2 × 40 + 60 s margin fit
        let s = shelter(["q1": (.open, 40)])
        let o = OutsideModel.outside(of: journey("a", walkS: 0, waitS: 600), shelter: s)
        XCTAssertTrue(o.waits[0].refuge)
        XCTAssertEqual(
            o.spans.filter { $0.cover == .indoor }.reduce(0) { $0 + $1.t1 - $1.t0 },
            600 - 40 - 40 - 60,
            accuracy: 0.001
        )
        XCTAssertEqual(o.secs, 40 + 40 + 60, accuracy: 0.001, "the walks there and back and the margin at the stop")
        // a short wait is waited at the stop
        XCTAssertFalse(OutsideModel.outside(of: journey("a", walkS: 0, waitS: 120), shelter: s).waits[0].refuge)
    }

    func testTheVehicleAlreadyAtTheStopIsWaitedIn() {
        // the train arrives at the stop 4 min before it leaves
        let from = Fx.call(1, "A", label: "1", arr: Fx.at(6), dep: Fx.at(10), quay: "q1")
        let to = Fx.call(2, "B", label: "2", arr: Fx.at(30))
        let j = Journey(Fx.journey(
            "a",
            [
                Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(2)),
                Fx.ride("t", line: Fx.ic, headsign: "B", from: from, to: to)
            ]
        ))
        let o = OutsideModel.outside(of: j, shelter: .empty)
        XCTAssertEqual(o.waits[0].secs, 4 * 60, accuracy: 0.001, "2 → 6 min outside, 6 → 10 min in the train")
        XCTAssertEqual(o.secs, 120 + 240, accuracy: 0.001)
    }

    func testAWalkIsOutsideExceptWhereItIsCoveredOrBelowTheStreet() {
        // two segments of equal length: the first under an arcade, the second in the open
        let arcade = Kante_V1_Covered.with { $0.kind = .arcade; $0.from = 0; $0.to = 1 }
        let o = OutsideModel.outside(of: journey("a", walkS: 200, waitS: 0, covered: [arcade]), shelter: .empty)
        XCTAssertEqual(o.spans.first?.cover, .roof)
        XCTAssertEqual(o.cost, 100 * 0.5 + 100, accuracy: 3)
        let indoors = Kante_V1_Covered.with { $0.kind = .indoors; $0.from = 0; $0.to = 2 }
        XCTAssertEqual(
            OutsideModel.outside(of: journey("a", walkS: 200, waitS: 0, covered: [indoors]), shelter: .empty).cost,
            0,
            accuracy: 0.001
        )
        // a guessed walk is in the open
        XCTAssertEqual(
            OutsideModel.walkSpans(Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(1), approximate: true).walk).first?.cover,
            .open
        )
    }

    func testAMissedChangeCostsItsChanceTimesTheWaitForTheNext() {
        XCTAssertEqual(OutsideModel.pMiss(0), 0.49)
        XCTAssertEqual(OutsideModel.pMiss(29), 0.49)
        XCTAssertEqual(OutsideModel.pMiss(30), 0.32)
        XCTAssertEqual(OutsideModel.pMiss(100), 0.2)
        XCTAssertEqual(OutsideModel.pMiss(300), 0.06)
        XCTAssertEqual(OutsideModel.pMiss(2000), 0.03)
        // a change with 1 min to spare at an open stop, an IC line (30 min headway)
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(0)), m = Fx.call(2, "M", label: "2", arr: Fx.at(20))
        let m2 = Fx.call(1, "M", label: "3", dep: Fx.at(21), quay: "q2"), z = Fx.call(
            2,
            "Z",
            label: "4",
            arr: Fx.at(50)
        )
        let j = Journey(Fx.journey(
            "c",
            [
                Fx.ride("t1", line: Fx.ic, headsign: "M", from: a, to: m),
                Fx.walk(.transfer, dep: Fx.at(20), arr: Fx.at(20, 30), metres: 30),
                Fx.ride("t2", line: Fx.ic, headsign: "Z", from: m2, to: z)
            ]
        ))
        let o = OutsideModel.outside(of: j, shelter: .empty)
        // 30 s to spare after the walk → the 30–59 s band: 0.32 × 1800 s
        XCTAssertEqual(o.riskS, 0.32 * 1800, accuracy: 0.001)
        XCTAssertEqual(o.riskCost, 0.32 * 1800, accuracy: 0.001)
    }

    func testTheHeadwayByMode() {
        func ride(_ line: Kante_V1_Line) -> JourneyRide {
            JourneyRide(legs: [Fx.ride(
                "t",
                line: line,
                headsign: "x",
                from: Fx.call(1, "A", label: "1", dep: Fx.at(0)),
                to: Fx.call(2, "B", label: "2", arr: Fx.at(5))
            ).rideLeg!])
        }
        XCTAssertEqual(OutsideModel.headway(ride(Fx.tram9)), 450)
        XCTAssertEqual(OutsideModel.headway(ride(Fx.line("10", category: "B", mode: .bus))), 600)
        XCTAssertEqual(OutsideModel.headway(ride(Fx.s3)), 900)
        XCTAssertEqual(OutsideModel.headway(ride(Fx.ic)), 1800)
    }

    // MARK: The choice

    func testTheJourneyWithTheLeastTimeOutsideWinsWhenItIsLittleLater() {
        // the quickest waits 10 min in the open; the other leaves 4 min later but waits indoors
        let quick = journey("quick", walkS: 120, waitS: 600, rideMin: 20, quay: "open")
        let warm = journey("warm", walkS: 120, waitS: 60, rideMin: 20, quay: "warm",
                           base: 12) // arrives 3 min later than quick
        let s = shelter(["warm": (.indoor, nil)])
        XCTAssertGreaterThan(warm.arr, quick.arr)
        let best = OutsideModel.pickLessOutside([quick, warm], fastest: quick, arriveBy: false, shelter: s)
        XCTAssertEqual(best.id, "warm")
        // …but not when it is more than 10 minutes later
        let late = journey("late", walkS: 120, waitS: 60, rideMin: 20, quay: "warm", base: 20)
        XCTAssertEqual(
            OutsideModel.pickLessOutside([quick, late], fastest: quick, arriveBy: false, shelter: s).id,
            "quick"
        )
    }

    func testTheQuickestStaysWhenNothingBeatsItsCost() {
        let a = journey("a"), b = journey("b", base: 5)
        XCTAssertEqual(OutsideModel.pickLessOutside([a, b], fastest: a, arriveBy: false, shelter: .empty).id, "a")
    }

    func testLessOutsideDecidesWhetherAJourneyBeatsAnother() {
        // b leaves no earlier and arrives no later than a, but keeps you far longer in the open
        let a = journey("a", walkS: 60, waitS: 60, rideMin: 40, quay: "warm", base: 0)
        let b = journey("b", walkS: 60, waitS: 600, rideMin: 20, quay: "open", base: 0)
        let s = shelter(["warm": (.indoor, nil)])
        var aa = a, bb = b
        aa.outside = OutsideModel.outside(of: a, shelter: s)
        bb.outside = OutsideModel.outside(of: b, shelter: s)
        // b leaves at the same time and arrives sooner: a is beaten
        XCTAssertEqual(JourneyPlanning.prune([aa, bb], lessOutside: false, shelter: s).map(\.id), ["b"])
        // with less outside on, b does not beat a: it is colder
        XCTAssertEqual(Set(JourneyPlanning.prune([aa, bb], lessOutside: true, shelter: s).map(\.id)), ["a", "b"])
    }

    func testTheShelterDataFileIsRead() throws {
        let json = #"{"date":"2026-12-07","s":"10 r17;248 o61;6742 0:1i;2986 r"}"#
        let s = try Shelter(json: Data(json.utf8))
        XCTAssertEqual(s.covers["258"]?.0, .open)
        XCTAssertEqual(s.covers["258"]?.1, 61)
        XCTAssertEqual(s.covers["10"]?.0, .roof)
        XCTAssertNil(s.covers["9986"]?.1)
        XCTAssertEqual(s.covers["7000:0:1"]?.0, .indoor)
    }

    func testTheBundledShelterFileIsRead() throws {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
        let s = try Shelter(json: Data(contentsOf: URL(fileURLWithPath: dir + "/Journey/journey-shelter.json")))
        XCTAssertGreaterThan(s.covers.count, 10_000)
    }

    func testCoverSaidToReachFarPastTheWalksEndCoversTheWalkAndNoMore() {
        let all = Kante_V1_Covered.with { $0.kind = .indoors; $0.from = 0; $0.to = .max }
        XCTAssertEqual(
            OutsideModel.outside(of: journey("a", walkS: 200, waitS: 0, covered: [all]), shelter: .empty).cost,
            0,
            accuracy: 0.001
        )
        let past = Kante_V1_Covered.with { $0.kind = .indoors; $0.from = 4_000_000_000; $0.to = .max }
        XCTAssertEqual(
            OutsideModel.outside(of: journey("a", walkS: 200, waitS: 0, covered: [past]), shelter: .empty).secs,
            200,
            accuracy: 0.001
        )
    }
}
