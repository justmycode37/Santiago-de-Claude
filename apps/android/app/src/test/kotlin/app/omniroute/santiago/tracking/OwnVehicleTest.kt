package app.omniroute.santiago.tracking

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.journeys.hearing
import app.omniroute.santiago.kante.HOP_PRECISION
import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.OwnOnMap
import app.omniroute.santiago.map.PlatformDetails
import java.util.Base64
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
import kante.v1.VehiclesResponse
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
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
    private val model = TestTrips.model(Journey.newBuilder().addLegs(Leg.newBuilder().setRide(leg)).build())
    private val plan
        get() = ownPlan(leg, null, trip)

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

    private fun answer(vararg all: Vehicle) = VehiclesResponse.newBuilder().setT(4600).addAllVehicles(all.asList()).build()

    private fun OwnVehicle.onMap(): JSONObject? = drawn(anew = true)?.let(::JSONObject)?.optJSONObject("own")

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
                if (device == 960) o.know(answer(vehicle("a", 1), vehicle("b", 1, 0.0003)))
                if (since == 0 && o.key != null) since = device
            }
        assertEquals(key, o.key)
        assertTrue("known at $since", since < 1012)

        val drawn = requireNotNull(o.onMap())
        assertEquals(key, drawn.getString("id"))
        assertEquals(metres, drawn.getDouble("share") * 900, 25.0)
        assertTrue(drawn.has("dot") && drawn.getJSONObject("hop").getInt("seq") == 1)
        val same = JSONObject(requireNotNull(o.drawn(anew = false))).getJSONObject("own")
        assertTrue("its way is told once", same.isNull("hop"))
    }

    @Test
    fun aMapTellsOfThoseThatMatterAndIsTakenAtItsWord() {
        val door = Rules.forTests!!
        val told = mutableListOf<String>()
        Rules.forTests = { question ->
            JSONObject(question).optJSONObject("own")?.optJSONObject("track")?.optString("known")?.let(told::add)
            door(question)
        }
        val o = own()
        assertNull("nobody knows where they are", o.looksRound)
        o.at(east(0.0), 0.0)
        assertEquals(east(0.0), o.looksRound)
        // (as `vehicles.near` says it)
        val sent = Base64.getEncoder().encodeToString(answer(vehicle("b", 1)).toByteArray())
        val near = JSONObject().put("around", JSONObject().put("tracker", o.tracker).put("answer", sent))
        val map = OwnOnMap(o)
        assertNull("they are in none", map.tells(anew = false))
        o.onMap = map
        o.follow(plan)
        val said = Rules.ask(RuleName.OWN, near).toString()
        go(o, 50) { o.know(said) }
        assertEquals(key, o.key)
        assertEquals("unread", setOf(said), told.filter { it.isNotEmpty() }.toSet())
        assertEquals("it may be another one", o.status.isLooking, requireNotNull(o.looksRound).lat > 0)
        map.sees("""[{"id":"$key","seq":1,"share":0.5}]""", "[46.9,7.4]")
        assertEquals(listOf(OwnWire.Shown(key, 1, 0.5)) to LL(46.9, 7.4), map.shown() to map.dot())
        map.sees(null, null)
        assertEquals(null to null, map.shown() to map.dot())
        assertTrue(JSONObject(requireNotNull(map.tells(anew = false))).has("own"))
        o.reset()
        assertEquals("told once more: nobody", """{"own":null}""", map.tells(anew = false))
        assertNull(map.tells(anew = false))
    }

    @Test
    fun aTramHaltsWithItsCabAtTheMarkOfItsLine() {
        fun e5(p: LL) = listOf(p.lon, p.lat).map { (it * 100_000).roundToInt() }
        val marks = listOf(904.0, 1804.0).map(::east)
        val file = JSONObject()
        for ((stop, mark) in stops.drop(1) zip marks) {
            file.put(e5(stop).joinToString(","), JSONObject().put("9", JSONArray(e5(mark))))
        }
        val details = PlatformDetails.read(JSONObject().put("tramMarks", file))
        val o =
            OwnVehicle(
                { device + 3600.0 },
                { device.toDouble() },
                { 0L },
                main = { CoroutineScope(Dispatchers.Unconfined) },
                work = Dispatchers.Unconfined,
                details = { details },
            )
        o.follow(plan)
        go(o, 60)
        val told = requireNotNull(o.onMap()).getJSONObject("hop").getJSONObject("marks")
        val to = told.getJSONArray("to")
        assertEquals(marks[0].lat, to.getDouble(0), 2e-5)
        assertEquals(marks[0].lon, to.getDouble(1), 2e-5)
        assertTrue(told.isNull("from"))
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
        val now = device * 1000L
        val here = Fix(TestTrips.north(stops[1], 112.0), 6.0, now, 0f, 1.4f)
        fun isOff(tracker: Long?) =
            Followed(model, Following.Host(offset = 3_600_000L, own = tracker)).show(now + 3_600_000L, here).off
        assertFalse("by the distance alone they are not yet", isOff(null))
        assertTrue(isOff(o.tracker))
    }

    @Test
    fun whoStaysAtTheStopIsInNone() {
        val o = own()
        o.follow(plan)
        device = 960
        while (device < 1100) {
            if (device % 15 == 0) o.know(answer(vehicle("a", 1), vehicle("b", 1, 0.0003)))
            o.at(east((device % 3).toDouble()), 0.0, null)
            device++
        }
        assertNull(o.key)
        assertFalse(o.status.isGoing)
        assertNull(o.onMap())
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
        assertNull(o.onMap())
    }

    @Test
    fun thePlanGoesByTheTripElseByTheJourney() {
        val p = plan!!
        assertEquals(listOf(1L, 2L), p.hops.map { it.seq })
        assertEquals(listOf(4600.0 to 4700.0, 4720.0 to 4820.0), p.hops.map { it.dep to it.arr })
        assertTrue(p.isLive)
        val planned = ownPlan(leg, null, null)!!
        assertEquals(p.hops, planned.hops)
        assertFalse(planned.isLive || planned.isSure)
    }

    @Test
    fun aRideThatIsCancelledByTheLastAnswerIsNotLookedFor() {
        fun planned(off: Boolean): String? {
            val told = trip.toBuilder().setCancelled(off).build()
            // (what the plan said of it is older)
            val j = Journey.newBuilder().addLegs(Leg.newBuilder().setRide(leg.toBuilder().setCancelled(!off))).build()
            return TestTrips.model(j.hearing(told)).ownRide(null, 0, -1, 4_700_000L)?.leg?.tripId
        }
        assertNull(planned(off = true))
        assertEquals("it runs after all", "a", planned(off = false))
    }

    @Test
    fun whatThePhoneFeelsIsHandedOnInPiecesWithNothingLost() {
        val pieces = MotionPieces()
        val handed = (0..30).mapNotNull { pieces.sample(it / 32.0, it.toFloat(), 0f, 9.81f) }
        assertEquals("each is 0.4 s long", listOf(14, 14), handed.map { it.size })
        assertEquals((0..27).map { it / 32.0 }, handed.flatten().map { it.t })
    }

    @Test
    fun whoHasGotOffIsOnTheWayFromThere() {
        val m = TestTrips.model()
        val now = (TestTrips.T + 700) * 1000
        assertEquals(1, m.state(now).legIndex)
        val trip = Followed(m, kept = """{"passed":"${TestTrips.ride().key}"}""")
        assertEquals(2, trip.state(now).legIndex)
        assertNotEquals(1, trip.show(now, TestTrips.fix(TestTrips.stopC, TestTrips.T + 700)).track?.i)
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
    fun switchedOffNothingIsAskedOrDrawn() {
        OwnSwitch.isOn = false
        var asked = 0
        Rules.forTests = {
            asked++
            null
        }
        val o = own()
        o.follow(plan)
        go(o, 50) { o.know(answer(vehicle("a", 1))) }
        o.motion(listOf(OwnWire.Felt(device.toDouble(), 0.0, 0.0, 9.81)), 1.0)
        o.look()
        assertNull(o.onMap())
        assertEquals(0, asked)
        assertEquals(OwnStatus(), o.status)
        assertNull(o.plan)
    }

    @Test
    fun withoutTheRulesNothingIsKnownAndNothingThrown() {
        // (a computer has no library to look for)
        Rules.forTests = { null }
        val o = own()
        o.follow(plan)
        go(o, 50) { o.know(answer(vehicle("a", 1))) }
        assertEquals(OwnStatus(), o.status)
        assertNull(o.onMap())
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
