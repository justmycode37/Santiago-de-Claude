package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.transfers.PLATFORM_CHANGED
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.Leg
import kante.v1.WalkKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
