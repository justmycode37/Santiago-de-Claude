package app.omniroute.santiago.tracking

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.FleetLayout
import app.omniroute.santiago.map.FleetSlotKey
import app.omniroute.santiago.map.OwnOnMap
import app.omniroute.santiago.map.VehicleKey
import app.omniroute.santiago.map.VehicleMotion
import kante.v1.HopWay
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.math.max
import kotlin.math.min
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** The vehicle the traveller sits in, with the rules from Rust, on a made-up tram: as apps/web/tests/test_own.mts. */
class OwnVehicleTest {
    @get:Rule val rules = SharedRules.use()

    @Before fun on() = OwnSwitch.run { isOn = true }

    @After fun off() = OwnSwitch.run { isOn = BuildConfig.OWN_VEHICLE }

    private val zero = LL(46.95, 7.44)
    private val day = "2026-12-29"
    private val key = "a|$day"
    /** The phone's clock (s); the engine's is an hour ahead. */
    private var device = 960

    private fun east(m: Double) = LL(zero.lat, zero.lon + m / (Geo.distKm(zero, LL(zero.lat, zero.lon + 0.01)) * 1e5))

    /** Three stops 900 m apart: it leaves the first at 4600 by the engine's clock. */
    private val stops = listOf(0.0, 900.0, 1800.0).map(::east)
    private val tram =
        Line.newBuilder().setName("9").setCategory("T").setMode(Mode.MODE_TRAM).setOperator("BERNMOBIL").build()

    private fun call(k: Int): StopCall =
        StopCall.newBuilder()
            .setSeq(k)
            .setQuay(TestTrips.quay("q$k", stops[k]))
            .apply {
                if (k > 0) setArr(4580 + 120 * k)
                if (k < 2) setDep(4600 + 120 * k)
            }
            .build()

