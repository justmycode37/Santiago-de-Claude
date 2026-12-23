// LOGIC_TEST
import Testing
@testable import Santiago

/// How closely the position is asked for (docs/architecture.md, "The position and the battery").
struct LocationPlanTests {
    private func plan(_ tracking: GpsMode = .off, _ needs: Set<LocationNeed> = [], front: Bool = true, settled: Bool = true) -> LocationPlan {
        .of(tracking: tracking, needs: needs, isInFront: front, isSettled: settled)
    }

    @Test func littleIsAskedForWhileNothingNeedsMore() {
        #expect(plan() == LocationPlan(accuracy: .hundredMetres, filterM: 25))
        #expect(plan(settled: false) == LocationPlan(), "the first fix is as good as it can be")
        for need in [LocationNeed.map, .way, .camera, .measure] { #expect(plan(.off, [need]).accuracy == .best && plan(.off, [need]).filterM == nil) }
        #expect(plan(.off, [.compass]) == LocationPlan(accuracy: .hundredMetres, filterM: 25, compass: true))
    }

    @Test func outOfSightItRunsOnlyForAJourney() {
        #expect(!plan(.off, [.map, .way, .measure, .compass], front: false).runs)
        #expect(!plan(front: false, settled: false).runs)
        for mode in [GpsMode.coarse, .ride, .precise] { #expect(plan(mode, front: false).runs) }
        #expect(plan(.ride, front: false) == LocationPlan(accuracy: .tenMetres, filterM: 15) && plan(.coarse, front: false) == LocationPlan(accuracy: .kilometre, filterM: 500))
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
