package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import kante.v1.Walk
import kante.v1.WalkKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class WalkRerouteTest {
    @get:Rule val rules = SharedRules.use()

    private val m = TestTrips.model()

    private fun follow(tr: Tracker, rr: WalkRerouter, f: Fix): Track? {
        val now = f.t
        return tr.update(m, f, now) { s, fresh, _, tol ->
            rr.noteFix(m, tr.track, tr.arrivedForGood, s, f, fresh, tol, now)
        }
    }

    @Test
    fun leavingTheWayAsksForTheWalkAgain() {
        val tr = Tracker()
        val rr = WalkRerouter()
        follow(tr, rr, fix(LL(46.95, 7.4405), T + 10))
        assertNull(rr.takeAsk())
        // 80 m north, twice, 2 s apart: sure; "Off the route" waits meanwhile
        val t1 = follow(tr, rr, fix(north(LL(46.95, 7.4408), 80.0), T + 20))!!
        assertFalse(t1.off)
        val f2 = fix(north(LL(46.95, 7.4409), 80.0), T + 22)
        val t2 = follow(tr, rr, f2)!!
        assertFalse(t2.off)
        val ask = rr.takeAsk()
        assertNotNull(ask)
        assertEquals(0, ask!!.step)
        assertTrue(rr.asking)
        assertEquals((T + 300 - (T + 22)).toInt(), ask.limitS)

        // the engine walks it from there: east, then south to the stop
        val corner = LL(f2.ll.lat, TestTrips.stopA.lon)
        val w =
            Walk.newBuilder()
                .setKind(WalkKind.WALK_KIND_ACCESS)
                .setDurationS(150)
                .setDistanceM(190)
                .setGeometry(TestTrips.encode(listOf(f2.ll, corner, TestTrips.stopA)))
                .build()
        val r = rr.answered(ask, w, m, tr.track, f2, f2.t)
        assertNotNull(r)
        assertFalse(rr.asking)
        assertTrue(r!!.walked.isNotEmpty())
        assertTrue(r.etaMs > f2.t)
        // the walk drawn and timed along the new way, the part walked kept in front of it
        val j = m.journey.toBuilder().setLegs(0, kante.v1.Leg.newBuilder().setWalk(w).build()).build()
        val m2 = TestTrips.model(j, reroutes = mapOf(0 to r), version = 1)
        val st = m2.steps[0] as FootStep
        assertEquals(r.walked.size, st.walkedPoints)
        assertEquals(r.etaMs, st.t1)
    }

    @Test
    fun anAnswerStartingWithAGuessIsRefused() {
        val tr = Tracker()
        val rr = WalkRerouter()
        follow(tr, rr, fix(LL(46.95, 7.4405), T + 10))
        follow(tr, rr, fix(north(LL(46.95, 7.4408), 80.0), T + 20))
        val f2 = fix(north(LL(46.95, 7.4409), 80.0), T + 22)
        follow(tr, rr, f2)
        val ask = rr.takeAsk()!!
        val w =
            Walk.newBuilder().setApproximate(true).setGeometry(TestTrips.encode(listOf(f2.ll, TestTrips.stopA))).build()
        assertNull(rr.answered(ask, w, m, tr.track, f2, f2.t))
        // and then you are off the route
        val t = follow(tr, rr, fix(north(LL(46.95, 7.4410), 80.0), T + 24))!!
        assertTrue(t.off)
    }

    @Test
    fun aRefusalWhileGpsIsMissingStillDelaysTheNextRequest() {
        val tr = Tracker()
        val rr = WalkRerouter()
        val p = north(LL(46.95, 7.4409), 80.0)
        follow(tr, rr, fix(LL(46.95, 7.4405), T + 10))
        follow(tr, rr, fix(p, T + 20))
        follow(tr, rr, fix(p, T + 22))
        val ask = checkNotNull(rr.takeAsk())
        rr.answered(ask, null, m, null, null, ask.at + 1000, refused = true)
        assertFalse(rr.asking)
        for (time in listOf(24L, 26L, 40L, 42L)) {
            follow(tr, rr, fix(p, T + time))
            assertNull(rr.takeAsk())
        }
        follow(tr, rr, fix(p, T + 43))
        assertNotNull(rr.takeAsk())
    }

    @Test
    fun aNewVersionDropsTheOldReplyEvenOnTheSameWalk() {
        val tr = Tracker()
        val rr = WalkRerouter()
        follow(tr, rr, fix(LL(46.95, 7.4405), T + 10))
        val p = north(LL(46.95, 7.4409), 80.0)
        follow(tr, rr, fix(p, T + 20))
        val f = fix(p, T + 22)
        follow(tr, rr, f)
        val a = checkNotNull(rr.takeAsk())
        val w = TestTrips.access().toBuilder().setGeometry(TestTrips.encode(listOf(p, TestTrips.stopA))).build()
        assertNull(rr.answered(a, w, TripModel(m.journey, m.steps, m.version + 1), tr.track, f, f.t))
        assertFalse(rr.asking)
    }

    @Test
    fun anUnderpassNeedsAnAccurateFixAndLocalRules() {
        val walk = TestTrips.access().toBuilder()
        repeat(TestTrips.accessLine.size) { walk.addLevels(kante.v1.Floor.newBuilder().setLevel(-1f)) }
        val model = TestTrips.model(m.journey.toBuilder().setLegs(0, kante.v1.Leg.newBuilder().setWalk(walk)).build())
        val rr = WalkRerouter()
        fun sample(time: Long, acc: Double): Boolean {
            val f = fix(north(LL(46.95, 7.4409), 80.0), T + time, 10.0)
            return rr.noteFix(model, null, false, Snap(0, 0.07, 0.07, 80.0, 80.0), f, true, 45.0, f.t, acc)
        }
        assertFalse(sample(10, 20.0))
        assertFalse(sample(12, 20.0))
        assertTrue(sample(14, 10.0))
        assertTrue(sample(16, 10.0))
        assertNotNull(rr.takeAsk())
        Rules.forTests = { null }
        assertFalse(sample(18, 10.0))
        assertFalse(rr.asking)
    }

    @Test
    fun cutsTheLineWhereYouLeftIt() {
        val cs = TestTrips.accessLine
        val cum = Geo.cumKm(cs)
        val part = WalkRerouter.cut(cs, cum, 0.06)
        assertEquals(0.06, Geo.lengthKm(part), 0.001)
    }
}

