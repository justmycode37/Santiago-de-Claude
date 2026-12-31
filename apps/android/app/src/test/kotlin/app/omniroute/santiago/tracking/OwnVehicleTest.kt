package app.omniroute.santiago.tracking

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.Fleet
import app.omniroute.santiago.map.FleetView
import app.omniroute.santiago.map.OwnOnMap
import app.omniroute.santiago.map.PlatformDetails
import app.omniroute.santiago.map.VehicleBodies
import app.omniroute.santiago.map.told
import app.omniroute.santiago.terrain.at
import app.omniroute.santiago.terrain.terrainBodies
import app.omniroute.santiago.terrain.terrainVehicles
import app.omniroute.santiago.terrain.told
import java.io.File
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
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONArray
import org.json.JSONObject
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
    private val plan
        get() = model.ownPlan(model.rides[0], leg, trip) { stops }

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

        val fleet = Fleet()
        val map = OwnOnMap(o, fleet) { null }.apply { start() }
        fleet.told(listOf(vehicle("a", 1), vehicle("b", 1, 0.0003)), 4600, 0L)
        fleet.step(FleetView(null, 16.0, 5L, 4600.0))
        val hops = o.onMap!!.shown()
        assertEquals(1, hops.getValue(key).first)
        assertEquals(metres, hops.getValue(key).second * 900, 25.0)
        assertTrue("the other one goes by its times", hops.getValue("b|$day").second < 0.01)
        assertTrue(fleet.hasOwn)
        assertNotNull(map.dot)
        map.stop()
        fleet.step(FleetView(null, 16.0, 6L, 4600.0))
        assertFalse(fleet.hasOwn)
        assertNull(map.dot)
        assertNull(o.onMap)
    }

    @Test
    fun aTramHaltsWithItsCabAtTheMarkOfItsLine() {
        fun e5(p: LL) = listOf(p.lon, p.lat).map { (it * 100_000).roundToInt() }
        val marks = listOf(904.0, 1804.0).map(::east)
        val told = JSONObject()
        for ((stop, mark) in stops.drop(1) zip marks) {
            told.put(e5(stop).joinToString(","), JSONObject().put("9", JSONArray(e5(mark))))
        }
        val details = PlatformDetails.read(JSONObject().put("tramMarks", told))
        fun own() =
            OwnVehicle(
                { device + 3600.0 },
                { device.toDouble() },
                { 0L },
                main = { CoroutineScope(Dispatchers.Unconfined) },
                work = Dispatchers.Unconfined,
                details = { details },
            )
        fun OwnVehicle.marks() = requireNotNull(piece(requireNotNull(show()).middle)).marks
        fun assertAt(mark: LL, told: List<Double>?) {
            assertEquals(mark.lat, requireNotNull(told)[0], 2e-5)
            assertEquals(mark.lon, told[1], 2e-5)
        }
        // The ride of the journey.
        val planned = own()
        planned.follow(plan)
        go(planned, 60)
        assertEquals(key, planned.key)
        assertAt(marks[0], planned.marks().to)
        assertNull(planned.marks().from)

        // One of the vehicles around: in traffic it is known once it has stood at a stop, here from 1100 to 1120.
        val found = own()
        for (t in 960..1150) {
            device = t
            val (k, since) = if (t < 1120) 0 to t - 1000 else 1 to t - 1120
            val left = 100.0 - since
            val (metres, speed) =
                when {
                    since <= 0 -> 0.0 to 0.0
                    since < 10 -> since * since / 2.0 to since.toDouble()
                    left > 10 -> 50 + (since - 10) * 10.0 to 10.0
                    left > 0 -> 900 - left * left / 2 to left
                    else -> 900.0 to 0.0
                }
            found.at(east(900 * k + metres), speed)
            if (t % 10 == 0) found.know(listOf(vehicle("a", k + 1)))
        }
        assertEquals(key, found.key)
        assertAt(marks[0], found.marks().from)
        assertAt(marks[1], found.marks().to)
    }

    @Test
    fun theRulesAreToldHowFarOffTheSpeedMayBe() {
        val door = Rules.forTests!!
        val told = mutableListOf<JSONObject>()
        Rules.forTests = { question ->
            JSONObject(question).optJSONObject("own")?.optJSONObject("track")?.optJSONObject("fix")?.let(told::add)
            door(question)
        }
        val o = own()
        o.follow(plan)
        fun at(speedError: Float?) =
            o.fix(FixPolicy.sample(east(0.0), device++ * 1000L, 6f, 4f, 90f, speedError, null)!!)
        at(0.4f)
        at(null)
        assertEquals(2, told.size)
        assertEquals(0.4, told[0].getDouble("speedAccuracy"), 1e-6)
        assertFalse(told[1].has("speedAccuracy"))
        assertEquals(4.0, told[1].getDouble("speed"), 0.0)
    }

    @Test
    fun theTerrainHasItWhereThePhoneIsAndTheOthersByTheirTimes() {
        val o = own()
        val map = OwnOnMap(o, Fleet()) { null }.apply { start() }
        val terrain = terrainVehicles(own = o)
        terrain.start()
        fun metres(id: String) =
            terrain.bodies
                .single { it.entry.motion.vehicle.tripId == id }
                .let { b -> (b.ends[1] + b.ends[b.ends.size - 1]) / 2 }
                .let { lon -> Geo.distKm(zero, LL(zero.lat, lon)) * 1000 }
        o.follow(plan)
        // (the terrain alone tells of the vehicles while it is open)
        val driven =
            go(o, 50) {
                if (device == 960) terrain.told(listOf(vehicle("b", 1, 0.0003), vehicle("a", 1)), 4600, 0L)
            }
        assertEquals(key, o.key)
        terrain.at(4600.0, 5L)
        assertEquals(driven, metres("a"), 25.0)
        assertTrue(metres("b") < 30)
        assertNotNull(terrain.dot)
        assertEquals(driven, o.onMap!!.shown().getValue(key).second * 900, 25.0)
        // An answer without it: it goes on by the phone.
        terrain.told(listOf(vehicle("b", 1, 0.0003)), 4601, 1_000L)
        terrain.at(4601.0, 1_005L)
        assertEquals(driven, metres("a"), 25.0)
        // Once nothing is known of them it goes by its times again, and there is no dot in it.
        o.reset()
        terrain.at(4601.0, 1_010L)
        assertNull(terrain.dot)
        // (it does not leap back: it waits until its times have it there, and is at its stop with them)
        for (second in 1..119) terrain.at(4601.0 + second, 1_000L + second * 1_000L)
        val byTimes = terrainBodies(listOf(vehicle("a", 1)), 4600, 4720.0).single().ends
        val drawn = terrain.bodies.single { it.entry.motion.vehicle.tripId == "a" }.ends
        assertEquals(byTimes[1], drawn[1], 1e-5)
        terrain.stop()
        assertTrue(terrain.bodies.isEmpty())
        assertSame("the map under it goes on", map, o.onMap)
        terrain.start()
        o.onMap = null
        terrain.stop()
        assertNull("what is no longer the terrain's stays as it is", o.onMap)
    }

    @Test
    fun whoGetsOffBeforeTheirStopIsOffTheRoute() {
        val o = own()
        o.follow(plan)
        go(o, 50)
        assertTrue(o.status.isAboard && o.status.isUnderWay && o.status.wantsGps)
        // (it halts at the second stop, and they walk away from there)
        var metres = 450.0
        repeat(90) {
            device++
            val v = min(900 - metres, min(10.5, max(1.0, (900 - metres) / 6)))
            metres += v
            o.at(east(metres), v)
        }
        repeat(80) {
            device++
            o.at(TestTrips.north(stops[1], 1.4 * it), 1.4, 0f)
        }
        assertNull(o.key)
        assertNull(o.status.gotOff)
        assertEquals(key, o.status.gotOffEarly?.first)
        val tracker = Tracker()
        val now = (device + 3600) * 1000L
        val here = Fix(TestTrips.north(stops[1], 112.0), 6.0, now, 0f, 1.4f)
        fun isOff(status: OwnStatus): Boolean {
            tracker.update(model, here, now, own = status)
            return tracker.view!!.getBoolean("off")
        }
        assertFalse("by the distance alone they are not yet", isOff(o.status.copy(gotOffEarly = null)))
        assertTrue(isOff(o.status))
        assertFalse("they ride again", isOff(OwnStatus(id = key, isGoing = true, isAboard = true, isUnderWay = true)))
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
    fun whoWalksAwayOutOfSightOfTheSkyHasGotOffByWhatThePhoneFeels() {
        fun gotOff(walks: Boolean): String? {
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
            assertTrue(o.status.isNearExit)
            // (from here on no fix comes)
            val pieces = MotionPieces()
            var told = 0
            repeat(30) {
                for (k in 0 until 50) {
                    val t = device - 1 + k / 50.0
                    val up = 9.81 + if (walks) 3 * sin(4 * PI * t) else 0.0
                    val felt = pieces.sample(t, 0f, (0.6 * up).toFloat(), (0.8 * up).toFloat()) ?: continue
                    o.motion(felt, null)
                    told += felt.size
                }
                device++
            }
            assertTrue("$told of 1500 samples", told > 1470)
            return o.status.gotOff?.id
        }
        assertNull(gotOff(false))
        assertEquals(key, gotOff(true))
    }

    @Test
    fun getOffNowIsBookedForTheArrivalAndComesOnceAsItStandsThere() {
        val said = mutableListOf<Int>()
        var getOff = GetOffNow()
        fun look(t: Int, isThere: Boolean, ahead: Boolean = true) =
            GetOffLook("a", 0, 200.0, ahead, !ahead, isThere, false).let { l ->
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
        fun looks(own: OwnStatus): GetOffLook {
            val tracker = Tracker()
            tracker.update(model, null, 4_600_000L, own = own)
            return model.getOffLooks(tracker.view!!).single()
        }
        val l = looks(OwnStatus())
        assertEquals("$key|2", l.key)
        assertEquals(4820.0, l.arrivesS, 0.0)
        assertTrue(l.isAhead && !l.isThere && !l.isFar)
        assertTrue(looks(OwnStatus(id = key, standsAt = 2)).isThere)
        assertFalse(looks(OwnStatus(id = key, standsAt = 1)).isThere)
        // It stands at their stop, long before its time and without a fix: now is the time to say so, until they are
        // off it.
        val ride = Tracker()
        ride.update(model, null, 4_600_000L, own = OwnStatus(id = key, isAboard = true))
        ride.update(model, null, 4_600_000L, own = OwnStatus(id = key, standsAt = 2))
        val there = model.getOffLooks(ride.view!!).single()
        assertTrue(there.isThere && there.isAhead && !there.wasOn)
        ride.update(model, null, 4_600_000L, own = OwnStatus(gotOff = GotOff(key, 2, 4600.0, null)))
        val past = model.getOffLooks(ride.view!!).single()
        assertTrue(past.wasOn && !past.isAhead && !past.isThere)
        assertEquals(9.0, l.usual!!, 0.2)
    }

    /**
     * However they leave it: before it was said, or as it stands there and after. Closing the app says nothing anew.
     */
    @Test
    fun whoGetsOffIsToldOnceAndNotAgainAfterARestart() {
        val aboard = OwnStatus(id = key, isAboard = true)
        val stands = OwnStatus(id = key, standsAt = 2)
        val off = OwnStatus(gotOff = GotOff(key, 2, 4765.0, null))
        for (way in listOf(listOf(aboard, off, off), listOf(aboard, stands, stands, off))) {
            var tracker = Tracker()
            var getOff = GetOffNow()
            var t = 4755
            fun look(own: OwnStatus): GetOffLook {
                tracker.update(model, null, t * 1000L, own = own)
                return model.getOffLooks(tracker.view!!).single()
            }
            fun said(own: OwnStatus): Int {
                t += 5
                val l = listOf(look(own))
                val came = getOff.come(l, t.toDouble())
                return came.size + getOff.sync(l, t.toDouble()).count { !it.cancel && it.atS == null }
            }
            assertEquals("$way", listOf(0, 1) + List(way.size - 2) { 0 }, way.map(::said))
            // (nothing is known of the vehicle any more, and it has not arrived by its times yet)
            tracker = Tracker(known = Tracker.Known.parse(tracker.known.json().toString()))
            getOff = GetOffNow(getOff.state)
            val again = look(OwnStatus())
            assertTrue("$way", again.wasOn && !again.isAhead && !again.isThere)
            assertEquals("$way", List(12) { 0 }, List(12) { said(OwnStatus()) })
            assertTrue("past its time", t > 4820)
        }
    }

    @Test
    fun thePlanGoesByTheTripElseByTheJourney() {
        val p = plan!!
        assertEquals(listOf(1L, 2L), p.hops.map { it.seq })
        assertEquals(listOf(4600.0 to 4700.0, 4720.0 to 4820.0), p.hops.map { it.dep to it.arr })
        assertTrue(p.isLive)
        val planned = model.ownPlan(model.rides[0], leg, null) { stops }!!
        assertEquals(p.hops, planned.hops)
        assertFalse(planned.isLive || planned.isSure)
    }

    @Test
    fun aRideThatIsCancelledIsNotLookedForAndTheOneThatRunsIs() {
        fun leg(id: String, off: Boolean) = Leg.newBuilder().setRide(leg.toBuilder().setTripId(id).setCancelled(off))
        fun model(off: Boolean, live: Boolean? = null): TripModel {
            val told = live?.let { mapOf("first|$day" to LiveTrip(trip.toBuilder().setCancelled(it).build(), 0L)) }
            val j = Journey.newBuilder().addLegs(leg("first", off)).addLegs(leg("second", false)).build()
            return buildModel(j, told.orEmpty(), emptyMap(), 0)
        }
        fun TripModel.planned(key: String? = null, from: Int = 0) = ownRide(key, from, -1, 4_700_000L)?.leg?.tripId
        assertEquals("first", model(off = false).planned())
        assertNull("nor the one after it, before they are on the way there", model(off = true).planned())
        assertNull("as the last answer has it", model(off = false, live = true).planned())
        assertEquals("it runs after all", "first", model(off = true, live = false).planned())
        assertEquals("second", model(off = true).planned(from = 1))
        assertEquals("they sit in that one", "second", model(off = true).planned(key = "second|$day"))
        assertNull(model(off = true).planned(key = "first|$day"))
    }

    @Test
    fun theRideIsAsLongAsItsVehicleIsDrawn() {
        val root =
            generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "data/vehicles3d").isDirectory }
        // (another test's map may have looked for them already)
        VehicleBodies.forgetForTests()
        val plain = VehicleBodies.forLine(tram).length
        assertEquals(plain, plan!!.length, 0.0)
        try {
            VehicleBodies.learn { File(root, "data/vehicles3d/" + it.removePrefix("vehicles/")).inputStream() }
            val drawn = VehicleBodies.of(vehicle("a", 1)).length
            assertNotEquals("the operator's own is another one", plain, drawn, 0.1)
            assertEquals(drawn, plan!!.length, 0.0)
        } finally {
            VehicleBodies.forgetForTests()
        }
    }

    @Test
    fun whoHasGotOffIsOnTheWayFromThere() {
        val m = TestTrips.model()
        val now = (TestTrips.T + 700) * 1000
        assertEquals(1, describe(m, Tracker(), null, now, Extras()).legIndex)
        val tracker = Tracker(known = Tracker.Known(passed = 1))
        assertEquals(2, describe(m, tracker, null, now, Extras()).legIndex)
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
        fun look(arrives: Double, ahead: Boolean = true) = GetOffLook("a", 0, arrives, ahead, false, false, false)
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
        o.motion(listOf(OwnWire.Felt(device.toDouble(), 0.0, 0.0, 9.81)), 1.0)
        o.look()
        assertNull(o.show())
        assertNull(o.times())
        assertEquals(0, asked)
        assertEquals(OwnStatus(), o.status)
        assertNull(o.plan)
        val fleet = Fleet()
        val map = OwnOnMap(o, fleet) { null }.apply { start() }
        assertNull(fleet.own)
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
        val look = GetOffLook("a", 0, 200.0, true, false, true, false)
        assertTrue(getOff.sync(listOf(look), 200.0).isEmpty())
        assertTrue(getOff.booked.isEmpty())
    }
}

/** Google's polyline, latitude first: the other way round than [app.omniroute.santiago.kante.decodePath]. */
private fun encodeLL(points: List<LL>, precision: Int): String {
    var scale = 1.0
    repeat(precision) { scale *= 10 }
    val out = StringBuilder(points.size * 6)
    fun put(delta: Long) {
        var v = (delta shl 1) xor (delta shr 63)
        while (v >= 0x20) {
            out.append((((v and 0x1f) or 0x20) + 63).toInt().toChar())
            v = v ushr 5
        }
        out.append((v + 63).toInt().toChar())
    }
    var lat = 0L
    var lon = 0L
    for (p in points) {
        val a = (p.lat * scale).roundToLong()
        val b = (p.lon * scale).roundToLong()
        put(a - lat)
        put(b - lon)
        lat = a
        lon = b
    }
    return out.toString()
}
