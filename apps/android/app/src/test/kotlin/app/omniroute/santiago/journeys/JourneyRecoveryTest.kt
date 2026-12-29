package app.omniroute.santiago.journeys

import android.os.Looper
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.Locate
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.CachedPlanSession
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.system.Fix
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.ui.openJourneyOptions
import app.omniroute.santiago.ui.openJourneyTime
import app.omniroute.santiago.ui.replanJourneyPreservingConstraints
import com.google.protobuf.MessageLite
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.Journey
import kante.v1.OnboardRef
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.WalkKind
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Recovery from a disrupted or ended journey ("Replan" / "Update route") through the real [Planner]. Every journey here
 * is placed at the fixed instant [T], which is also the `nowSec` of the recovery, so no test depends on the wall clock.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h800dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JourneyRecoveryTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private data class PlanCall(val request: PlanRequest, val cached: Boolean)

    private val requests = CopyOnWriteArrayList<PlanCall>()

    private val bern = station("Bern", "st:Parentch:1:sloid:7000", 46.9487, 7.4392)
    private val zurich = station("Zürich HB", "st:Parentch:1:sloid:3000", 47.3782, 8.5402)
    private val basel = station("Basel SBB", "st:Parentch:1:sloid:2000", 47.5476, 7.5896)
    private val geneva = station("Genève", "st:Parentch:1:sloid:1000", 46.2102, 6.1424)
    private val onboardRef = OnboardRef.newBuilder().setTripId("o1").setServiceDate("20270115").build()

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun station(name: String, id: String, lat: Double, lon: Double): Place =
        Place.newBuilder().setName(name).setId(id).setPos(coord(lat, lon)).setKind(PlaceKind.PLACE_KIND_STATION).build()

    private fun planner(): Planner {
        val reply = offer(trip("fresh", ride("f1", 900, 4500))).toBuilder().setFrom(bern).setTo(zurich).build()
        val cache = CachedPlanSession { query ->
            requests += PlanCall(query, cached = true)
            LocalEngine.Answer.Done(reply.toByteArray(), false)
        }
        val client =
            KanteClient(
                sides = runBlocking { cache.sides(host.get().cacheDir) },
                http =
                    OkHttpClient.Builder()
                        .addInterceptor { chain ->
                            val req = chain.request()
                            val body: MessageLite =
                                when (req.url.pathSegments.last()) {
                                    "Plan" -> {
                                        val b = Buffer()
                                        req.body!!.writeTo(b)
                                        b.skip(5)
                                        requests += PlanCall(PlanRequest.parseFrom(b.readByteArray()), cached = false)
                                        reply
                                    }
                                    else -> throw java.io.IOException("Unexpected RPC")
                                }
                            val frame = Buffer()
                            frame.writeByte(0).writeInt(body.toByteArray().size).write(body.toByteArray())
                            frame
                                .writeByte(128)
                                .writeInt("grpc-status: 0\r\n".length)
                                .write("grpc-status: 0\r\n".toByteArray())
                            Response.Builder()
                                .request(req)
                                .protocol(Protocol.HTTP_2)
                                .code(200)
                                .message("OK")
                                .header("Content-Type", "application/grpc-web+proto")
                                .body(frame.readByteArray().toResponseBody())
                                .build()
                        }
                        .build(),
            )
        return Planner(host.get().application, client).also { it.ready = true }
    }

    /** Details of [journey] opened over a results list that contains it, as after "Plan" then "Details". */
    private fun showDetails(model: Planner, journey: Journey, from: Place?, to: Place?) {
        model.plan = offer(journey)
        model.active = journey
        model.plannedFrom = from
        model.plannedTo = to
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Details)
    }

    /** A fix [ageMs] old; Planner treats anything older than two minutes as not current. */
    private fun fixAt(lat: Double, lon: Double, ageMs: Long = 0L) =
        Fix(coord(lat, lon), 10f, SystemClock.elapsedRealtime() - ageMs, null, null)

    private fun replan(model: Planner, journey: Journey, from: Place?, to: Place?): Int {
        val before = requests.size
        replanJourneyPreservingConstraints(model, journey, from, to, nowSec = T)
        return before
    }

    private fun awaitPlan(model: Planner, before: Int, cached: Boolean): PlanRequest {
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            (requests.size > before || model.planError != null) && !model.loading
        }
        assertNull(model.planError)
        assertEquals("One plan, with no fallback", before + 1, requests.size)
        val call = requests[before]
        assertEquals("CachedPlan must handle private journeys", cached, call.cached)
        assertEquals(!cached, model.snapshot().publicRequest)
        return call.request
    }

    private fun awaitPublicPlan(model: Planner, before: Int, from: Place): PlanRequest {
        val request = awaitPlan(model, before, cached = false)
        assertEquals(from.pos, model.plannedFrom?.pos)
        assertEquals(zurich.pos, model.plannedTo?.pos)
        assertEquals(PlaceRef.newBuilder().setId(from.id).setExact(true).build(), request.from)
        assertEquals(PlaceRef.newBuilder().setId(zurich.id).build(), request.to)
        return request
    }

    private fun assertNoRequest() {
        repeat(10) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(20)
        }
        assertTrue("No plan may be requested yet: $requests", requests.isEmpty())
    }

    // ---- 1. A GPS start is re-acquired, never replaced by an old coordinate

    @Test
    fun staleLiveStartIsNotPinnedAndIsReacquiredThroughLocate() {
        val model = planner()
        val journey = trip("cancelled", ride("c1", 600, 1800) { setCancelled(true) })
        val oldSpot = coordinatePlace(coord(46.2102, 6.1424), "Your location")
        model.destination = zurich
        showDetails(model, journey, oldSpot, zurich)

        // No usable fix: the old spot must not become the start. The existing location request takes over.
        model.fix = fixAt(46.2102, 6.1424, ageMs = 10 * 60_000L)
        replan(model, journey, oldSpot, zurich)
        assertNull("The remembered coordinate must not be pinned as an explicit start", model.origin)
        assertTrue("Planning waits for a position", model.waitingFor is Locate.PlanStart)
        assertNoRequest()
        assertEquals("The journey on screen stays until a position arrives", Panel.Details, model.panel)

        // A current fix is used as it is, at the place you are now.
        model.waitingFor = null
        model.fix = fixAt(46.0, 8.95)
        val before = replan(model, journey, oldSpot, zurich)
        val from = awaitPlan(model, before, cached = true).from.pos
        assertEquals(46.0, from.lat, 1e-6)
        assertEquals(8.95, from.lon, 1e-6)
        assertNull(model.origin)
    }

    @Test
    fun savedAndSharedStartsStayFixedEvenWithoutAFix() {
        val model = planner()
        val journey = trip("cancelled", ride("c1", 600, 1800) { setCancelled(true) })
        val home =
            Place.newBuilder()
                .setName("Home")
                .setId("addr:home-1")
                .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                .setPos(coord(47.5596, 7.5886))
                .build()
        // A link can carry its sender's live start under this title. For you it is a fixed point.
        val shared = Place.newBuilder().setName("Your location").setPos(coord(46.0, 8.95)).build()
        for (start in listOf(home, shared)) {
            model.origin = start
            model.destination = zurich
            showDetails(model, journey, start, zurich)
            model.fix = fixAt(46.2102, 6.1424, ageMs = 10 * 60_000L)
            val before = replan(model, journey, start, zurich)
            val request = awaitPlan(model, before, cached = true)
            assertEquals(start.pos, request.from.pos)
            assertEquals(start, model.origin)
        }
    }

    // ---- 2. Details reopened over a plan that was closed: the leftover search is not routed

    @Test
    fun detailsWithoutAPlanReplanItsOwnEndsAndLeaveTheClosedSearchAlone() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        // What closing B (planned while trip A was followed) leaves behind on the model.
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.onboard = onboardRef
        model.onLine = "IC 5"
        model.settings.rememberTimeMode(true)
        model.plan = null
        model.plannedFrom = bern
        model.plannedTo = zurich
        model.active = tripA
        model.stack.clear()
        model.stack.add(Panel.Details)

        val before = replan(model, tripA, bern, zurich)
        val req = awaitPublicPlan(model, before, bern)
        assertFalse("B's ride must not be planned from", req.hasOnboard())
        assertFalse("A has no known depart/arrive query, so it leaves now", req.hasTime())
        assertFalse(req.arriveBy)
        assertEquals(zurich, model.destination)
        assertEquals(bern, model.origin)
        assertNull(model.time)
        assertFalse(model.arriveBy)
        assertNull(model.onboard)
        assertTrue("No time mode is stored by a recovery", model.settings.lastArriveBy)
        assertTrue(model.library.recents.none { it.destination?.id == geneva.id })
        assertTrue(model.library.recents.any { it.destination?.id == zurich.id })
    }

    @Test
    fun detailsWithoutAPlanOrOwnDestinationRouteNothing() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.plan = null
        model.active = tripA
        model.stack.clear()
        model.stack.add(Panel.Details)

        replan(model, tripA, bern, null)

        assertNoRequest()
        assertEquals("B stays untouched", geneva, model.destination)
        assertEquals(T + 5400, model.time)
        assertTrue(model.library.recents.isEmpty())
    }

    @Test
    fun aLiveUpdatedCopyOfTheJourneyStillOwnsThePlanItIsListedIn() {
        val model = planner()
        val listed = trip("trip-a", ride("a1", 600, 2400) { setCancelled(true) })
        // A live refresh keeps the rides but may give the journey a new id and new proto instance.
        val refreshed = listed.toBuilder().setId("trip-a-refreshed").build()
        val asked = T + 300
        model.origin = basel
        model.destination = zurich
        model.time = asked
        showDetails(model, listed, bern, zurich)
        model.plan = offer(refreshed)

        val before = replan(model, listed, bern, zurich)
        val request = awaitPublicPlan(model, before, basel)
        assertEquals("The original query is kept, not reset like a foreign one", asked, request.time)
    }

    // ---- 3. Depart-at recovery keeps the original query

    @Test
    fun departAtMissedTransferKeepsTheQueryAndTheSavedTimeMode() {
        val model = planner()
        val missed =
            trip("missed", ride("m1", 600, 1200), walk(1200, 300), ride("m2", 1320, 2100)).changesSaid(stand = false)
        assertEquals(
            JourneyCannotStartReason.MISSED,
            journeyCannotStartReason(missed, transfers(missed.parts()), T.toLong()),
        )
        // The first leg departs at T + 600 and is still fine. The old +60 s rule asked from T + 660.
        val asked = T + 300
        model.settings.rememberTimeMode(true)
        model.origin = bern
        model.destination = zurich
        model.time = asked
        model.arriveBy = false
        showDetails(model, missed, bern, zurich)

        val before = replan(model, missed, bern, zurich)
        val request = awaitPublicPlan(model, before, bern)

        assertEquals(asked, request.time)
        assertFalse(request.arriveBy)
        assertEquals(asked, model.time)
        assertTrue("A recovery never writes the time mode", model.settings.lastArriveBy)
    }

    @Test
    fun departAtInThePastBecomesLeaveNowWithoutSavingATimeMode() {
        val model = planner()
        val cancelled = trip("cancelled", ride("c1", 600, 1800) { setCancelled(true) })
        model.settings.rememberTimeMode(true)
        model.origin = bern
        model.destination = zurich
        model.time = T - 1800
        model.arriveBy = false
        showDetails(model, cancelled, bern, zurich)

        val before = replan(model, cancelled, bern, zurich)
        val request = awaitPublicPlan(model, before, bern)

        assertFalse("Nothing is asked for a time that has passed", request.hasTime())
        assertNull(model.time)
        assertTrue(model.settings.lastArriveBy)
    }

    @Test
    fun arriveByRecoveryKeepsItsArrivalTime() {
        val model = planner()
        val cancelled = trip("cancelled", ride("c1", 600, 1800) { setCancelled(true) })
        val target = T + 5400
        model.origin = bern
        model.destination = zurich
        model.time = target
        model.arriveBy = true
        showDetails(model, cancelled, bern, zurich)
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Board(bern))
        model.stack.add(Panel.Details)

        val before = replan(model, cancelled, bern, zurich)
        val request = awaitPublicPlan(model, before, bern)

        assertTrue(request.arriveBy)
        assertEquals(target, request.time)
        assertEquals("", request.page)
    }

    // ---- 4. An on-board plan is only continued while its ride is still valid

    @Test
    fun cancelledOnboardRideIsDroppedAndPlannedFromTheLiveFix() {
        val model = planner()
        val boarded =
            trip(
                "onboard-cancelled",
                ride("o1", -300, 900) {
                    setOnboard(true)
                    setCancelled(true)
                },
            )
        val vehicle =
            Place.newBuilder()
                .setId("coord:46.950000,7.440000")
                .setKind(PlaceKind.PLACE_KIND_COORD)
                .setName("On board IC 1 to Zürich HB")
                .setPos(coord(46.95, 7.44))
                .build()
        model.destination = zurich
        model.onboard = onboardRef
        model.onLine = "IC 1"
        showDetails(model, boarded, vehicle, zurich)
        model.fix = fixAt(47.05, 8.3)

        val before = replan(model, boarded, vehicle, zurich)
        val request = awaitPlan(model, before, cached = true)

        assertNull(model.onboard)
        assertEquals("", model.onLine)
        assertFalse(request.hasOnboard())
        assertEquals(coord(47.05, 8.3), request.from.pos)
        assertNull("The vehicle's stop is not a place you chose", model.origin)
    }

    @Test
    fun cancelledOnboardRideWithoutAFixAsksForLocationInsteadOfRidingOn() {
        val model = planner()
        val boarded =
            trip(
                "onboard-cancelled",
                ride("o1", -300, 900) {
                    setOnboard(true)
                    setCancelled(true)
                },
            )
        model.destination = zurich
        model.onboard = onboardRef
        showDetails(model, boarded, null, zurich)
        model.fix = null

        replan(model, boarded, null, zurich)

        assertNull(model.onboard)
        assertTrue(model.waitingFor is Locate.PlanStart)
        assertNoRequest()
    }

    @Test
    fun endedOnboardJourneyDropsTheRideAndPlansFromNow() {
        val model = planner()
        val ended = trip("onboard-ended", ride("o1", -1800, -600) { setOnboard(true) })
        model.destination = zurich
        model.onboard = onboardRef
        showDetails(model, ended, null, zurich)
        model.fix = fixAt(47.05, 8.3)

        val before = replan(model, ended, null, zurich)
        val request = awaitPlan(model, before, cached = true)

        assertNull(model.onboard)
        assertFalse(request.hasOnboard())
        assertEquals(coord(47.05, 8.3), request.from.pos)
        assertFalse(request.hasTime())
    }

    @Test
    fun onboardRideIsKeptWhenOnlyALaterChangeIsDisrupted() {
        val model = planner()
        val later =
            trip(
                    "onboard-later-missed",
                    ride("o1", -600, 0) { setOnboard(true) },
                    walk(0, 300),
                    ride("o2", 120, 900),
                )
                .changesSaid(stand = false)
        assertEquals(
            JourneyCannotStartReason.MISSED,
            journeyCannotStartReason(later, transfers(later.parts()), T.toLong()),
        )
        model.destination = zurich
        model.onboard = onboardRef
        model.onLine = "IC 1"
        showDetails(model, later, null, zurich)

        val before = replan(model, later, null, zurich)
        val request = awaitPlan(model, before, cached = true)

        assertTrue(request.hasOnboard())
        assertEquals("o1", request.onboard.tripId)
        assertFalse(request.hasFrom())
        assertEquals(onboardRef, model.onboard)
        assertEquals("IC 1", model.onLine)
    }

    // ---- 5. More -> Date and time, Travel options, and shareRecord stay bound to the displayed journey

    @Test
    fun aNearbyBoardKeepsItsTripStopsAndDirectionsLocal() {
        val model = planner()
        model.push(Panel.Nearby)
        model.show(bern)
        assertTrue((model.panel as Panel.Board).localOnly)
        model.ride("train", "20270115")
        assertTrue((model.panel as Panel.TripInfo).localOnly)
        model.show(zurich)
        assertTrue((model.panel as Panel.Board).localOnly)
        model.origin = basel
        model.choose(zurich)
        awaitPlan(model, 0, cached = true)
    }

    @Test
    fun guidanceTimeDraftUsesJoinedEndpointsOnlyOnSubmitAndKeepsStationPairsPrivate() {
        val model = planner()
        val friend = trip("friend", ride("IC", 900, 3900))
        val mine = trip("own", ride("S3", 300, 700), friend.getLegs(0))
        model.origin = basel
        model.destination = geneva
        model.onboard = onboardRef
        model.time = T + 60
        model.active = friend
        model.stack.add(Panel.FollowRide)
        model.showJoinPreview(
            JoinPreview(friend, JoinOption(mine, checked = true), bern, zurich).apply {
                startedAtMs = 42
            },
        )
        val follow = FollowState(mine, 0, null, null, startedAtMs = 42)
        val pages = model.snapshot().pagesList
        model.editJourneyTime(mine.arr, true, follow)
        assertEquals(bern, model.tappedTime?.guidance?.from)
        assertEquals(zurich, model.tappedTime?.guidance?.to)
        assertEquals(pages, model.snapshot().pagesList)
        assertTrue(model.back())
        assertNull(model.tappedTime)
        assertEquals(basel, model.origin)
        assertEquals(geneva, model.destination)
        assertEquals(onboardRef, model.onboard)
        assertEquals(T + 60, model.time)

        model.editJourneyTime(mine.arr, true, follow)
        model.updateTime(T + 4200, true)
        val request = requireNotNull(model.request)
        val cached = awaitPlan(model, 0, cached = true)
        assertEquals(request.from, cached.from)
        assertEquals(request.to, cached.to)
        assertEquals(bern.pos, request.from.pos)
        assertEquals(zurich.id, request.to.id)
        assertEquals(T + 4200, request.time)
        assertTrue(request.arriveBy)
        assertFalse(request.hasOnboard())
        assertFalse(model.snapshot().publicRequest)
    }

    @Test
    fun guidanceWithTheSameRidesUsesTheCurrentFixOnlyForTheJoinedStart() {
        val model = planner()
        model.origin = bern
        model.destination = zurich
        model.route()
        awaitPublicPlan(model, 0, bern)
        val publicRide = requireNotNull(model.active)
        val follow = FollowState(publicRide, 0, null, null, startedAtMs = 42)
        assertTrue(requireNotNull(model.guidanceQuery(follow)).publicTrip)
        val oldSpot = coordinatePlace(basel.pos, "Your location")
        model.showJoinPreview(
            JoinPreview(publicRide, JoinOption(publicRide, checked = true), oldSpot, zurich).apply { startedAtMs = 42 },
        )
        model.fix = fixAt(46.0, 8.95)
        model.editJourneyTime(publicRide.dep, false, follow)
        assertNull(requireNotNull(model.tappedTime?.guidance).from)
        model.updateTime(null, false)
        assertEquals(model.fix?.point, requireNotNull(model.request).from.pos)
        assertEquals(model.fix?.point, awaitPlan(model, 1, cached = true).from.pos)
        assertFalse(model.snapshot().publicRequest)
    }

    @Test
    fun guidanceAfterAcceptingAnotherRideUsesTheNewBoardingAndAlightingStops() {
        val model = planner()
        model.origin = basel
        model.destination = geneva
        model.plannedFrom = basel
        model.plannedTo = geneva
        model.active = trip("friend", ride("IC", 900, 3900))
        model.stack.add(Panel.FollowRide)
        val other =
            ride("RE", 1200, 4200) {
                setOnboard(true)
                setFrom(from.toBuilder().setQuay(from.quay.toBuilder().setStationId(bern.id).setPos(bern.pos)))
                setTo(to.toBuilder().setQuay(to.quay.toBuilder().setStationId(zurich.id).setPos(zurich.pos)))
            }
        val replacement = trip("replacement", other)
        model.editJourneyTime(replacement.dep, false, FollowState(replacement, 0, null, null))
        model.updateTime(null, false)
        val request = requireNotNull(model.request)
        val cached = awaitPlan(model, 0, cached = true)
        assertEquals(request.from, cached.from)
        assertEquals(request.to, cached.to)
        assertEquals(bern.pos, request.from.pos)
        assertEquals(zurich.id, request.to.id)
        assertFalse(request.hasTime())
        assertFalse(model.snapshot().publicRequest)
    }

    @Test
    fun moreTimeOnDetachedDetailsReroutesDisplayedJourneyNotClosedSearch() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        model.settings.update(model.settings.prefs.copy(wheelchair = true, extraChangeMin = 5))
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.onboard = onboardRef
        model.onLine = "IC 5"
        model.plan = null
        model.plannedFrom = bern
        model.plannedTo = zurich
        model.active = tripA
        model.stack.clear()
        model.stack.add(Panel.Details)

        openJourneyTime(model, tripA, bern, zurich)
        assertEquals(Panel.Time, model.panel)
        assertEquals(zurich, model.destination)
        assertEquals(bern, model.origin)
        assertNull(model.time)
        assertFalse(model.arriveBy)
        assertNull(model.onboard)

        val before = requests.size
        val chosenTime = T + 1800
        model.updateTime(chosenTime, false)
        val req = awaitPublicPlan(model, before, bern)
        assertFalse(req.hasOnboard())
        assertEquals(chosenTime, req.time)
        assertFalse(req.arriveBy)
        assertTrue(req.options.wheelchair)
        assertEquals(300, req.options.transferMarginS)
        assertTrue(model.library.recents.none { it.destination?.id == geneva.id })
        assertTrue(model.library.recents.any { it.destination?.id == zurich.id })
    }

    @Test
    fun moreOptionsOnDetachedDetailsReroutesDisplayedJourneyAndPreservesFollowGuidance() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.onboard = onboardRef
        model.onLine = "IC 5"
        model.plan = null
        model.plannedFrom = bern
        model.plannedTo = zurich
        model.active = tripA
        model.stack.clear()
        model.stack.add(Panel.FollowRide)
        model.stack.add(Panel.Details)

        // While still following A, Travel options saves constraints and returns without discarding guidance.
        openJourneyOptions(model, tripA, bern, zurich)
        assertEquals(Panel.Options, model.panel)
        assertTrue(model.editingGuidance)
        model.applyTravelPreferences(model.settings.prefs.copy(wheelchair = true))
        assertNoRequest()
        assertTrue(model.settings.prefs.wheelchair)
        assertEquals(listOf(Panel.FollowRide, Panel.Details), model.stack.toList())

        // After stopping follow with stale closed-plan B still on the model, applying options routes A.
        model.stack.removeAll { it == Panel.FollowRide }
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.onboard = onboardRef
        model.onLine = "IC 5"

        openJourneyOptions(model, tripA, bern, zurich)
        assertEquals(Panel.Options, model.panel)
        assertFalse(model.editingGuidance)
        val before = requests.size
        model.applyTravelPreferences(model.settings.prefs.copy(extraChangeMin = 5))
        val req = awaitPublicPlan(model, before, bern)
        assertFalse(req.hasOnboard())
        assertFalse(req.hasTime())
        assertFalse(req.arriveBy)
        assertTrue(req.options.wheelchair)
        assertEquals(300, req.options.transferMarginS)
        assertTrue(model.library.recents.none { it.destination?.id == geneva.id })
        assertTrue(model.library.recents.any { it.destination?.id == zurich.id })
    }

    @Test
    fun moreActionsOnDetachedLiveStartPreserveGpsIntentInsteadOfRoutingClosedOrigin() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        val oldSpot = coordinatePlace(coord(46.2102, 6.1424), "Your location")
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.plan = null
        model.plannedFrom = oldSpot
        model.plannedTo = zurich
        model.active = tripA
        model.stack.clear()
        model.stack.add(Panel.Details)

        // Without a current fix, neither B's origin nor the stale GPS coordinate is pinned.
        model.fix = fixAt(46.2102, 6.1424, ageMs = 10 * 60_000L)
        openJourneyTime(model, tripA, oldSpot, zurich)
        assertNull(model.origin)
        assertEquals(zurich, model.destination)
        model.updateTime(T + 1800, false)
        assertTrue(model.waitingFor is Locate.PlanStart)
        assertNoRequest()
        assertNull(model.origin)

        // With a current fix, Travel options reroutes A from the live position with updated constraints.
        model.waitingFor = null
        model.fix = fixAt(46.0, 8.95)
        openJourneyOptions(model, tripA, oldSpot, zurich)
        val before = requests.size
        model.applyTravelPreferences(model.settings.prefs.copy(wheelchair = true))
        val req = awaitPlan(model, before, cached = true)
        assertEquals(zurich.id, req.to.id)
        assertEquals(46.0, req.from.pos.lat, 1e-6)
        assertEquals(8.95, req.from.pos.lon, 1e-6)
        assertTrue(req.options.wheelchair)
        assertNull(model.origin)
    }

    @Test
    fun moreActionsOnDetachedDetailsWithoutOwnDestinationNeverRerouteClosedSearch() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.onboard = onboardRef
        model.plan = null
        model.active = tripA
        model.stack.clear()
        model.stack.add(Panel.Details)

        openJourneyOptions(model, tripA, bern, null)
        assertNull(model.destination)
        assertNull(model.origin)
        assertNull(model.time)
        assertFalse(model.arriveBy)
        model.applyTravelPreferences(model.settings.prefs.copy(wheelchair = true))
        assertNoRequest()
        assertTrue(model.settings.prefs.wheelchair)

        openJourneyTime(model, tripA, bern, null)
        model.updateTime(T + 1800, false)
        assertNoRequest()
    }

    @Test
    fun moreActionsOnSportDetailPreserveParentPlanQuery() {
        val model = planner()
        val parentTrip = trip("parent", ride("p1", 600, 2400))
        val sportTrip = trip("sport", ride("s1", 900, 1800))
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.plan = offer(parentTrip)
        model.plannedFrom = bern
        model.plannedTo = zurich
        model.active = sportTrip
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Addon("ski"))
        model.stack.add(Panel.Details)

        openJourneyOptions(model, sportTrip, bern, zurich, isSportDetail = true)
        assertEquals(basel, model.origin)
        assertEquals(geneva, model.destination)
        assertEquals(T + 5400, model.time)
        assertTrue(model.arriveBy)
        model.back()

        openJourneyTime(model, sportTrip, bern, zurich, isSportDetail = true)
        assertEquals(basel, model.origin)
        assertEquals(geneva, model.destination)
        assertEquals(T + 5400, model.time)
        assertTrue(model.arriveBy)
    }

    @Test
    fun shareRecordDropsForeignArriveByWhenDetachedButKeepsOwnArriveByWhenListed() {
        val model = planner()
        val tripA = trip("trip-a", ride("a1", 600, 2400))
        model.origin = basel
        model.destination = geneva
        model.time = T + 5400
        model.arriveBy = true
        model.plan = null
        model.plannedFrom = bern
        model.plannedTo = zurich
        model.active = tripA

        val detached = model.shareRecord()!!
        assertFalse(detached.arriveBy)
        assertEquals(tripA.dep, detached.at)

        // Once the journey is listed in the active plan (even via a live-refreshed copy), arriveBy belongs to it.
        val refreshed = tripA.toBuilder().setId("trip-a-refreshed").build()
        model.plan = offer(refreshed)
        val listed = model.shareRecord()!!
        assertTrue(listed.arriveBy)
        assertEquals(tripA.arr, listed.at)
    }
}

