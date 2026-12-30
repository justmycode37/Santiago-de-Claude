// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyNotesTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    /// A then B by ride, with `walkS` s on foot between and the second ride leaving `spare` s after the walk ends.
    /// - Parameters:
    ///   - late: the first ride is heard to be so many seconds late, which `spare` counts already
    ///   - own: the station's own way takes so many seconds longer than the engine's walk, which `spare` counts already
    private func change(
        walkS: Int = 60,
        spare: Int,
        late: Int? = nil,
        own: Int = 0,
        planned: String? = nil,
        extra: [Kante_V1_JourneyAlert] = []
    ) -> Journey {
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(0))
        let m = Fx.call(2, "M", label: "2", arr: Fx.at(20, late ?? 0), aimedArr: Fx.at(20), live: late != nil)
        let depNext = Fx.at(20, walkS + spare + own + (late ?? 0))
        let m2 = Fx.call(1, "M", label: "5", dep: depNext, planned: planned)
        let z = Fx.call(2, "Z", label: "6", arr: Fx.at(50))
        var j = Journey(Fx.journey("c", [Fx.ride("t1", line: Fx.ic, headsign: "M", from: a, to: m),
                                         Fx.walk(.transfer, dep: Fx.at(20), arr: Fx.at(20, walkS), metres: 80),
                                         Fx.ride("t2", line: Fx.ic, headsign: "Z", from: m2, to: z)], alerts: extra))
        if own > 0, var w = j.parts[1].walk { w.durationS += Int32(own); j.setWalk(w, part: 1) }
        return j
    }
    /// What its row warns of. With the station's own way as long as the walk of its step.
    private func spares(_ j: Journey, extraMin: Int = 0) -> [Spare] {
        var t = JourneyTimeline(j, destination: "Home", extraMin: extraMin)
        if let w = j.parts[1].walk { t.steps[1].walkS = Double(w.durationS) }
        return t.rowSpares(now: 0)
    }
    private func notes(_ j: Journey, extraMin: Int = 0) -> JourneyNotes.RowNotes {
        JourneyNotes.rowNotes(j, spares: spares(j, extraMin: extraMin))
    }

    func testTheTimeToSpareIsTheGapLessTheWalk() {
        XCTAssertEqual(spares(change(walkS: 60, spare: 240)).map(\.seconds), [240])
        XCTAssertEqual(spares(change(walkS: 60, spare: 240)).first?.level, .ok)
        XCTAssertEqual(spares(change(spare: 90)).first?.level, .tight)
        XCTAssertEqual(
            spares(change(walkS: 180, spare: -59, late: 59)).first?.level,
            .tight,
            "some seconds less than the engine's own walk"
        )
        XCTAssertEqual(
            spares(change(walkS: 180, spare: -60, late: 60)).first?.level,
            .missed,
            "a minute less"
        )
        XCTAssertEqual(spares(change(walkS: 45, spare: -44)).first?.level, .tight)
        XCTAssertEqual(
            spares(change(walkS: 45, spare: -45)).first?.level,
            .missed,
            "no time at all, however short the walk"
        )
        XCTAssertEqual(spares(change(spare: 119)).first?.level, .tight)
        XCTAssertEqual(spares(change(spare: 120)).first?.level, .ok)
    }

    /// Zürich HB 41/42 to 14: 180 s, the engine's walk 180 s, the station's own way 191 s.
    func testAChangeThatOnlyOurOwnWalkIsTooLongForIsTight() {
        func level(late: Int? = nil, planned: String? = nil) -> [Spare] {
            spares(change(
                walkS: 180,
                spare: -11 - (late ?? 0),
                late: late,
                own: 11,
                planned: planned
            ))
        }
        XCTAssertEqual(level().map(\.seconds), [-11])
        XCTAssertEqual(level().first?.level, .tight, "nothing heard")
        XCTAssertEqual(level(late: 0).first?.level, .tight, "on time")
        XCTAssertEqual(level(late: 59).first?.level, .tight, "some seconds late")
        XCTAssertEqual(level(late: 60).map(\.seconds), [-71])
        XCTAssertEqual(level(late: 60).first?.level, .missed, "a minute late")
        XCTAssertEqual(level(planned: "9").first?.level, .missed, "another platform")
        XCTAssertEqual(level(planned: "5A-C").first?.level, .tight, "another sector of the same one")
        XCTAssertEqual(change(walkS: 180, spare: -11, own: 11).engineWalkS(before: 1), 180)
        XCTAssertNil(change(spare: 0).engineWalkS(before: 0))
    }

    func testAChangeWithLessThanTheExtraChangeTimeIsShort() {
        XCTAssertFalse(spares(change(spare: 300), extraMin: 3).first!.short)
        XCTAssertTrue(spares(change(spare: 150), extraMin: 3).first!.short)
        XCTAssertFalse(spares(change(spare: 150), extraMin: 0).first!.short)
    }

    func testTheSpareAtAWalkOfTheJourney() {
        let j = change(walkS: 90, spare: 200)
        XCTAssertEqual(JourneyNotes.spare(atPart: 1, in: j), 200)
        XCTAssertNil(JourneyNotes.spare(atPart: 0, in: Journey(Fx.direct("d", dep: 10))), "a ride is no change")
        XCTAssertNil(JourneyNotes.spare(atPart: 0, in: Journey(Fx.direct("d", dep: 10))))
    }

    func testTheSpareOfAChangeWithoutAWalkIsBetweenTheTwoRides() {
        // two rides, the second leaving 4 min after the first arrives, on the same platform: no walk part
        let a = Fx.call(1, "A", label: "1", dep: Fx.at(0)), m = Fx.call(2, "M", label: "2", arr: Fx.at(20))
        let m2 = Fx.call(1, "M", label: "2", dep: Fx.at(24)), z = Fx.call(2, "Z", label: "6", arr: Fx.at(50))
        let j = Journey(Fx.journey(
            "c",
            [
                Fx.ride("t1", line: Fx.ic, headsign: "M", from: a, to: m),
                Fx.ride("t2", line: Fx.ic, headsign: "Z", from: m2, to: z)
            ]
        ))
        XCTAssertEqual(j.parts.count, 2)
        XCTAssertEqual(JourneyNotes.spare(atPart: 1, in: j), 240, "the ride's index stands for the change before it")
        XCTAssertNil(JourneyNotes.spare(atPart: 0, in: j), "nothing before the first ride")
        // with a walk between, the second ride's index reaches back over it
        let w = change(walkS: 60, spare: 200)
        XCTAssertEqual(JourneyNotes.spare(atPart: 2, in: w), 200)
    }

    func testSpareText() {
        XCTAssertEqual(JourneyNotes.spareText(-1), "too late")
        XCTAssertEqual(JourneyNotes.spareText(30), "tight")
        XCTAssertEqual(JourneyNotes.spareText(60), "1 min to spare")
        XCTAssertEqual(JourneyNotes.spareText(185), "3 min to spare")
    }

    func testTheRowFlagsTheTightestChange() {
        XCTAssertNil(notes(change(spare: 400)).flag)
        XCTAssertEqual(notes(change(spare: 60)).flag, .tight)
        XCTAssertEqual(notes(change(walkS: 180, spare: -70, late: 70)).flag, .missed)
        XCTAssertEqual(notes(change(spare: -10, own: 10)).flag, .tight, "only our own walk is too long")
        let both = [
            Spare(-200, estimated: false, extraMin: 0, isAsPlanned: true),
            Spare(-10, estimated: false, extraMin: 0)
        ]
        XCTAssertEqual(both.map(\.level), [.tight, .missed])
        XCTAssertEqual(
            JourneyNotes.rowNotes(change(spare: 400), spares: both).flag,
            .missed,
            "the worst, not the shortest"
        )
        XCTAssertEqual(
            notes(change(spare: 150), extraMin: 3).flag,
            .tight,
            "less than the extra change time"
        )
        XCTAssertNil(JourneyNotes.rowNotes(change(spare: 400), spares: []).flag, "no change, no flag")
    }

    func testTheRowShowsTheMostSeriousAlertItDoesNotSayOtherwise() {
        let tight = Fx.alert(.tightChange, .warning)
        let info = Fx.alert(.other, .info, text: "info")
        let warn = Fx.alert(.other, .warning, text: "warn")
        let severe = Fx.alert(.delay, .severe, text: "severe")
        let longWalk = Fx.alert(.longWalk, .warning, leg: 0)
        let j = change(spare: 400, extra: [tight, info, warn, severe, longWalk])
        XCTAssertEqual(notes(j).alert?.text, "severe")
        XCTAssertEqual(notes(change(spare: 400, extra: [tight, info, longWalk])).alert, nil,
                       "a tight change, info and a long walk are said otherwise")
        // the first ride's changed platform is the row's platform
        let first = change(spare: 400, extra: [Fx.alert(.platformChange, .warning, leg: 0)])
        XCTAssertNil(notes(first).alert)
        // …but a later ride's is not
        let later = change(spare: 400, extra: [Fx.alert(.platformChange, .warning, leg: 2)])
        XCTAssertEqual(notes(later).alert?.kind, .platformChange)
    }

    func testTheSheetShowsWhatNoStepSaysByItself() {
        let j = change(spare: 400, extra: [Fx.alert(.tightChange), Fx.alert(.other, .warning, text: "Construction"),
                                           Fx.alert(.other, .info, text: "FYI"), Fx.alert(.cancelled, .severe),
                                           Fx.alert(.other, .severe, leg: 1, text: "about the walk")])
        XCTAssertEqual(
            JourneyNotes.topAlerts(j).map(\.text),
            ["Construction"],
            "not info, not said in place, not cancelled, not about a walk"
        )
        // the walk says its own
        XCTAssertEqual(JourneyNotes.walkAlerts(j, j.walks[0]).map(\.text), ["about the walk"])
    }

    func testWalkFeatures() {
        var w = Kante_V1_Walk()
        w.stairsUp = 30; w.stairsDown = 1; w.escalators = 2; w.lifts = 1
        XCTAssertEqual(JourneyNotes.walkFeatures(w), ["30 steps up", "1 step down", "2 escalators", "lift"])
        XCTAssertEqual(JourneyNotes.walkFeatures(Kante_V1_Walk()), [])
    }

    func testStepFreeIsSaidOnlyWhereItIsKnown() {
        var w = Kante_V1_Walk()
        w.stepFree = true
        XCTAssertFalse(JourneyNotes.isStepFree(w, stepFreeAsked: false), "no escalator or lift, step-free not asked")
        XCTAssertTrue(JourneyNotes.isStepFree(w, stepFreeAsked: true))
        w.lifts = 1
        XCTAssertTrue(JourneyNotes.isStepFree(w, stepFreeAsked: false))
        w.approximate = true
        XCTAssertFalse(JourneyNotes.isStepFree(w, stepFreeAsked: true), "part of it is a guess")
        XCTAssertTrue(JourneyNotes.stepFreeUnknown(w, stepFreeAsked: true))
        XCTAssertFalse(JourneyNotes.stepFreeUnknown(w, stepFreeAsked: false))
    }

    func testTheOfficialChangeTime() {
        XCTAssertEqual(
            JourneyNotes.officialShort(waitS: 200, officialMinS: 360),
            "Shorter than the official 6 min change time here"
        )
        XCTAssertEqual(JourneyNotes.officialShort(waitS: 360, officialMinS: 360), "")
        XCTAssertEqual(
            JourneyNotes.officialShort(waitS: 100, officialMinS: 330),
            "Shorter than the official 6 min change time here",
            "rounded up"
        )
        XCTAssertEqual(JourneyNotes.officialShort(waitS: nil, officialMinS: 360), "")
        XCTAssertEqual(JourneyNotes.officialShort(waitS: 10, officialMinS: 0), "")
    }

    func testEarlyText() {
        XCTAssertEqual(
            JourneyNotes.earlyText(walkArrival: Fx.at(0), rideDeparture: Fx.at(3, 20)),
            "to be there 3 min early"
        )
        XCTAssertEqual(JourneyNotes.earlyText(walkArrival: Fx.at(0), rideDeparture: Fx.at(0, 59)), "")
        XCTAssertEqual(JourneyNotes.earlyText(walkArrival: nil, rideDeparture: Fx.at(3)), "")
    }

    func testBoardingAccessWords() {
        XCTAssertEqual(JourneyNotes.access(.autonomous)?.text, "Step-free boarding")
        XCTAssertEqual(JourneyNotes.access(.autonomous)?.ok, true)
        XCTAssertEqual(JourneyNotes.access(.assistedOnNotice)?.text, "Boarding help must be booked ahead")
        XCTAssertEqual(JourneyNotes.access(.notAccessible)?.ok, false)
        XCTAssertNil(JourneyNotes.access(.unspecified))
    }

    func testWarnAboutTheMostUrgentBoardingStillNeeded() {
        var rides = change(spare: 90).rides
        rides[1].stops[0].quay.access = .notAccessible
        XCTAssertEqual(JourneyNotes.boardingNotice(rides)?.text, "Not wheelchair accessible · M")
        XCTAssertEqual(JourneyNotes.boardingNotice(rides)?.severe, true)
        rides[1].stops[0].skipped = true
        XCTAssertEqual(JourneyNotes.boardingNotice(rides)?.text, "Step-free boarding not confirmed · A")
        XCTAssertEqual(JourneyNotes.boardingNotice(rides)?.unknown, true)
        rides[0].stops[0].quay.access = .autonomous
        XCTAssertNil(JourneyNotes.boardingNotice(rides))
    }

    func testHeadwayText() {
        var leg = Fx.ride(
            "t",
            line: Fx.s3,
            headsign: "x",
            from: Fx.call(1, "A", label: "1", dep: Fx.at(0)),
            to: Fx.call(2, "B", label: "2", arr: Fx.at(5))
        ).rideLeg!
        XCTAssertEqual(JourneyNotes.headwayText(JourneyRide(legs: [leg])), "")
        leg.headwayS = 900
        XCTAssertEqual(
            JourneyNotes.headwayText(JourneyRide(legs: [leg])),
            "Runs about every 15 min; times are approximate"
        )
    }

    func testOtherWaysAndTheStopsAChangeAlsoWorksAt() {
        var leg = Fx.ride(
            "t",
            line: Fx.ic,
            headsign: "Z",
            from: Fx.call(1, "A", label: "1", dep: Fx.at(0)),
            to: Fx.call(2, "B", label: "2", arr: Fx.at(5))
        ).rideLeg!
        var way = Kante_V1_OtherWay()
        var other = Kante_V1_OtherRide()
        other.line = Fx.s3
        other.headsign = "Biel"
        other.board = Fx.call(1, "A", label: "3", dep: Fx.at(2))
        other.alight = Fx.call(2, "B", label: "4", arr: Fx.at(9))
        way.ride = other
        way.walkS = 120; way.dep = Fx.at(2); way.arr = Fx.at(9)
        var walkWay = Kante_V1_OtherWay()
        walkWay.walk = Kante_V1_OtherWalk()
        walkWay.walkS = 600
        leg.otherWays = [way, walkWay]
        let ways = JourneyNotes.otherWays(JourneyRide(legs: [leg]))
        XCTAssertEqual(ways.map(\.kind.hashValue), ways.map(\.kind.hashValue))
        XCTAssertEqual(ways.count, 2)
        XCTAssertEqual(ways[0].board, "A")
        XCTAssertEqual(ways[0].line?.label, "S3")
        XCTAssertEqual(ways[1].walkS, 600)
        // none for a ride you stay seated on
        let stay = JourneyRide(legs: [leg, leg])
        XCTAssertTrue(JourneyNotes.otherWays(stay).isEmpty)
        // the change works at two stops
        var planned = Kante_V1_ChangeStop(); planned.planned = true; planned.spareS = 120; planned.alight = Fx.call(
            1,
            "Olten",
            label: "1",
            arr: Fx.at(1)
        )
        var alt = Kante_V1_ChangeStop(); alt.spareS = 200; alt.alight = Fx.call(2, "Aarau", label: "2", arr: Fx.at(2))
        leg.changeStops = [planned, alt]
        XCTAssertEqual(
            JourneyNotes.otherChangeStops(JourneyRide(legs: [leg])).map { $0.alight.quay.stationName },
            ["Aarau"]
        )
        leg.changeStops = [planned]
        XCTAssertTrue(JourneyNotes.otherChangeStops(JourneyRide(legs: [leg])).isEmpty)
    }
}
