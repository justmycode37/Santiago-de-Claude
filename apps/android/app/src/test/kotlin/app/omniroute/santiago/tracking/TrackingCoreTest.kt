package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.changesSaid
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.transfers
import app.omniroute.santiago.tracking.TestTrips.T
import app.omniroute.santiago.tracking.TestTrips.fix
import app.omniroute.santiago.tracking.TestTrips.north
import kante.v1.Trip
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GeoTest {
    @Test
    fun distancesAndBearings() {
        val a = LL(46.95, 7.44)
        assertEquals(111.2, Geo.distM(a, LL(46.951, 7.44)), 0.5)
        assertEquals(90.0, Geo.bearingDeg(a, LL(46.95, 7.45)), 0.5)
        assertEquals(0.0, Geo.bearingDeg(a, LL(46.96, 7.44)), 0.5)
    }

    @Test
    fun projectionAndAlong() {
        val cs = TestTrips.accessLine
        val cum = Geo.cumKm(cs)
        assertEquals(0.197, cum.last(), 0.002)
        val mid = Geo.pointAtKm(cs, cum, cum.last() / 2)!!
        assertEquals(7.4413, mid.lon, 1e-6)
        val q = Geo.projectOnto(cs, cum, north(mid, 30.0))!!
        assertEquals(30.0, q.d, 0.5)
        assertEquals(cum.last() / 2, q.km, 0.001)
        // from a km on: never behind it
        assertTrue(Geo.projectOnto(cs, cum, cs.first(), 0.1)!!.km >= 0.1)
    }
}

class TripModelTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun laysOutLegsWithStopsAndTimes() {
        val m = TestTrips.model()
        assertEquals(3, m.steps.size)
        val r = m.steps[1] as RideStep
        assertEquals(3.037, r.lengthKm, 0.01)
        assertEquals(1.518, r.stopKm[1], 0.01)
        assertEquals((T + 300) * 1000, r.t0)
        assertEquals((T + 900) * 1000, r.t1)
        val egress = m.steps[2] as FootStep
        assertEquals((T + 900) * 1000, egress.t0)
        assertEquals((T + 990) * 1000, egress.t1)
        assertTrue(egress.final)
        assertEquals((T + 990) * 1000, m.end)
        assertTrue(m.live(T * 1000 - 20 * 60_000))
        assertFalse(m.live(T * 1000 - 40 * 60_000))
    }

    @Test
    fun liveTripMovesTheRideAndExitWalkButKeepsTheReminderTimeForTheFirstWalk() {
        val late = TestTrips.ride(depOffset = 120, live = true)
        val scheduled = TestTrips.ride()
        val trip =
            Trip.newBuilder()
                .setTripId("trip-10")
                .setServiceDate("2027-01-15")
                .addCalls(late.from.toBuilder().setAimedDep(scheduled.from.dep))
                .addAllCalls(late.intermediateList)
                .addCalls(late.to)
                .build()
        val j = applyTrips(TestTrips.journey(), mapOf("trip-10|2027-01-15" to LiveTrip(trip, 0)))
        assertEquals((T + 420).toInt(), j.legsList[1].ride.from.dep)
        val m = TestTrips.model(j)
        val access = m.steps[0] as FootStep
        assertEquals((T + 300).toInt(), j.legsList[1].ride.from.aimedDep)
        assertEquals(T * 1000, access.t0)
        assertEquals((T + 180) * 1000, access.t1)
        assertEquals((T + 420) * 1000, m.steps[1].t0)
        assertEquals((T + 1020) * 1000, m.steps[2].t0)
    }

    @Test
    fun vehicleByTheTimes() {
        val r = TestTrips.model().steps[1] as RideStep
        assertNull(vehicleKm(r, (T + 200) * 1000))
        assertEquals(0.0, vehicleKm(r, (T + 300) * 1000)!!, 1e-9)
        assertEquals(0.759, vehicleKm(r, (T + 450) * 1000)!!, 0.01)
        assertEquals(1.518, vehicleKm(r, (T + 610) * 1000)!!, 0.01) // standing at Beta
    }
}

class TrackerTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private val m = TestTrips.model()
    private val mid = LL(46.95, 7.4413)

    @Test
    fun snapsOntoTheWalk() {
        val tr = Tracker()
        val t = tr.update(m, fix(mid, T + 60), (T + 60) * 1000)!!
        assertEquals(0, t.snap.i)
        assertEquals(0.0987, t.snap.kmIn, 0.002)
        assertFalse(t.off)
        assertTrue(t.onRoute)
    }

    @Test
    fun offTheRouteTakesTwoFixes() {
        val tr = Tracker()
        tr.update(m, fix(mid, T + 60), (T + 60) * 1000)
        assertFalse(tr.update(m, fix(north(mid, 200.0), T + 62), (T + 62) * 1000)!!.off)
        assertTrue(tr.update(m, fix(north(mid, 200.0), T + 64), (T + 64) * 1000)!!.off)
    }

    @Test
    fun oneStrayFixIsNotOff() {
        val tr = Tracker()
        tr.update(m, fix(mid, T + 60), (T + 60) * 1000)
        tr.update(m, fix(north(mid, 200.0), T + 62), (T + 62) * 1000)
        val t = tr.update(m, fix(mid, T + 64), (T + 64) * 1000)!!
        assertFalse(t.off)
        assertEquals(0, t.offCount)
    }

    @Test
    fun repeatedFixDoesNotCountTwice() {
        val tr = Tracker()
        tr.update(m, fix(mid, T + 60), (T + 60) * 1000)
        val far = fix(north(mid, 200.0), T + 62)
        tr.update(m, far, (T + 62) * 1000)
        assertFalse(tr.update(m, far, (T + 63) * 1000)!!.off)
    }

    @Test
    fun boardsTheRide() {
        val tr = Tracker()
        tr.update(m, fix(TestTrips.stopA, T + 250), (T + 250) * 1000)
        val onBus = Geo.lerp(TestTrips.stopA, TestTrips.stopC, 0.25)
        val t = tr.update(m, fix(onBus, T + 400, acc = 15.0), (T + 400) * 1000)!!
        assertEquals(1, t.snap.i)
        assertTrue(tr.view!!.getBoolean("boarded"))
        // in a tunnel: the place follows the vehicle's times once the fix is 15 s old
        // At +440 the schedule still trails the observed position at the quarter point.
        tr.update(m, fix(onBus, T + 400, acc = 15.0), (T + 440) * 1000)
        assertEquals(t.snap.kmIn, tr.view!!.getJSONObject("progress").getDouble("kmIn"), 0.001)
        tr.update(m, fix(onBus, T + 400, acc = 15.0), (T + 470) * 1000)
        assertTrue(tr.view!!.getJSONObject("progress").getDouble("kmIn") > t.snap.kmIn)
    }

    @Test
    fun arrivesAtTheDestination() {
        val tr = Tracker()
        val t = tr.update(m, fix(TestTrips.dest, T + 1000), (T + 1000) * 1000)!!
        assertTrue(t.arrived)
        assertTrue(tr.arrivedForGood)
        // it stays arrived, also when GPS strays afterwards
        assertTrue(tr.update(m, fix(north(TestTrips.dest, 300.0), T + 1010), (T + 1010) * 1000)!!.arrived)
    }

    @Test
    fun missedOnlyLongAfterItWasDue() {
        val tr = Tracker()
        tr.update(m, fix(mid, T + 100), (T + 100) * 1000)
        assertNull(tr.update(m, fix(mid, T + 500), (T + 500) * 1000)!!.missed)
        assertEquals(1, tr.update(m, fix(mid, T + 840), (T + 840) * 1000)!!.missed)
    }

    @Test
    fun whatCameOfTheRidesOutlivesAnotherClockAndTheProcess() {
        val key = TestTrips.ride().key
        val onBus = Geo.lerp(TestTrips.stopA, TestTrips.stopC, 0.25)
        fun bothGoOn(tr: Tracker, own: OwnStatus = OwnStatus()): List<Tracker.Known> {
            val later = Tracker(known = Tracker.Known.parse(tr.known.json().toString()))
            tr.clockChanged()
            return listOf(tr, later).map {
                it.update(m, null, (T + 850) * 1000, own = own)
                it.known
            }
        }
        val riding = Tracker()
        riding.update(m, fix(TestTrips.stopA, T + 250), (T + 250) * 1000)
        riding.update(m, fix(onBus, T + 400, acc = 15.0), (T + 400) * 1000)
        val early = OwnStatus(gotOffEarly = OwnStatus.Early(key, T + 410.0))
        riding.update(m, null, (T + 410) * 1000, own = early)
        assertEquals(Tracker.Known(early = 1, riding = setOf(1)), riding.known)
        for (known in bothGoOn(riding)) assertEquals(Tracker.Known(early = 1, riding = setOf(1)), known)

        val gone = Tracker()
        gone.update(m, fix(mid, T + 100), (T + 100) * 1000)
        gone.update(m, fix(mid, T + 840), (T + 840) * 1000)
        assertEquals(1, gone.known.gone)
        for (known in bothGoOn(gone)) assertEquals(1, known.gone)

        val off = Tracker()
        off.update(m, null, (T + 700) * 1000, own = OwnStatus(gotOff = GotOff(key, 5, T + 700.0, null)))
        assertEquals(1, off.passed)
        for (known in bothGoOn(off)) assertEquals(1, known.passed)
        // Back in it by the vehicle's own tracker: they have not got off after all.
        for (known in bothGoOn(off, OwnStatus(id = key, isAboard = true))) assertNull(known.passed)

        val there = Tracker()
        there.update(m, fix(TestTrips.dest, T + 1000), (T + 1000) * 1000)
        for (known in bothGoOn(there)) assertTrue(known.arrived)
        assertEquals("kept before this was", Tracker.Known(), Tracker.Known.parse(null))
    }

    @Test
    fun neverMissedWhileWaitingAtTheStop() {
        val tr = Tracker()
        tr.update(m, fix(TestTrips.stopA, T + 100), (T + 100) * 1000)
        assertNull(tr.update(m, fix(TestTrips.stopA, T + 840), (T + 840) * 1000)!!.missed)
    }

    @Test
    fun timetableProgress() {
        val tracker = Tracker()
        fun clock(time: Long): org.json.JSONObject? {
            tracker.update(m, null, time * 1000)
            return tracker.view!!.optJSONObject("clock")
        }
        assertNull(clock(T - 10))
        val p = clock(T + 450)!!
        assertEquals(1, p.getInt("i"))
        assertEquals(0.759, p.getDouble("kmIn"), 0.01)
        assertTrue(clock(T + 2000)!!.getBoolean("ended"))
    }

    @Test
    fun noFixNoTrack() {
        assertNull(Tracker().update(m, null, (T + 10) * 1000))
        // a trip planned for much later is left alone
        assertNull(Tracker().update(m, fix(mid, T - 7200), (T - 7200) * 1000))
    }
}

class DescribeTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val m = TestTrips.model()

    @Test
    fun onBoardByTheTimetable() {
        val tr = Tracker()
        val s = describe(m, tr, null, (T + 450) * 1000, Extras(to = "Home"))
        assertEquals(1, s.legIndex)
        assertFalse(s.gps)
        assertTrue(s.onBoard)
        assertEquals("Beta", s.nextStop)
        assertEquals(2, s.stopsToGo)
        assertFalse(s.getOffNext)
        val later = describe(m, tr, null, (T + 700) * 1000, Extras())
        assertEquals("Gamma", later.nextStop)
        assertTrue(later.getOffNext)
        assertNotNull(later.vehicle)
    }

    @Test
    fun positionSnapsOntoTheWalkingRoute() {
        val tr = Tracker()
        val f = fix(north(LL(46.95, 7.4410), 6.0), T + 60)
        tr.update(m, f, (T + 60) * 1000)
        val s = describe(m, tr, f, (T + 60) * 1000, Extras())
        assertTrue(s.gps)
        assertEquals(46.95, s.position!!.latE7 / 1e7, 1e-5)
        assertNotNull(s.walk)
        assertEquals("Keep straight on Platz", s.walk!!.text)
        assertEquals(90f, s.bearing!!, 1f)
    }

    @Test
    fun upcomingAndArrived() {
        assertTrue(describe(m, Tracker(), null, (T - 600) * 1000, Extras()).upcoming)
        val done = describe(m, Tracker(), null, (T + 2000) * 1000, Extras())
        assertTrue(done.arrived)
        assertEquals(1f, done.tripProgress)
    }

    /** As the trip itself says it: the time to stay at a place on the way is no time to change. */
    @Test
    fun aStayOnTheWayIsNoTimeToChange() {
        fun with(stay: Int, room: Int, stands: Boolean = true): Boolean {
            val j = TestTrips.journey().toBuilder()
            val station = j.legsList[1].ride.to.quay.stationId
            j.setLegs(
                2,
                j.legsList[2]
                    .toBuilder()
                    .setWalk(j.legsList[2].walk.toBuilder().setKind(kante.v1.WalkKind.WALK_KIND_TRANSFER)),
            )
            j.addLegs(
                kante.v1.Leg.newBuilder()
                    .setRide(TestTrips.ride(depOffset = 600L + room).toBuilder().setTripId("trip-11")),
            )
            j.addVia(kante.v1.Via.newBuilder().setPlace(kante.v1.PlaceRef.newBuilder().setId(station)).setStayS(stay))
            val mm = TestTrips.model(j.build().changesSaid(stands))
            assertEquals(
                "the same as in the trip",
                mm.journey.transfers().single().missed,
                (mm.steps[2] as FootStep).missed,
            )
            return (mm.steps[2] as FootStep).missed
        }
        assertFalse(with(stay = 600, room = 700))
        assertTrue(with(stay = 600, room = 610, stands = false))
        assertFalse(with(stay = 0, room = 610))
    }

    /** On time is on time, though some steps along the platform end in the next minute. */
    @Test
    fun someStepsAtTheEndAreNoWalk() {
        val steps = TestTrips.egress().toBuilder().setDep((T + 910).toInt()).setArr((T + 930).toInt()).setDurationS(20)
        val ride = TestTrips.ride().let { it.toBuilder().setTo(it.to.toBuilder().setArr((T + 910).toInt())).build() }
        val said = kante.v1.JourneySaid.newBuilder().setArrive((T + 910).toInt())
        val j =
            TestTrips.journey(ride)
                .toBuilder()
                .setLegs(2, kante.v1.Leg.newBuilder().setWalk(steps))
                .setArr((T + 930).toInt())
        fun arrival(said: kante.v1.JourneySaid.Builder) =
            j.setSaid(said).build().let {
                val state = describe(TestTrips.model(it), Tracker(), null, (T + 400) * 1000, Extras())
                it.shownArr * 1000L to state.arrivalMs
            }
        assertEquals((T + 910) * 1000 to (T + 910) * 1000, arrival(said))
        val rounded = Math.floorDiv(T + 960, 60) * 60 * 1000
        assertEquals("a walk", rounded to rounded, arrival(said.setFreeAt((T + 910).toInt())))
    }

    @Test
    fun changeTooTight() {
        // a second ride leaving before the first gets in, with a change walk between
        val j = TestTrips.journey().toBuilder()
        val walkLeg = j.legsList[2]
        val second = TestTrips.ride(depOffset = 550).toBuilder().setTripId("trip-11").build() // leaves T+850 < T+900
        j.setLegs(
            2,
            walkLeg
                .toBuilder()
                .setWalk(walkLeg.walk.toBuilder().setKind(kante.v1.WalkKind.WALK_KIND_TRANSFER).build())
                .build(),
        )
        j.addLegs(kante.v1.Leg.newBuilder().setRide(second).build())
        val mm = TestTrips.model(j.build())
        assertTrue((mm.steps[2] as FootStep).missed)
        assertTrue(FollowNotice.CHANGE_TOO_TIGHT in describe(mm, Tracker(), null, (T + 400) * 1000, Extras()).notices)
    }
}