class RideDetectTest {
    // a candidate at 10 m/s: Alpha at T, Beta (1.5 km on) at T+150…T+160, Gamma at T+310
    private val cand =
        RideDetect.Candidate(
            key = "k",
            planned = true,
            live = true,
            path = TestTrips.ridePath,
            stops =
                listOf(
                    RideDetect.Stop(1, 0.0, null, T),
                    RideDetect.Stop(2, 1.518, T + 150, T + 160),
                    RideDetect.Stop(3, 3.037, T + 310, null),
                ),
        )

    private fun along(km: Double) = Geo.pointAtKm(cand.path, cand.cum, km)!!

    private fun riding(fromS: Long, toS: Long): List<Fix> =
        (fromS..toS step 5).map { s ->
            val km = RideDetect.vehicleKmAt(cand.stops, s.toDouble())!!
            Fix(along(km), 10.0, s * 1000)
        }

    @Test
    fun standingStillIsNoVehicle() {
        val fixes = (0..24).map { Fix(TestTrips.stopA, 10.0, (T + it * 5) * 1000) }
        assertEquals(RideDetect.Decision.Still, RideDetect.decide(fixes, listOf(cand), (T + 120) * 1000))
    }

    @Test
    fun ridingThePlannedTrip() {
        val fixes = riding(T + 10, T + 130)
        val d = RideDetect.decide(fixes, listOf(cand), (T + 130) * 1000)
        assertTrue(d is RideDetect.Decision.Planned)
    }

    @Test
    fun anotherVehicleFitsNone() {
        val late = cand.copy(stops = cand.stops.map { it.copy(arr = it.arr?.plus(900), dep = it.dep?.plus(900)) })
        val d = RideDetect.decide(riding(T + 10, T + 130), listOf(late), (T + 130) * 1000)
        assertEquals(RideDetect.Decision.None, d)
    }

    @Test
    fun confirmTakesTwoAnswers() {
        val other = cand.copy(planned = false)
        val m =
            RideDetect.match(
                RideDetect.recentFixes(riding(T + 10, T + 130), (T + 130) * 1000),
                other,
                (T + 130) * 1000,
            )!!
        val d = RideDetect.Decision.Ride(other, m)
        val (s1, sure1) = RideDetect.confirm(null, d, 1000)
        assertFalse(sure1)
        val (_, sure2) = RideDetect.confirm(s1, d, 20_000)
        assertTrue(sure2)
    }
}

class DirectionsAndTextTest {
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
        val s = describe(m, Tracker(), null, (T + 930) * 1000, Extras(to = "Bundesplatz"))
        assertEquals("Walk to Bundesplatz", FollowText.title(s) { it })
        assertEquals("Walk to Bundesplatz", s.walk?.text)
        assertTrue(
            FollowText.body(s, (T + 930) * 1000, { it }, language = "fr").contains("Marcher jusqu’à Bundesplatz"),
        )
        assertFalse(FollowText.body(s, (T + 930) * 1000, { it }, includeStep = false).contains("Bundesplatz"))
    }

    @Test
    fun notificationWords() {
        val s = describe(m, Tracker(), null, (T + 700) * 1000, Extras(to = "Home"))
        assertEquals("Get off at the next stop · Gamma", FollowText.title(s, { it }))
        assertTrue(FollowText.body(s, (T + 700) * 1000, { it }).startsWith("Next: Gamma"))
        val walking = describe(m, Tracker(), null, (T + 30) * 1000, Extras(to = "Home"))
        assertEquals("Walk to Alpha", FollowText.title(walking, { it }))
        assertEquals("4 min", FollowText.inMinutes((T + 270) * 1000, (T + 30) * 1000, { it }))
        assertEquals("now", FollowText.inMinutes(T * 1000, (T + 30) * 1000, { it }))
        assertEquals("1.2 km", FollowText.distance(1234))
        assertEquals("40 m", FollowText.distance(38))
    }
}
