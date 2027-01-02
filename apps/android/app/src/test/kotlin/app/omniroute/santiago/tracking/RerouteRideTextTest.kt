package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.going
import app.omniroute.santiago.journeys.way
import app.omniroute.santiago.kante.FollowWire
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class WalkRerouteTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun aWalkFromWhereTheyAreIsAskedForDrawnAndTimed() {
        var journey = TestTrips.journey()
        val trip = Following()
        val host = Following.Host(isSeen = true, isOnline = true)
        fun tell(f: Fix) = trip.tell(journey, f.t, host, f)!!
        assertNull(tell(fix(LL(46.95, 7.4405), T + 10)).walk)
        assertNull(tell(fix(north(LL(46.95, 7.4408), 80.0), T + 20)).walk)
        val here = fix(north(LL(46.95, 7.4409), 80.0), T + 22)
        val ask = tell(here).walk!!
        assertEquals(0, ask.step)
        assertEquals(T + 300 - (T + 22), ask.limitS)
        assertEquals(here.ll.lat, ask.from[0], 1e-9)

        // the engine walks it from there: east, then south to the stop
        val way = listOf(here.ll, LL(here.ll.lat, TestTrips.stopA.lon), TestTrips.stopA)
        val walk = TestTrips.access().toBuilder().setDurationS(150).setDistanceM(190).setGeometry(TestTrips.encode(way))
        val answer = FollowWire.Walked(id = ask.id, line = way.map { it.place() })
        val take = trip.tell(journey, here.t, host, did = FollowWire.Did(walk = answer))!!.take!!
        // the part walked is kept in front of it, and it is timed by the way that is left
        journey = journey.going(listOf(take.way(walk.build())), host.options)
        trip.tell(journey, here.t, host)
        val step = trip.model!!.steps[0] as FootStep
        assertEquals(take.walked.sumOf { it.points.size }, step.walkedPoints)
        assertTrue(step.walkedPoints > 0)
        assertEquals(190, step.walk.distanceM)
        assertTrue(step.etaMs!! > here.t)
    }

    @Test
    fun aReadingWithoutAPlaceOrAnAccuracyIsLeftOut() {
        val trip = Following()
        assertNotNull(
            trip.tell(TestTrips.journey(), T * 1000, Following.Host(), fix(LL(46.95, 7.4405), T, acc = Double.NaN)),
        )
        assertNull(trip.fix)
        PaceMeter { error("invalid reading") }.fix(fix(LL(46.95, 7.44), 100, acc = Double.NaN))
    }
}

class DirectionsAndTextTest {
    @get:org.junit.Rule val applicationRules = app.omniroute.santiago.kante.SharedRules.use()
    private val m = TestTrips.model()

    @Test
    fun nextDirection() {
        val st = m.steps[0] as FootStep
        val g = walkGuidance(st, 0.0)!!
        assertEquals("Keep straight on Platz", g.text)
        assertEquals(99.0, g.distanceM.toDouble(), 2.0)
        assertEquals("Arrive at Alpha", g.then)
        val g2 = walkGuidance(st, 0.15)!!
        assertEquals("Arrive at Alpha", g2.text)
        assertEquals(47.0, g2.distanceM.toDouble(), 2.0)
    }

    @Test
    fun walkWithoutStepsLeadsToItsEnd() {
        val st = m.steps[2] as FootStep
        val g = walkGuidance(st, 0.0)!!
        assertEquals("Walk to Home", g.text)
        assertEquals(111.0, g.leftM.toDouble(), 2.0)
    }

    @Test
    fun lastWalkUsesTheRequestedNameEvenWhenTheNearestDoorHasAnotherName() {
        val s = m.state((T + 930) * 1000, Extras(to = "Bundesplatz"))
        assertEquals("Walk to Bundesplatz", FollowText.title(s) { it })
        assertEquals("Walk to Bundesplatz", s.walk?.text)
        assertTrue(
            FollowText.body(s, (T + 930) * 1000, { it }, language = "fr").contains("Aller vers Bundesplatz"),
        )
        assertFalse(FollowText.body(s, (T + 930) * 1000, { it }, includeStep = false).contains("Bundesplatz"))
    }

    @Test
    fun notificationWords() {
        val s = m.state((T + 700) * 1000, Extras(to = "Home"))
        assertEquals("Get off at the next stop · Gamma", FollowText.title(s, { it }))
        assertTrue(FollowText.body(s, (T + 700) * 1000, { it }).startsWith("Next: Gamma"))
        val walking = m.state((T + 30) * 1000, Extras(to = "Home"))
        assertEquals("Walk to Alpha", FollowText.title(walking, { it }))
        assertEquals("4 min", FollowText.inMinutes((T + 270) * 1000, (T + 30) * 1000, { it }))
        assertEquals("now", FollowText.inMinutes(T * 1000, (T + 30) * 1000, { it }))
        assertEquals("1.2 km", FollowText.distance(1234))
        assertEquals("40 m", FollowText.distance(38))
    }
}
