package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.JourneySaid
import kante.v1.Leg
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.WalkKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class OnboardJourneyTest {
    @get:Rule val rules = SharedRules.use()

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
    fun whenToLeaveFollowsTheStopItBeginsAt() {
        val said = next.toBuilder().setSaid(JourneySaid.newBuilder().setLeave(next.dep)).build()
        val result = picked(current, said)!!
        assertEquals(full.from.seq, result.getLegs(0).ride.from.seq)
        assertEquals(result.dep, result.said.leave)
        val there = said.toBuilder().setLegs(0, Leg.newBuilder().setRide(full)).build()
        assertEquals("it begins there already", there, picked(current, there))
    }

    @Test
    fun invalidPathIndicesFallBackToTheStopLine() {
        val broken = current.toBuilder().setPathAt(1, -1).build()
        val result = picked(broken, next)!!.getLegs(0).ride
        assertTrue(result.path.isEmpty())
        assertEquals(0, result.pathAtCount)
        assertEquals(3, decodeLL(result.geometry).size)
    }

    @Test
    fun ifAlreadyAboardDoNotPromptToBoardAtTheNextStop() {
        val now = (dep + 70) * 1000L
        val state = TestTrips.model(next).state(now)
        assertTrue(state.onBoard)
        assertFalse(state.upcoming)
        assertEquals("Beta", state.nextStop)
        assertFalse(state.getOffNext)
        val past = TestTrips.model(next).state((dep + 210) * 1000L)
        assertEquals("Gamma", past.nextStop)
        assertTrue(past.getOffNext)
        assertEquals((dep + 390) * 1000L, FollowText.target(state, now))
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
        val state = model.state(now)
        assertNull(state.walk)
        assertEquals("Walking directions unavailable", FollowText.title(state) { it })
        assertTrue(FollowText.body(state, now, { it }).contains(PLATFORM_CHANGED))
    }
}
