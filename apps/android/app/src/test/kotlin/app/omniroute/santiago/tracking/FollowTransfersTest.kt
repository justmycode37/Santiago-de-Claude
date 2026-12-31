package app.omniroute.santiago.tracking

import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import app.omniroute.santiago.transfers.StationTransfers
import app.omniroute.santiago.transfers.StreetRequests
import app.omniroute.santiago.transfers.directionsUnavailable
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.QuayPrecision
import kante.v1.Range
import kante.v1.WalkKind
import kante.v1.WalkRequest
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowTransfersTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val opts = PlanOptions.newBuilder().setWheelchair(true).setEscalators(false).setTransferMarginS(90).build()
    private val ride = TestTrips.ride()
    private val platform =
        ride.from.quay
            .toBuilder()
            .setLabel("12")
            .setId("Alpha:12")
            .setPos(TestTrips.north(TestTrips.stopA, 90.0).coord())
            .build()
    private val moved = ride.toBuilder().setFrom(ride.from.toBuilder().setQuay(platform).setPlannedLabel("B")).build()
    private val original = TestTrips.journey(moved)

    @Test
    fun hideOldInstructionsUntilAReplacementArrives() {
        val safe = FollowTransfers.hideMoved(original, 0, opts)
        assertEquals(original.legsCount, safe.legsCount)
        assertEquals(original.getLegs(1), safe.getLegs(1))
        assertEquals(original.getLegs(2), safe.getLegs(2))
        assertEquals(0, FollowTransfers.firstPathChange(original, safe))
        assertEquals(0, safe.alertsList.single().leg)
        assertEquals(PLATFORM_CHANGED, safe.alertsList.single().text)
        val w = safe.getLegs(0).walk
        assertEquals(platform, w.to.quay)
        assertEquals(platform.pos, w.to.pos)
        assertTrue(w.directionsUnavailable)
        assertEquals(WalkKind.WALK_KIND_ACCESS, w.kind)
        assertFalse(w.hasSlackS())
        val now = (TestTrips.T + 80) * 1000
        val state = describe(TestTrips.model(safe), Tracker(), null, now, Extras())
        assertNull(state.walk)
        assertNull(state.legEndMs)
        assertEquals(moved.from.depMs(), state.nextDepMs)
        assertTrue(FollowText.body(state, now, { it }).contains("12"))
        assertSame(safe, FollowTransfers.hideMoved(safe, 0, opts))
    }

    @Test
    fun completedWalkAndDelayAloneKeepTheirPaths() {
        assertSame(original, FollowTransfers.hideMoved(original, 1, opts))
        val delayed = TestTrips.journey(TestTrips.ride(depOffset = 120))
        assertSame(delayed, FollowTransfers.hideMoved(delayed, 0, opts))
        val retimed =
            delayed
                .toBuilder()
                .setLegs(
                    0,
                    Leg.newBuilder()
                        .setWalk(
                            TestTrips.access().toBuilder().setDurationS(150).setSlackS(30),
                        ),
                )
                .build()
        assertNull(FollowTransfers.firstPathChange(delayed, retimed))
        assertTrue(FollowTransfers.canApply(delayed, retimed, 0, emptySet()))
        assertFalse(FollowTransfers.canApply(delayed, retimed, 1, emptySet()))
    }

    @Test
    fun backgroundWorkCannotChangeAnExistingRideOrInsertALeg() {
        val safe = FollowTransfers.hideMoved(original, 0, opts)
        val legsChanged = safe.toBuilder().addLegs(Leg.newBuilder().setWalk(TestTrips.egress())).build()
        val rideChanged = safe.toBuilder().setLegs(1, Leg.newBuilder().setRide(ride)).build()
        assertFalse(FollowTransfers.canApply(safe, legsChanged, 0, emptySet()))
        assertFalse(FollowTransfers.canApply(safe, rideChanged, 0, emptySet()))
        assertFalse(FollowTransfers.canApply(safe, original, 0, emptySet()))
        assertFalse(FollowTransfers.canApply(safe, safe.toBuilder().setId("other").build(), 0, emptySet()))
    }

    @Test
    fun replacementUsesOriginalMoveAndCurrentAccessibilityOptions() = runBlocking {
        val safe = FollowTransfers.hideMoved(original, 0, opts)
        var request: WalkRequest? = null
        val streets =
            StreetRequests(liveOnly = true) { query ->
                request = query
                val points = TestTrips.line(TestTrips.walkStart, platform.pos.ll(), 4)
                TestTrips.access()
                    .toBuilder()
                    .setDistanceM(310)
                    .setDurationS(240)
                    .setStepFree(true)
                    .setGeometry(TestTrips.encode(points))
                    .setNetwork(Range.newBuilder().setFrom(0).setTo(4))
                    .addAllLevels(points.map { Floor.newBuilder().setLevel(0f).build() })
                    .setTo(TestTrips.access().to.toBuilder().setQuay(platform).setPos(platform.pos))
                    .build()
            }
        val transfers = StationTransfers(emptyMap(), streets) { null }
        val result = transfers.refine(original, opts, allowInsert = false, firstLeg = 0)
        assertEquals(opts, request?.options)
        assertEquals(platform.id, request?.to?.quay)
        assertEquals(310, result.getLegs(0).walk.distanceM)
        assertFalse(result.getLegs(0).walk.directionsUnavailable)
        assertTrue(FollowTransfers.canApply(safe, result, 0, emptySet()))
        assertFalse(FollowTransfers.canApply(safe, result, 0, setOf(0)))
        assertFalse(FollowTransfers.canApply(safe, result, 1, emptySet()))
    }

    private fun transfer(): Journey {
        val before =
            ride
                .toBuilder()
                .setTripId("earlier")
                .setFrom(
                    TestTrips.call(
                        1,
                        "Origin",
                        TestTrips.stopB,
                        null,
                        TestTrips.T - 300,
                    ),
                )
                .setTo(TestTrips.call(2, "Alpha", TestTrips.walkStart, TestTrips.T, null))
        val walk = TestTrips.access().toBuilder().setKind(WalkKind.WALK_KIND_TRANSFER)
        return Journey.newBuilder()
            .setId("transfer")
            .addLegs(Leg.newBuilder().setRide(before))
            .addLegs(Leg.newBuilder().setWalk(walk))
            .addLegs(Leg.newBuilder().setRide(moved))
            .build()
    }

    @Test
    fun aWalkAlreadyReroutedFromGpsKeepsItsStartAndLosesTheOldEta() {
        val original = transfer()
        val safe = FollowTransfers.hideMoved(original, 1, opts)
        val w = safe.getLegs(1).walk
        assertTrue(w.directionsUnavailable)
        assertEquals(original.getLegs(1).walk.from, w.from)
        assertEquals(platform, w.to.quay)
        val prior = Reroute(TestTrips.accessLine.take(2), (TestTrips.T + 20) * 1000L)
        val model = TestTrips.model(safe, reroutes = mapOf(1 to prior))
        val step = model.steps[1] as FootStep
        assertNull(step.etaMs)
        assertEquals(2, step.walkedPoints)
        assertFalse(step.missed)
        assertNull(walkGuidance(step, 0.02))
    }

    @Test
    fun aMoveToThePlatformTheyArriveAtLeavesNothingToWalk() {
        val edge = platform.toBuilder().setPrecision(QuayPrecision.QUAY_PRECISION_EDGE).build()
        val planned = transfer()
        fun at(leg: Int, quay: Quay) =
            planned.getLegs(leg).ride.toBuilder().let {
                if (leg == 0) it.setTo(it.to.toBuilder().setQuay(quay))
                else it.setFrom(it.from.toBuilder().setQuay(quay))
            }
        val walk = planned.getLegs(1).walk.toBuilder()
        walk.setFrom(walk.from.toBuilder().setQuay(planned.getLegs(0).ride.to.quay))
        val met =
            planned
                .toBuilder()
                .setLegs(1, Leg.newBuilder().setWalk(walk))
                .setLegs(0, Leg.newBuilder().setRide(at(0, edge)))
                .setLegs(2, Leg.newBuilder().setRide(at(2, edge)))
                .build()
        val safe = FollowTransfers.hideMoved(met, 1, opts)
        val w = safe.getLegs(1).walk
        assertEquals(0, w.durationS)
        assertFalse(w.directionsUnavailable)
        assertTrue(safe.alertsList.none { it.text == PLATFORM_CHANGED })
        assertSame(safe, FollowTransfers.hideMoved(safe, 1, opts))
        val step = TestTrips.model(safe).steps[1] as FootStep
        assertFalse(step.missed)
    }

    @Test
    fun timingOutDoesNotReinstateTheOldPlatform() = runBlocking {
        val unavailable = StationTransfers(emptyMap(), StreetRequests(true) { error("offline") }) { null }
        val result = unavailable.refine(original, opts, allowInsert = false, firstLeg = 0)
        val safe = FollowTransfers.hideMoved(original, 0, opts)
        assertEquals(safe, result.toBuilder().clearHeld().build())
        assertTrue(FollowTransfers.canApply(safe, result, 0, emptySet()))
    }

    @Test
    fun upcomingWalkChangedPreservesCurrentGpsProgress() {
        val tracker = Tracker()
        val fix = TestTrips.fix(TestTrips.accessLine[2], TestTrips.T + 90)
        val previous = requireNotNull(tracker.update(TestTrips.model(), fix, fix.t))
        assertEquals(0, previous.snap.i)
        val updated = TestTrips.model(version = 2)
        tracker.lineChanged(updated, 2, fix, fix.t)
        assertEquals(previous.copy(version = 2), tracker.track)
        tracker.lineChanged(updated, 0, fix, fix.t + FIX_STALE_MS)
        assertNull(tracker.track)
    }
}
