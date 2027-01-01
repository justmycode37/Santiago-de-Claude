// LOGIC_TEST
import Testing
@testable import Santiago

/// How closely the position is asked for (docs/architecture.md, "The position and the battery").
struct LocationPlanTests {
    init() throws {
        try RulesDoor.open()
    }
    private func plan(
        _ tracking: GpsMode = .off,
        _ needs: Set<LocationNeed> = [],
        front: Bool = true,
        settled: Bool = true
    ) -> LocationPlan {
        .of(tracking: tracking, needs: needs, isInFront: front, isSettled: settled)
    }

    @Test func littleIsAskedForWhileNothingNeedsMore() {
        #expect(plan() == LocationPlan(accuracy: .hundredMetres, filterM: 25))
        #expect(plan(settled: false) == LocationPlan(), "the first fix is as good as it can be")
        for need in [LocationNeed.map, .way, .camera, .measure] { #expect(plan(.off, [need]).accuracy == .best && plan(
            .off,
            [need]
        ).filterM == nil) }
        #expect(plan(.off, [.compass]) == LocationPlan(accuracy: .hundredMetres, filterM: 25, compass: true))
    }

    /// Which vehicle they are in is told from good fixes, each as it comes, also from one that stands. Out of sight it is no reason to ask for any.
    @Test func inAVehicleGoodFixesAreAskedFor() {
        #expect(plan(.off, [.vehicle]) == LocationPlan(accuracy: .tenMetres))
        #expect(plan(.off, [.vehicle, .map]) == LocationPlan())
        #expect(!plan(.off, [.vehicle], front: false).runs)
    }

    @Test func outOfSightItRunsOnlyForAJourney() {
        #expect(!plan(.off, [.map, .way, .measure, .compass], front: false).runs)
        #expect(!plan(front: false, settled: false).runs)
        for mode in [GpsMode.coarse, .ride, .precise] { #expect(plan(mode, front: false).runs) }
        #expect(plan(.ride, front: false) == LocationPlan(accuracy: .tenMetres, spacing: .ride))
        #expect(plan(.coarse, front: false) == LocationPlan(accuracy: .hundredMetres, spacing: .coarse))
    }

    /// Since iOS 16.4 an app out of sight that filters by distance, or asks for a place coarser than 100 m, may be put to sleep: the trip would then
    /// not begin half an hour before its start. (`Accuracy` has nothing coarser.)
    @Test func iOSHasNoReasonToPutTheAppToSleep() {
        let needs: [LocationNeed] = [.map, .way, .camera, .measure, .record, .recordAtRest, .compass, .vehicle]
        let groups: [[LocationNeed]] = [[], needs] + needs.map { [$0] }
        for mode in [GpsMode.off, .coarse, .ride, .precise] {
            for some in groups {
                for settled in [true, false] {
                    let p = plan(mode, Set(some), front: false, settled: settled)
                    #expect(p.filterM == nil, "\(mode) \(some)")
                    #expect(p.runs == LocationPlan.goesOnUnseen(tracking: mode, needs: Set(some)), "\(mode) \(some)")
                }
            }
        }
    }

    /// At home, 45 minutes before the trip, a fix a second: one a minute is looked at.
    @Test func aPhoneThatLiesStillCostsLittle() {
        let home = LatLon(lat: 46.948, lon: 7.44)
        func looked(_ s: FixSpacing?, seconds: Int, _ at: (Int) -> LatLon) -> [Int] {
            var sieve = FixSieve()
            return (0 ..< seconds).filter { sieve.passes(at($0), time: 1000 + Double($0), s) }
        }
        #expect(looked(.coarse, seconds: 600) { _ in home } == Array(stride(from: 0, to: 600, by: 60)))
        #expect(looked(nil, seconds: 5) { _ in home } == [0, 1, 2, 3, 4], "each, where each is wanted")
        // a train that stands: before the trip would go on by the timetable
        #expect(looked(.ride, seconds: 60) { _ in
            home
        } == [0, 10, 20, 30, 40, 50] && FixSpacing.ride.seconds < 15, "the rules wait so long for a fix")
        // … at 5 m/s every 15 m, at 30 m/s each
        func east(_ v: Double)
            -> (Int) -> LatLon
        {
            { LatLon(lat: 46.948, lon: 7.44 + Double($0) * (v + 0.05) / 75_990) }
        }
        #expect(looked(.ride, seconds: 10, east(5)) == [0, 3, 6, 9] && looked(.ride, seconds: 4, east(30)) == [
            0,
            1,
            2,
            3
        ])
    }

    /// An old fix, or a clock that was set back, holds nothing up.
    @Test func afterABreakTheNextFixCounts() {
        var sieve = FixSieve()
        let at = LatLon(lat: 46.948, lon: 7.44)
        func passes(_ time: Double, _ s: FixSpacing?) -> Bool {
            sieve.passes(at, time: time, s)
        }
        #expect(passes(1000, .coarse) && !passes(1059, .coarse) && passes(1060, .coarse))
        #expect(passes(500, .coarse))
        #expect(!passes(505, .ride) && passes(505, nil), "back in front: each one")
    }

    /// A day on skis or a bike is a reason of its own, beside the journey's.
    @Test func aDayThatIsMeasuredGoesOnUnseen() {
        #expect(plan(.off, [.record], front: false) == LocationPlan(), "each fix, as good as it can be")
        #expect(
            plan(.off, [.recordAtRest], front: false) == LocationPlan(accuracy: .hundredMetres),
            "no filter: iOS keeps the app awake for the day to end"
        )
        for mode in [GpsMode.coarse, .precise] { #expect(
            plan(mode, [.record], front: false) == LocationPlan(),
            "whatever the journey needs"
        ) }
        #expect(
            plan(.ride, [.record], front: false) == plan(.ride, front: false),
            "on the train home nothing is measured"
        )
        #expect(
            plan(.coarse, [.recordAtRest], front: false) == LocationPlan(accuracy: .hundredMetres),
            "close enough to notice that you go on"
        )
        #expect(plan(.ride, [.recordAtRest], front: false) == plan(.ride, front: false))
        #expect(!plan(.off, [.record, .compass], front: false).compass)

        #expect(LocationPlan.goesOnUnseen(tracking: .off, needs: [.record]) && LocationPlan.goesOnUnseen(
            tracking: .off,
            needs: [.recordAtRest]
        ))
        #expect(LocationPlan.goesOnUnseen(tracking: .coarse, needs: []) && LocationPlan.goesOnUnseen(
            tracking: .ride,
            needs: [.record]
        ))
        #expect(!LocationPlan.goesOnUnseen(tracking: .off, needs: [.map, .way, .camera, .measure, .compass]))
    }

    @Test func theCompassRunsWhereItIsSeen() {
        #expect(plan(.precise, [.compass]).compass && plan(.off, [.camera]).compass)
        #expect(!plan(.precise, [.compass, .camera], front: false).compass && !plan(.precise, [.map, .way]).compass)
    }

    @Test func aGoodFixOrHalfAMinute() {
        #expect(LocationPlan.isSettled(accuracy: 12, waited: 1) && !LocationPlan.isSettled(accuracy: 65, waited: 1))
        #expect(LocationPlan.isSettled(accuracy: 65, waited: 31) && !LocationPlan.isSettled(accuracy: -1, waited: 1))
    }
}