class JourneyDirectWalkRecoveryTest {
    private val now = T.toLong()
    private val cancelled = trip("cancelled", ride("c1", 600, 1800) { setCancelled(true) })

    @Test
    fun directWalkDepartedBeyondGraceIsRejected() {
        // 46 s, 1 min, 2 min, 10 min, and 15 min past departure are all already departed.
        val justPastGrace = trip("walk-46s", walk(-46, 900, WalkKind.WALK_KIND_DIRECT))
        val oneMinLate = trip("walk-1m", walk(-60, 900, WalkKind.WALK_KIND_DIRECT))
        val twoMinLate = trip("walk-2m", walk(-120, 900, WalkKind.WALK_KIND_DIRECT))
        val tenMinLate = trip("walk-10m", walk(-600, 1200, WalkKind.WALK_KIND_DIRECT))
        val fifteenMinLate = trip("walk-15m", walk(-900, 1800, WalkKind.WALK_KIND_DIRECT))
        for (walk in listOf(justPastGrace, oneMinLate, twoMinLate, tenMinLate, fifteenMinLate)) {
            assertNull(
                "Already-departed walk ${walk.id} must not be offered",
                findViableAlternative(offer(cancelled, direct = walk), cancelled, now, maxWalkMin = 40f),
            )
        }
    }