    private val trip: Trip =
        Trip.newBuilder()
            .setTripId("a")
            .setServiceDate(day)
            .setLine(tram)
            .addAllCalls(List(3, ::call))
            .setPath(encodeLL(stops, 7))
            .addAllPathAt(listOf(0, 1, 2))
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_PREDICTED))
            .build()
    private val leg: RideLeg =
        RideLeg.newBuilder()
            .setTripId("a")
            .setServiceDate(day)
            .setLine(tram)
            .setFrom(call(0))
            .addIntermediate(call(1))
            .setTo(call(2))
            .setPath(encodeLL(stops, 7))
            .addAllPathAt(listOf(0, 1, 2))
            .build()
    private val model =
        buildModel(Journey.newBuilder().addLegs(Leg.newBuilder().setRide(leg)).build(), emptyMap(), emptyMap(), 0)
    private val plan = model.ownPlan(model.rides[0], leg, trip) { stops }

    private fun vehicle(id: String, k: Int, side: Double = 0.0): Vehicle {
        val (a, b) = listOf(stops[k - 1], stops[k]).map { LL(it.lat + side, it.lon) }
        return Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate(day)
            .setLine(tram)
            .setFrom(a.coord())
            .setTo(b.coord())
            .setDep(4600 + 120 * (k - 1))
            .setArr(4580 + 120 * k)
            .setNextSeq(k)
            .setWay(HopWay.newBuilder().setPath(encodeLL(listOf(a, b), HOP_PRECISION)))
            .build()
    }

    private fun own() = OwnVehicle({ device + 3600.0 }, { device.toDouble() }, { 0L })

    private fun OwnVehicle.at(p: LL, speed: Double, bearing: Float? = 90f) =
        fix(Fix(p, 6.0, device * 1000L, bearing, speed.toFloat()))

    /** They stand at the first stop, and go off at 1000: ten m/s after ten seconds. */
    private fun go(o: OwnVehicle, seconds: Int, each: () -> Unit = {}): Double {
        var metres = 0.0
        device = 960
        while (true) {
            val speed = min(10.0, max(0.0, device - 1000.0))
            metres += speed
            o.at(east(metres), speed)
            each()
            if (device == 999 + seconds) return metres
            device++
        }
    }

    @Test
    fun theRideOfTheJourneyIsKnownSecondsAfterItLeavesAndDrawnWhereThePhoneIs() {
        val o = own()
        o.follow(plan)
        var since = 0
        val metres =
            go(o, 50) {
                if (device == 960) o.know(listOf(vehicle("a", 1), vehicle("b", 1, 0.0003)))
                if (since == 0 && o.key != null) since = device
            }
        assertEquals(key, o.key)
        assertTrue("known at $since", since < 1012)

        val layout = FleetLayout()
        val map = OwnOnMap(o, layout) { null }.apply { start() }
        val slot = FleetSlotKey.Stable(VehicleKey("a", day))
        val other = FleetSlotKey.Stable(VehicleKey("b", day))
        layout.beginFrame()
        val mine = layout.stepVehicle(slot, VehicleMotion(vehicle("a", 1), 4600), 4600.0, 5L)
        val theirs = layout.stepVehicle(other, VehicleMotion(vehicle("b", 1, 0.0003), 4600), 4600.0, 5L)
        assertEquals(metres, mine.f * 900, 25.0)
        assertTrue("the other one goes by its times", theirs.f < 0.01)
        assertTrue(layout.hasOwn)
        assertNotNull(map.dot)
        assertEquals(1, o.onMap!!.shown().getValue(key).first)
        map.stop()
        layout.beginFrame()
        assertFalse(layout.hasOwn)
        assertNull(map.dot)
        assertNull(o.onMap)
    }

    @Test
    fun whoStaysAtTheStopIsInNone() {
        val o = own()
        o.follow(plan)
        device = 960
        while (device < 1100) {
            if (device % 15 == 0) o.know(listOf(vehicle("a", 1), vehicle("b", 1, 0.0003)))
            o.at(east((device % 3).toDouble()), 0.0, null)
            device++
        }
        assertNull(o.key)
        assertFalse(o.status.isGoing)
        assertNull(o.show())
        assertNull(o.times())
    }

    @Test
    fun itsPlaceMakesTheTimesOfTheStopsAhead() {
        val o = own()
        o.follow(plan)
        go(o, 80)
        val got = o.times()!!
        assertEquals(key, got.id)
        val next = corrected(trip, got)
        assertEquals(trip.getCalls(1).arr, next.getCalls(1).aimedArr)
        assertEquals(4695.0, next.getCalls(1).arr.toDouble(), 25.0)
        assertEquals(LiveState.LIVE_STATE_OBSERVED, next.liveInfo.state)
        assertFalse("the engine's own stays as it is", trip.getCalls(1).hasAimedArr())
    }

    @Test
    fun offAtTheirStopAndAwayOnFootTheVehicleLetsThemGo() {
        val o = own()
        o.follow(plan)
        device = 960
        var metres = 0.0
        fun drive(seconds: Int, end: Double) =
            repeat(seconds) {
                val v = if (end > metres) min(end - metres, min(10.5, max(1.0, (end - metres) / 6))) else 0.0
                metres += v
                o.at(east(metres), v)
                device++
            }
        drive(40, 0.0)
        drive(110, 900.0)
        drive(110, 1800.0)
        assertEquals(key, o.key)
        assertEquals(2, o.status.standsAt)
        repeat(60) {
            o.at(TestTrips.north(stops[2], 1.4 * it), 1.4, 0f)
            device++
        }
        assertNull(o.key)
        assertEquals(key to 2, o.status.gotOff?.let { it.id to it.seq })
        assertNull(o.show())
    }

    @Test
    fun getOffNowIsBookedForTheArrivalAndComesOnceAsItStandsThere() {
        val said = mutableListOf<Int>()
        var getOff = GetOffNow()
        fun look(t: Int, isThere: Boolean, ahead: Boolean = true) =
            GetOffLook("a", 0, 200.0, ahead, !ahead, isThere, false, null, 0.0).let { l ->
                getOff.sync(listOf(l), t.toDouble()).forEach { if (!it.cancel && it.atS == null) said += t }
            }
        look(0, false)
        val at = getOff.booked.getValue("a")
        assertTrue("booked for $at", at in 150.0..210.0)
        // (the process was gone in between: the state comes back as it was kept)
        getOff = GetOffNow(getOff.state)
        for (t in 1..160) look(t, t >= 140)
        assertEquals(listOf(140), said)
        for (t in 161..260) look(t, false, ahead = false)
        assertEquals(1, said.size)
    }

    @Test
    fun theLooksSayWhichRideEndsWhereAndWhetherItStandsThere() {
        fun looks(own: OwnStatus, off: Int = -1) =
            model.getOffLooks(null, null, own, 0, off, setOf(0), false, 4_600_000L).single()
        val l = looks(OwnStatus())
        assertEquals("$key|2", l.key)
        assertEquals(4820.0, l.arrivesS, 0.0)
        assertTrue(l.isAhead && !l.isThere && !l.isFar && l.leftM == null)
        assertTrue(looks(OwnStatus(id = key, standsAt = 2)).isThere)
        assertFalse(looks(OwnStatus(id = key, standsAt = 1)).isThere)
        val past = looks(OwnStatus(id = key, standsAt = 2), off = 0)
        assertTrue(past.wasOn && !past.isAhead && !past.isThere)
        // (off the route, or after a missed ride, none is as planned)
        val on = Snap(0, 0.5, 0.5, 0.0, 0.0)
        for ((off, missed) in listOf(true to null, false to 0)) {
            val t = Track(on, 1, 0, null, 0, off, onRoute = true, arrived = false, missed = missed)
            assertFalse(
                model.getOffLooks(t, null, OwnStatus(), 0, -1, setOf(0), false, 4_600_000L).single().isAhead,
            )
        }
        // (off it at a stop before theirs there is nothing to say)
        fun gone(at: LL) =
            model.getOffLooks(null, Fix(at, 8.0, 4_600_000L), OwnStatus(), 1, -1, setOf(0), false, 4_600_000L).single()
        assertFalse(gone(stops[1]).wasOn)
        assertTrue(gone(stops[2]).wasOn)
        assertEquals(9.0, l.usual!!, 0.2)
    }

    @Test
    fun thePlanGoesByTheTripElseByTheJourney() {
        val p = plan!!
        assertEquals(listOf(1, 2), p.hops.map { it.seq })
        assertEquals(listOf(4600L to 4700L, 4720L to 4820L), p.hops.map { it.dep to it.arr })
        assertTrue(p.isLive)
        val planned = model.ownPlan(model.rides[0], leg, null) { stops }!!
        assertEquals(p.hops, planned.hops)
        assertFalse(planned.isLive || planned.isSure)
    }

    @Test
    fun whoHasGotOffIsOnTheWayFromThere() {
        val m = TestTrips.model()
        val now = (TestTrips.T + 700) * 1000
        assertEquals(1, describe(m, Tracker(), null, now, Extras()).legIndex)
        assertEquals(2, describe(m, Tracker(), null, now, Extras(passed = 1)).legIndex)
        val tracker = Tracker().apply { passed = 1 }
        tracker.update(m, TestTrips.fix(TestTrips.stopC, TestTrips.T + 700), now)
        assertNotEquals(1, tracker.track?.snap?.i)
    }

    @Test
    fun whatWasTooEarlyIsBookedOnceMore() {
        val alert = TimedAlert(TimetableAlerts.NOW_ID, 1_000L, "now", "there", 91_000L)
        val book = StopAlarmBook().reconcile("one", listOf(alert), true)
        val said = book.consume(alert.id, show = true)!!
        assertTrue(said.reconcile("one", listOf(alert), true).pending.isEmpty())
        assertSame(book, book.again(alert.id))
        assertEquals(setOf(alert.id), said.again(alert.id).reconcile("one", listOf(alert), true).pending.keys)
    }

    @Test
    fun smallDifferencesAreNoNewsAndNoTimesChangeNothing() {
        fun one(more: Int) = listOf(OwnTime(1, trip.getCalls(1).arr + more.toDouble(), null))
        assertFalse(isNews(trip, one(10)))
        assertTrue(isNews(trip, one(20)))
        assertSame(trip, corrected(trip, OwnTimes(key, true, emptyList())))
    }

    @Test
    fun whatThePhoneSleptThroughIsSaidOnlyIfItStillHolds() {
        fun look(arrives: Double, ahead: Boolean = true) =
            GetOffLook("a", 0, arrives, ahead, false, false, false, null, 0.0)
        fun booked() = GetOffNow().apply { sync(listOf(look(200.0)), 0.0) }
        val at = booked().booked.getValue("a")
        assertTrue(booked().come(listOf(look(200.0)), at - 1).isEmpty())
        assertEquals(1, booked().come(listOf(look(200.0)), at + 1).size)
        assertTrue(booked().come(listOf(look(200.0, ahead = false)), at + 1).isEmpty())
        assertEquals("late, and still right", 1, booked().come(listOf(look(200.0)), at + 30).size)
        assertTrue("over", booked().come(listOf(look(200.0)), at + 600).isEmpty())
        val late = booked()
        assertTrue("it is late itself", late.come(listOf(look(500.0)), at + 30).isEmpty())
        val again = late.sync(listOf(look(500.0)), at + 30).single()
        assertEquals("booked once more", 492.0, again.atS!!, 10.0)
    }

    @Test
    fun aFreshFixFarOffGoesBeforeTheDotInTheVehicle() {
        val o = own()
        device = 960
        o.at(east(0.0), 0.0, null)
        assertFalse(o.isElsewhere(east(140.0)))
        assertTrue(o.isElsewhere(east(170.0)))
        device += 20
        assertFalse("an old one says nothing", o.isElsewhere(east(170.0)))
    }

    @Test
    fun switchedOffNothingIsAskedOrDrawn() {
        OwnSwitch.isOn = false
        var asked = 0
        Rules.forTests = {
            asked++
            null
        }
        val o = own()
        o.follow(plan)
        go(o, 50) { o.know(listOf(vehicle("a", 1))) }
        o.step(3, 1.0, device.toDouble())
        o.look()
        assertNull(o.show())
        assertNull(o.times())
        assertEquals(0, asked)
        assertEquals(OwnStatus(), o.status)
        assertNull(o.plan)
        val layout = FleetLayout()
        val map = OwnOnMap(o, layout) { null }.apply { start() }
        assertNull(layout.own)
        assertNull(o.onMap)
        assertNull(map.dot)
    }

    @Test
    fun withoutTheRulesNothingIsKnownAndNothingThrown() {
        // (a computer has no library to look for)
        Rules.forTests = { null }
        val o = own()
        o.follow(plan)
        go(o, 50) { o.know(listOf(vehicle("a", 1))) }
        assertEquals(OwnStatus(), o.status)
        assertNull(o.show())
        val getOff = GetOffNow()
        val look = GetOffLook("a", 0, 200.0, true, false, true, false, null, 0.0)
        assertTrue(getOff.sync(listOf(look), 200.0).isEmpty())
        assertTrue(getOff.booked.isEmpty())
    }
}
