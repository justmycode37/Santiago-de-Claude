package app.omniroute.santiago.tracking

import android.app.Application
import android.content.Context
import android.location.Location
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.PlanSession
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.startsElsewhere
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Place
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.RideLeg
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kante.v1.Via
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

/** A followed trip while they sit in another vehicle of its line than planned, from the fixes to what is kept. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowRideTest {
    @get:Rule val sharedRules = SharedRules.use()
    @get:Rule val folder = TemporaryFolder()

    private val app = ApplicationProvider.getApplicationContext<Application>()
    private val saved
        get() = app.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)

    private val now = System.currentTimeMillis()
    /** The bus they are on left Alpha this long ago (s). */
    private val dep = now / 1000 - 85
    private val planned = FastBus.ride("trip-10", dep + 300)
    private val ridden = FastBus.ride("trip-10b", dep)
    private var plan: LocalEngine.Answer = LocalEngine.Answer.None
    private val engine = PlanSession { plan }
    private val said = mutableListOf<String>()

    private fun journey(ride: RideLeg): Journey =
        Journey.newBuilder()
            .setId("test")
            .setDep(ride.from.dep)
            .setArr(ride.to.arr)
            .addLegs(Leg.newBuilder().setRide(ride))
            .build()

    @Before
    fun setUp() {
        ShadowAlarmManager.setAutoSchedule(false)
        val around =
            Vehicle.newBuilder()
                .setTripId(ridden.tripId)
                .setServiceDate(ridden.serviceDate)
                .setFrom(TestTrips.stopA.coord())
                .setTo(TestTrips.stopB.coord())
        engine.vehicles = {
            LocalEngine.Answer.Done(VehiclesResponse.newBuilder().addVehicles(around).build().toByteArray(), true)
        }
        engine.trips = { LocalEngine.Answer.Done(FastBus.trip(ridden).toByteArray(), true) }
        Follow.client = runBlocking { engine.offlineClient(folder.root) }
        Follow.onRide = { said += it }
        Follow.preferences(true, true, false, app, PlanOptions.getDefaultInstance())
        Follow.setAppVisible(true)
    }

    @After
    fun stop() {
        Follow.stop(app)
        Follow.own.reset()
        Follow.setAppVisible(false)
        Follow.client = null
        Follow.onRide = {}
        ShadowAlarmManager.setAutoSchedule(true)
    }

    /** The app goes on for so many hundredths of a second, or until it is [ready]: whether it was. */
    private fun pump(rounds: Int, ready: () -> Boolean = { false }): Boolean {
        val main = shadowOf(Looper.getMainLooper())
        val timer = CountDownLatch(1)
        repeat(rounds) {
            main.idle()
            if (ready()) return true
            timer.await(10L, TimeUnit.MILLISECONDS)
        }
        return false
    }

    private fun pumpUntil(what: String, rounds: Int = 300, ready: () -> Boolean) {
        if (!pump(rounds, ready)) fail("Timed out: $what")
    }

    /** The fixes of someone on the bus, so many seconds after it left, as the phone gives them. */
    private fun ride(seconds: IntProgression, dep: Long = this.dep) = seconds.forEach { k ->
        val at = FastBus.at(dep, dep + k)
        Follow.onLocation(
            Location("gps").apply {
                latitude = at.lat
                longitude = at.lon
                accuracy = 8f
                time = (dep + k) * 1000
            },
        )
    }

    /** Whole seconds since it left. */
    private val since
        get() = (System.currentTimeMillis() / 1000 - dep).toInt()

    private val rideNow
        get() = Follow.state.value!!.journey.getLegs(0).ride

    @Test
    fun theRideGoesByTheVehicleTheyAreOn() {
        Follow.start(app, journey(planned), "Alpha", "Gamma", startsElsewhere = false)
        val alarm = Follow.stopAlert.atMs
        // They look around by a fix no older than twenty seconds, and are sure by two fixes fifteen seconds apart, the
        // first of them five seconds after that look at the earliest: the last one comes while the test runs.
        ride(5..60 step 5)
        val looked = since - 18
        ride(looked..looked)
        pumpUntil("the vehicles around are looked at") { "GetTrip" in engine.localMethods }
        var next = looked + 1
        var round = 0
        // (one after the other, as the answer with their trip comes in between)
        pumpUntil("their trip is known", rounds = 3_000) {
            if (round++ % 5 == 0 && next <= since) {
                ride(next..next)
                next++
            }
            rideNow.tripId == ridden.tripId
        }
        assertEquals(ridden.to.arr, rideNow.to.arr)
        assertEquals("its leg keeps its number", 0, Follow.state.value!!.legIndex)
        assertEquals(listOf("Looks like you are on an earlier 10"), said)
        assertEquals(
            "the alarm for their stop is by its times",
            alarm - 300_000,
            Follow.stopAlert.atMs,
        )
        val kept = Journey.parseFrom(android.util.Base64.decode(saved.getString("journey", null), 2))
        assertEquals(ridden.tripId, kept.getLegs(0).ride.tripId)
        val again = Follow.replanRequest()!!.onboard
        assertEquals("another way goes on from the bus they are on", ridden.tripId, again.tripId)
        assertEquals(4, again.nextSeq)
        assertTrue(engine.remoteCalls.isEmpty())
        assertTrue("nothing to plan after it", engine.queries.isEmpty())
    }

    private fun Journey.through(station: String) =
        toBuilder().addVia(Via.newBuilder().setPlace(PlaceRef.newBuilder().setId(station).setName("Beta"))).build()

    /** Nothing is planned before they have answered. */
    @Test
    fun aNewPlanAsksAboutTheStopTheyRodeThrough() {
        val left = now / 1000 - 250
        val model = Planner(app, Follow.client!!)
        model.ready = true
        Follow.start(app, journey(FastBus.ride("trip-10", left)).through("st:Beta"), "Alpha", "Gamma")
        ride(205..245 step 5, left)
        pumpUntil("they are past Beta") { Follow.state.value!!.run { gps && legProgress > .55f } }
        fun planned(what: String, act: () -> Unit): List<String> {
            val before = engine.queries.size
            act()
            pumpUntil(what) { engine.queries.size > before && !model.loading }
            assertNull(model.viaQuestion)
            return engine.queries.last().viaList.map { it.place.id }
        }

        model.resumeDirections()
        assertEquals("Beta", model.viaQuestion!!.via.place.name)
        model.dismissViaQuestion()
        pump(20)
        assertNull(model.viaQuestion)
        assertTrue("put away, nothing is planned", engine.queries.isEmpty())

        model.resumeDirections()
        assertEquals(listOf("st:Beta"), planned("they have not been there") { model.viaQuestion!!.answer(false) })
        model.resumeDirections()
        assertEquals(emptyList<String>(), planned("they have") { model.viaQuestion!!.answer(true) })
        // Without an offer (it has lapsed) another way is planned from where they are.
        model.takeRideOffer()
        assertEquals(emptyList<String>(), planned("the offer is gone") { model.viaQuestion!!.answer(true) })
        assertEquals("trip-10", engine.queries.last().onboard.tripId)
        assertTrue(engine.remoteCalls.isEmpty())
    }

    /** [other] is offered to someone who follows [followed] through Beta: the way on from it is [onward]. */
    private fun offered(other: RideLeg, followed: RideLeg, looked: IntProgression, onward: RideLeg): RideOffer {
        val left = other.from.dep.toLong()
        val around =
            Vehicle.newBuilder()
                .setTripId(other.tripId)
                .setServiceDate(other.serviceDate)
                .setFrom(TestTrips.stopA.coord())
                .setTo(TestTrips.stopC.coord())
        engine.vehicles = {
            LocalEngine.Answer.Done(VehiclesResponse.newBuilder().addVehicles(around).build().toByteArray(), true)
        }
        engine.trips = { LocalEngine.Answer.Done(FastBus.trip(other).toByteArray(), true) }
        plan = way(onward)
        Follow.start(app, journey(followed).through("st:Beta"), "Alpha", "Gamma", startsElsewhere = false)
        ride(looked, left)
        var next = looked.last + 1
        var round = 0
        pumpUntil("the other bus is offered", rounds = 4_000) {
            if (round++ % 5 == 0 && next <= System.currentTimeMillis() / 1000 - left) {
                ride(next..next, left)
                next++
            }
            Follow.rideOffer != null
        }
        return Follow.rideOffer!!
    }

    private fun way(ride: RideLeg) = LocalEngine.Answer.Done(offer(journey(ride)).toByteArray(), true)

    private fun accepted(offer: RideOffer, been: Int?): RideTaken {
        val taken = CoroutineScope(Dispatchers.Main).async { Follow.acceptRideOffer(app, offer, been) }
        pumpUntil("an answer") { taken.isCompleted }
        return runBlocking { taken.await() }
    }

    /** The offer goes through Beta: having been there, they are taken on without it. */
    @Test
    fun anOfferIsPlannedAgainWithoutThePlacesTheyHaveBeenAt() {
        val other = FastBus.ride("trip-22", dep, name = "22")
        val onward = other.toBuilder().setFrom(other.getIntermediate(0)).clearIntermediate().build()
        val tapped = offered(other, planned, 5..60 step 5, onward)
        assertEquals(listOf("st:Beta"), tapped.journey.viaList.map { it.place.id })
        plan = LocalEngine.Answer.None
        assertEquals(RideTaken.FAILED, accepted(tapped, been = 1))
        assertEquals("the offer is still there", tapped.id, Follow.rideOffer?.id)
        plan = way(onward)
        for (been in 0..1) assertEquals(
            "another one than they tapped is on offer",
            RideTaken.GONE,
            accepted(tapped.copy(id = tapped.id - 1), been),
        )
        assertEquals(tapped.id, Follow.rideOffer?.id)
        assertEquals("trip-10", rideNow.tripId)
        assertEquals(RideTaken.TAKEN, accepted(tapped, been = 1))
        assertEquals("trip-22", rideNow.tripId)
        assertEquals(0, Follow.state.value!!.journey.viaCount)
        assertEquals("trip-22" to 0, engine.queries.last().run { onboard.tripId to viaCount })
        assertNull(Follow.rideOffer)
        assertTrue(engine.remoteCalls.isEmpty())
    }

    /** They rode through Beta, so the way on leaves it out: back to it takes far longer. */
    private fun offeredPastBeta(): RideOffer {
        val left = now / 1000 - 285
        val other = FastBus.ride("trip-22", left, name = "22")
        return offered(
            other,
            FastBus.ride("trip-10", left + 200),
            205..260 step 5,
            other.toBuilder().setFrom(other.getIntermediate(0)).clearIntermediate().build(),
        )
    }

    @Test
    fun aWayBackThatIsFarTooLateIsRefusedAndTheOfferStays() {
        val tapped = offeredPastBeta()
        assertEquals(0, tapped.journey.viaCount)
        val model = Planner(app, Follow.client!!)
        val messages = CopyOnWriteArrayList<String>()
        val scope = CoroutineScope(Dispatchers.Unconfined)
        scope.launch { model.effects.collect { if (it is Effect.Message) messages += it.text } }
        val back = tapped.journey.getLegs(0).ride.toBuilder()
        plan = way(back.setTo(back.to.toBuilder().setArr(back.to.arr + 3_000)).build())
        model.takeRideOffer()
        assertEquals("Beta", model.viaQuestion!!.via.place.name)
        model.viaQuestion!!.answer(false)
        pumpUntil("they are told") { messages.isNotEmpty() }
        assertTrue("$messages", messages.single().endsWith("no longer gets you there in time: route not changed"))
        assertEquals(listOf("st:Beta"), engine.queries.last().viaList.map { it.place.id })
        assertEquals("trip-10", rideNow.tripId)
        assertEquals(tapped.id, Follow.rideOffer?.id)
        // Where nobody could ask, it is taken as it was offered.
        val before = engine.queries.size
        assertEquals(RideTaken.TAKEN, accepted(tapped, been = null))
        assertEquals("trip-22" to 0, rideNow.tripId to Follow.state.value!!.journey.viaCount)
        assertEquals(before, engine.queries.size)
        scope.cancel()
    }

    @Test
    fun anOfferDeclinedWhileTheyAreAskedEndsQuietly() {
        offeredPastBeta()
        val model = Planner(app, Follow.client!!)
        val messages = CopyOnWriteArrayList<String>()
        val scope = CoroutineScope(Dispatchers.Unconfined)
        scope.launch { model.effects.collect { if (it is Effect.Message) messages += it.text } }
        val before = engine.queries.size
        model.takeRideOffer()
        val answer = model.viaQuestion!!.answer
        Follow.dismissRideOffer()
        answer(false)
        pump(30)
        assertEquals(emptyList<String>(), messages.toList())
        assertEquals("nothing is planned", before, engine.queries.size)
        assertEquals("trip-10", rideNow.tripId)
        scope.cancel()
    }

    /** While [act] runs, the rules refuse each message that says [what]. All that they were told is returned. */
    private fun refusing(what: String, act: () -> Unit): List<JSONObject> {
        val door = Rules.forTests!!
        val told = mutableListOf<JSONObject>()
        Rules.forTests = { q ->
            val step = JSONObject(q).optJSONObject("follow")?.optJSONObject("step")
            if (step != null) told += step
            door(if (step != null && what in q) q.replaceFirst("\"now\":", "\"now\":\"never\",\"was\":") else q)
        }
        try {
            act()
        } finally {
            Rules.forTests = door
        }
        return told
    }

    /** They are told, the offer stays, and it can be taken again. */
    @Test
    fun anOfferWhoseMessageIsRefusedIsNotTakenInSilence() {
        val tapped = offeredPastBeta()
        refusing("\"accept\":{") { assertEquals(RideTaken.FAILED, accepted(tapped, been = null)) }
        assertEquals("trip-10", rideNow.tripId)
        assertEquals(tapped.id, Follow.rideOffer?.id)
        assertEquals(RideTaken.TAKEN, accepted(tapped, been = null))
        assertEquals("trip-22", rideNow.tripId)
    }

    @Test
    fun aFixWhoseMessageIsRefusedIsHeardWithTheNext() {
        Follow.start(app, journey(planned), "Alpha", "Gamma")
        fun times(told: List<JSONObject>) =
            told
                .map { step -> step.getJSONArray("fixes") }
                .last { it.length() > 0 }
                .let { all ->
                    List(all.length()) { all.getJSONObject(it).getLong("t") / 1000 - dep }
                }
        assertEquals(listOf(10L), times(refusing("\"t\":") { ride(10..10) }))
        assertEquals(listOf(10L, 15L), times(refusing("nothing") { ride(15..15) }))
        assertEquals(listOf(20L), times(refusing("nothing") { ride(20..20) }))
    }

    /** What the rules know of them changes all along the way. The journey is not written again for that. */
    @Test
    fun theJourneyIsKeptOnceAndWhatIsKnownOfItAsItChanges() {
        Follow.start(app, journey(ridden), "Alpha", "Gamma")
        assertTrue(saved.contains("journey"))
        saved.edit().remove("journey").remove("kept").commit()
        Follow.preferences(true, false, false, app, PlanOptions.getDefaultInstance())
        ride(5..60 step 5)
        assertTrue(saved.contains("kept"))
        assertFalse(saved.contains("journey"))
    }

    /** An alarm that wakes the app later goes by what is kept: nothing is said to who has arrived. */
    @Test
    fun thatTheyArrivedIsKept() {
        val left = now / 1000 - 420
        Follow.start(app, journey(FastBus.ride("trip-10", left)), "Alpha", "Gamma")
        ride(300..350 step 5, left)
        assertFalse(saved.getBoolean("arrived", true))
        assertTrue(Follow.mayDeliverAlarm(app, saved.getString("alarmKey", null)!!))
        ride(355..415 step 5, left)
        assertTrue(saved.getBoolean("arrived", false))
        assertFalse(Follow.mayDeliverAlarm(app, saved.getString("alarmKey", null)!!))
    }

    private fun startOffRouteWalk(): (Int, Double) -> Unit {
        engine.pending = setOf("PlanWalk")
        val later = now / 1000 - 60 - TestTrips.T
        val walk = TestTrips.access().run { toBuilder().setDep((dep + later).toInt()).setArr((arr + later).toInt()) }
        val ride = TestTrips.ride(later)
        val whole =
            Journey.newBuilder()
                .setId("walk")
                .setDep(walk.dep)
                .setArr(ride.to.arr)
                .addLegs(Leg.newBuilder().setWalk(walk))
                .addLegs(Leg.newBuilder().setRide(ride))
        Follow.start(app, whole.build(), "Home", "Gamma", startsElsewhere = false)
        fun at(seconds: Int, north: Double) {
            val p = TestTrips.north(LL(46.95, 7.4405 + seconds * 0.00001), north)
            Follow.onLocation(
                Location("gps").apply {
                    latitude = p.lat
                    longitude = p.lon
                    accuracy = 8f
                    time = now + (seconds - 40) * 1000L
                },
            )
        }
        for (k in 0..4 step 2) at(k, 0.0)
        assertFalse(Follow.state.value!!.rerouting)
        for (k in 14..26 step 2) at(k, 80.0)
        assertTrue(Follow.state.value!!.rerouting)
        return ::at
    }

    @Test
    fun leavingWithoutAServiceCancelsThePendingWalk() {
        Follow.preferences(false, false, false, app, PlanOptions.getDefaultInstance())
        startOffRouteWalk()
        pumpUntil("walking detour") { engine.held.containsValue("PlanWalk") }
        Follow.setAppVisible(false)
        assertFalse(Follow.state.value!!.rerouting)
        pumpUntil("cancelled walking detour") { !engine.held.containsValue("PlanWalk") }
    }

    @Test
    fun aRefusedPauseDoesNotLeaveTheNextWalkWaitingForACancelledAnswer() {
        Follow.preferences(false, false, false, app, PlanOptions.getDefaultInstance())
        val at = startOffRouteWalk()
        pumpUntil("first detour") { engine.held.containsValue("PlanWalk") }
        refusing("\"walkPaused\":true") { Follow.setAppVisible(false) }
        pumpUntil("cancelled detour") { !engine.held.containsValue("PlanWalk") }

        Follow.setAppVisible(true)
        for (s in 28..40 step 2) at(s, 80.0)
        pumpUntil("new detour") { engine.held.containsValue("PlanWalk") }
    }

    /** It is said for as long as an answer would count, not until the engine has given one. */
    @Test
    fun reroutingEndsWhenTheyAreOnTheWayAgain() {
        val at = startOffRouteWalk()
        for (k in 34..40 step 2) at(k, 0.0)
        assertFalse(Follow.state.value!!.rerouting)
    }

    /** Picked elsewhere, the trip has nothing to say to someone who is not on its way yet. */
    @Test
    fun aTripPickedElsewhereLooksForNoVehicleBeforeTheyAreOnItsWay() {
        val far = Geo.offset(TestTrips.stopA, 0.0, 3_000.0)
        fun along(metres: Double) = Geo.offset(far, metres, 0.0)
        val beside =
            Vehicle.newBuilder()
                .setTripId(ridden.tripId)
                .setServiceDate(ridden.serviceDate)
                .setFrom(far.coord())
                .setTo(along(1_600.0).coord())
        engine.vehicles = {
            LocalEngine.Answer.Done(VehiclesResponse.newBuilder().addVehicles(beside).build().toByteArray(), true)
        }
        fun drive() {
            for (k in 5..84 step 5) Follow.onLocation(
                Location("gps").apply {
                    val at = along(8.0 * k)
                    latitude = at.lat
                    longitude = at.lon
                    accuracy = 8f
                    time = (dep + k) * 1000
                },
            )
        }
        Follow.start(app, journey(planned), "Alpha", "Gamma")
        assertTrue(saved.getBoolean("startsElsewhere", false))
        drive()
        pump(50)
        // (which vehicle they sit in is looked for all the same: that is no matter of the trip)
        assertTrue("no trip is looked at", engine.localMethods.none { it == "GetTrip" })
        assertNull(Follow.state.value!!.rideOffer)
        assertFalse(FollowNotice.OTHER_VEHICLE in Follow.state.value!!.notices)
        assertEquals(emptyList<String>(), said)
        // One from where they are does look at the vehicle beside them.
        Follow.start(app, journey(planned), "Alpha", "Gamma", startsElsewhere = false)
        drive()
        pumpUntil("the vehicle beside them is looked at") { "GetTrip" in engine.localMethods }
    }

    @Test
    fun whereATripStartsIsReadFromWhatWasPicked() {
        val here = Place.newBuilder().setName("Your location").build()
        val there = Place.newBuilder().setId("st:alpha").setName("Alpha").build()
        val aboard = journey(planned.toBuilder().setOnboard(true).build())
        assertFalse(Effect.Follow(journey(planned), here, there).startsElsewhere())
        assertTrue(Effect.Follow(journey(planned), there, there).startsElsewhere())
        assertFalse(Effect.Follow(aboard, there, there).startsElsewhere())
    }
}
