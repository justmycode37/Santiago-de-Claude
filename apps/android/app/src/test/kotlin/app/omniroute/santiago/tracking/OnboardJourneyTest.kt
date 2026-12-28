package app.omniroute.santiago.tracking

import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import kante.v1.AlertKind
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.Leg
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.WalkKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OnboardJourneyTest {
    private val dep = TestTrips.T
    private val full = FastBus.ride("10", dep)
    private val current = FastBus.trip(full)
    private val nextLeg =
        full
            .toBuilder()
            .setFrom(full.getIntermediate(0))
            .clearIntermediate()
            .setOnboard(true)
            .setPath(TestTrips.encode(TestTrips.ridePath.drop(10)))
            .clearPathAt()
            .addAllPathAt(listOf(0, 10))
            .build()
    private val next =
        Journey.newBuilder()
            .setDep((dep + 200).toInt())
            .setArr((dep + 390).toInt())
            .setDurationS(190)
            .addLegs(Leg.newBuilder().setRide(nextLeg))
            .build()

    private fun picked(trip: Trip, vararg journeys: Journey): Journey? =
        OnboardJourney.pick(PlanResponse.newBuilder().addAllJourneys(journeys.toList()).build(), trip, 3)

    @Test
    fun includeAlreadyRiddenPartAndRebaseGeometryIndices() {
        val before = TestTrips.north(TestTrips.stopA, -250.0)
        val trip =
            current
                .toBuilder()
                .addCalls(0, TestTrips.call(2, "Before", before, null, dep - 60))
                .setPath(TestTrips.encode(listOf(before) + TestTrips.ridePath))
                .clearPathAt()
                .addAllPathAt(listOf(0, 1, 11, 21))
                .addAllStraightHops(listOf(0, 1, 2))
                .build()
        val result = picked(trip, next)!!
        val ride = result.getLegs(0).ride
        assertEquals(dep.toInt(), result.dep)
        assertEquals(390, result.durationS)
        assertEquals(full.from, ride.from)
        assertEquals(full.to, ride.to)
        assertEquals(full.intermediateList, ride.intermediateList)
        assertEquals(full.path, ride.path)
        assertEquals(listOf(0, 10, 20), ride.pathAtList)
        assertEquals(listOf(0, 1), ride.straightHopsList)
        assertEquals(3, decodeLL(ride.geometry).size)
        assertEquals(90f, ride.bearing, 0.1f)
        assertTrue(ride.onboard)
    }

    @Test
    fun invalidPathIndicesFallBackToTheStopLine() {
        val broken = current.toBuilder().setPathAt(1, -1).build()
        assertEquals(3, NearbyTrips.candidateOf(broken)?.path?.size)
        val result = picked(broken, next)!!.getLegs(0).ride
        assertTrue(result.path.isEmpty())
        assertEquals(0, result.pathAtCount)
        assertEquals(3, decodeLL(result.geometry).size)
    }

    @Test
    fun rejectWrongTripPastStopCancelledAndMissedConnectionsEvenIfEarlier() {
        fun withRide(r: kante.v1.RideLeg) =
            next.toBuilder().setArr((dep + 300).toInt()).setLegs(0, Leg.newBuilder().setRide(r)).build()
        fun alert(kind: AlertKind) = next.toBuilder().addAlerts(JourneyAlert.newBuilder().setKind(kind)).build()
        val invalid =
            listOf(
                withRide(nextLeg.toBuilder().setTripId("other").build()),
                withRide(nextLeg.toBuilder().setServiceDate("20270101").build()),
                withRide(nextLeg.toBuilder().setTo(full.from).build()),
                withRide(nextLeg.toBuilder().setCancelled(true).build()),
                alert(AlertKind.ALERT_KIND_MISSED_CONNECTION),
                alert(AlertKind.ALERT_KIND_CANCELLED),
                TestTrips.journey(full),
            )
        assertNull(picked(current, *invalid.toTypedArray()))
        assertEquals(next.arr, picked(current, *(invalid + next).toTypedArray())?.arr)
        assertNull(picked(current.toBuilder().setCancelled(true).build(), next))
        assertNull(
            picked(current.toBuilder().setCalls(2, current.getCalls(2).toBuilder().setSkipped(true)).build(), next),
        )
    }

    @Test
    fun ifAlreadyAboardDoNotPromptToBoardAtTheNextStop() {
        val now = (dep + 70) * 1000L
        val state = describe(TestTrips.model(next), Tracker(), null, now, Extras())
        assertTrue(state.onBoard)
        assertFalse(state.upcoming)
        assertEquals("Beta", state.nextStop)
        assertFalse(state.getOffNext)
        val past = describe(TestTrips.model(next), Tracker(), null, (dep + 210) * 1000L, Extras())
        assertEquals("Gamma", past.nextStop)
        assertTrue(past.getOffNext)
        assertEquals((dep + 390) * 1000L, FollowText.target(state, now))
    }

    @Test
    fun plannedOffersDisregardTimeTravelAndUseTheSameTransferCostAsThePlanner() {
        val impossible = next.toBuilder().setArr(next.dep - 5).build()
        assertNull(picked(current, impossible))
        val change = next.toBuilder().setId("change").setArr(next.arr - 60).setTransfers(1).build()
        val direct = next.toBuilder().setId("direct").build()
        assertEquals("direct", picked(current, change, direct)?.id)
        assertEquals("change", picked(current, change.toBuilder().setArr(next.arr - 181).build(), direct)?.id)
    }

    @Test
    fun stayingOnPlannedVehicleBeyondExitCanOfferRecovery() {
        val clipped =
            full
                .toBuilder()
                .setTo(full.getIntermediate(0))
                .clearIntermediate()
                .setPath(TestTrips.encode(TestTrips.ridePath.take(11)))
                .clearPathAt()
                .addAllPathAt(listOf(0, 10))
                .build()
        val planned = FastBus.planned(clipped)
        val near = listOf(FastBus.candidate(full))
        val cum = Geo.cumKm(TestTrips.ridePath)
        fun window(last: Int) =
            (10..last step 5).map { sec ->
                val pos = Geo.pointAtKm(TestTrips.ridePath, cum, FastBus.kmAtBeta * (1 + sec / 190.0))!!
                TestTrips.fix(pos, dep + 200 + sec)
            }
        val detector = OtherVehicleDetector()
        val first = detector.check(window(60), planned, near, true, false, (dep + 261) * 1000)
        assertNull(first.proposal)
        val second = detector.check(window(80), planned, near, true, false, (dep + 281) * 1000)
        assertNotNull(second.proposal)
        assertEquals(4, second.proposal!!.match.lastSeq)
        assertEquals(5, second.proposal.match.nextSeq)
        val through = planned.map { it.copy(continues = true) }
        val staying = OtherVehicleDetector()
        staying.check(window(60), through, near, true, false, (dep + 261) * 1000)
        assertNull(staying.check(window(80), through, near, true, false, (dep + 281) * 1000).proposal)
    }

    @Test
    fun unavailableTransferNeverBecomesAGenericWalkingDirection() {
        val walk =
            TestTrips.access()
                .toBuilder()
                .setKind(WalkKind.WALK_KIND_TRANSFER)
                .setApproximate(true)
                .clearGeometry()
                .clearSteps()
                .setDistanceM(0)
        val journey =
            TestTrips.journey()
                .toBuilder()
                .setLegs(0, Leg.newBuilder().setWalk(walk))
                .addAlerts(JourneyAlert.newBuilder().setLeg(0).setText(PLATFORM_CHANGED))
                .build()
        val model = TestTrips.model(journey)
        val step = model.steps.first() as FootStep
        assertTrue(step.line.size >= 2)
        assertNull(walkGuidance(step, 0.0))
        val now = (dep + 20) * 1000
        val state = describe(model, Tracker(), null, now, Extras())
        assertNull(state.walk)
        assertEquals("Walking directions unavailable", FollowText.title(state) { it })
        assertTrue(FollowText.body(state, now, { it }).contains(PLATFORM_CHANGED))
    }
}
