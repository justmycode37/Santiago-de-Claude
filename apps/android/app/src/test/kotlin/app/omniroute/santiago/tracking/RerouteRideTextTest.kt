package app.omniroute.santiago.tracking

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import kante.v1.Walk
import kante.v1.WalkKind
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class WalkRerouteTest {
    @get:Rule val rules = SharedRules.use()

    private val m = TestTrips.model()

    private fun follow(tr: Tracker, rr: WalkRerouter, f: Fix): Track? {
        val now = f.t
        return tr.update(m, f, now, rerouter = rr)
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
        val tracker = Tracker()
        val start = fix(LL(46.95, 7.4405), T + 5)
        tracker.update(model, start, start.t, rerouter = rr)
        fun sample(time: Long, acc: Double): Boolean {
            val f = fix(north(LL(46.95, 7.4409), 80.0), T + time, 10.0)
            tracker.update(model, f, f.t, raw = f.copy(acc = acc), rerouter = rr)
            return tracker.effects?.optJSONObject("walk")?.getBoolean("hold") == true
        }
        assertFalse(sample(10, 20.0))
        assertFalse(sample(12, 20.0))
        // Once already off the route an accurate fix must not hide the warning.
        // Return to the way before testing a newly confirmed deviation.
        val back = fix(start.ll, T + 13)
        tracker.update(model, back, back.t, rerouter = rr)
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
    @Test
    fun oneLocalBatchPreservesUnitsAndUsesTheReturnedIndices() {
        val full = FastBus.candidate(FastBus.ride("10", TestTrips.T))
        val leg = full.copy(planned = true, stops = full.stops.take(2))
        val now = TestTrips.T * 1000 + 240_000
        val fix = Fix(LL(47.1, 8.2), 7.0, now - 100, bearing = 92f, speed = 8.5f)
        val seen = RideDetect.Seen(full.key, now - 20000, 1)
        val requests = mutableListOf<String>()
        val previous = Rules.forTests
        Rules.forTests = {
            requests += it
            """{"is":{"indices":[1],"heading":92,"seen":{"key":"${full.key}","at":${fix.t},"n":2},"sure":true,
               "decision":{"kind":"ride","index":1,"match":{"key":"${full.key}","score":2,
               "boardSeq":3,"lastSeq":5,"nextSeq":null,"km":3.04}}}}"""
        }
        val result =
            try {
                RideDetect.detect(
                    listOf(fix.copy(t = now - 200000), fix),
                    listOf(leg, full),
                    now,
                    seen,
                    false,
                )!!
            } finally {
                Rules.forTests = previous
            }

        val request = JSONObject(requests.single()).getJSONObject("ride")
        assertEquals("detect", request.getString("ask"))
        assertEquals(now, request.getLong("now"))
        assertEquals(seen.at, request.getJSONObject("seen").getLong("at"))
        val sample = request.getJSONArray("fixes").getJSONObject(1)
        assertEquals("[8.2,47.1]", sample.getJSONArray("ll").toString())
        assertEquals(fix.t, sample.getLong("t"))
        assertEquals(8.5, sample.getDouble("speed"), 0.0)
        assertEquals(92.0, sample.getDouble("course"), 0.0)
        val cands = request.getJSONArray("cands")
        assertTrue(cands.getJSONObject(0).getBoolean("planned"))
        assertEquals(
            TestTrips.T,
            cands.getJSONObject(1).getJSONArray("stops").getJSONObject(0).getLong("dep"),
        )
        assertSame(fix, result.window.single())
        assertEquals(92.0, result.heading!!, 0.0)
        val ride = result.decision as RideDetect.Decision.Ride
        assertSame(full, ride.cand)
        assertNull(ride.match.nextSeq)
        assertEquals(RideDetect.Seen(full.key, fix.t, 2), result.seen)
        assertTrue(result.sure)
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
        val s = describe(m, Tracker(), null, (T + 930) * 1000, Extras(to = "Bundesplatz"))
        assertEquals("Walk to Bundesplatz", FollowText.title(s) { it })
        assertEquals("Walk to Bundesplatz", s.walk?.text)
        assertTrue(
            FollowText.body(s, (T + 930) * 1000, { it }, language = "fr").contains("Aller vers Bundesplatz"),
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