    @Test
    fun directWalkWithinDepartureGraceOrInTheFutureIsOffered() {
        val withinGrace = trip("walk-grace", walk(-45, 900, WalkKind.WALK_KIND_DIRECT))
        val leavingNow = trip("walk-now", walk(0, 720, WalkKind.WALK_KIND_DIRECT))
        val futureWalk = trip("walk-future", walk(300, 900, WalkKind.WALK_KIND_DIRECT))
        assertEquals(
            withinGrace,
            findViableAlternative(offer(cancelled, direct = withinGrace), cancelled, now, maxWalkMin = 20f),
        )
        assertEquals(
            leavingNow,
            findViableAlternative(offer(cancelled, direct = leavingNow), cancelled, now, maxWalkMin = 20f),
        )
        assertEquals(
            futureWalk,
            findViableAlternative(offer(cancelled, direct = futureWalk), cancelled, now, maxWalkMin = 20f),
        )
    }

    @Test
    fun arriveByDirectWalkRespectsArrivalDeadlineConstraint() {
        // Arrival by T + 1800, 30 min from now, with a 15 min walk: the engine has it start at T + 900.
        val reachable = offer(cancelled, direct = trip("walk-15m", walk(900, 900, WalkKind.WALK_KIND_DIRECT)))
        assertEquals(
            reachable.walkOnly,
            findViableAlternative(reachable, cancelled, now, arriveBy = true, maxWalkMin = 20f),
        )
        // Once 1 min past the required start time (T + 960), arriving by T + 1800 is no longer possible.
        assertNull(findViableAlternative(reachable, cancelled, now + 960, arriveBy = true, maxWalkMin = 20f))

        // By T + 780, 13 min from now: it would have started 2 min ago.
        val impossible = offer(cancelled, direct = trip("walk-15m", walk(-120, 900, WalkKind.WALK_KIND_DIRECT)))
        assertNull(findViableAlternative(impossible, cancelled, now, arriveBy = true, maxWalkMin = 20f))
    }

    @Test
    fun directWalkAlreadyFinishedIsNeverOffered() {
        val over = trip("walk-over", walk(-3600, 600, WalkKind.WALK_KIND_DIRECT))
        assertNull(findViableAlternative(offer(cancelled, direct = over), cancelled, now, maxWalkMin = 20f))
    }
}
