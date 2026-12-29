package app.omniroute.santiago.tracking

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.content.Context
import android.os.Looper
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.JoinOption
import app.omniroute.santiago.journeys.JoinPreview
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.transfers.directionsUnavailable
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.JourneySaid
import kante.v1.Leg
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kante.v1.Range
import kante.v1.RefreshRequest
import kante.v1.RefreshResponse
import kante.v1.SaidRide
import kante.v1.Trip
import kante.v1.WalkKind
import kante.v1.WalkRequest
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager
import santiago.android.v1.SessionSnapshot

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowRefreshTest {
    @get:Rule val folder = TemporaryFolder()

    /** Drive the paused Android looper while the local HTTP interceptor and routing coroutine run. */
    private fun pumpUntil(ready: () -> Boolean) {
        val main = shadowOf(Looper.getMainLooper())
        val timer = CountDownLatch(1)
        repeat(800) {
            main.idle()
            if (ready()) return
            timer.await(10L, TimeUnit.MILLISECONDS)
        }
        fail("Timed out waiting for the local response")
    }

    /** The one trip as [trip] runs: one leaves at [leave] and is at the stop at [there]. */
    private fun refreshed(trip: Trip, leave: Int, there: Int): RefreshResponse =
        RefreshResponse.newBuilder()
            .addTrips(trip)
            .addSaid(JourneySaid.newBuilder().setLeave(leave).setBeThere(there).addRides(SaidRide.getDefaultInstance()))
            .setRealtime(true)
            .build()

    @Test
    fun aJoinOrChangedAccessWalkCannotBorrowThePlansPublicStatus() {
        val sent = CopyOnWriteArrayList<String>()
        val model = Planner(ApplicationProvider.getApplicationContext(), KanteClient(http = rejectHttp(sent)))
        val from = Place.newBuilder().setId("pl:start").setName("Start").build()
        val to = Place.newBuilder().setId("st:gamma").setName("Gamma").build()
        val journey = TestTrips.journey()
        val plan =
            SessionSnapshot.newBuilder()
                .setOrigin(from)
                .setDestination(to)
                .setPlan(PlanResponse.newBuilder().setFrom(from).setTo(to).addJourneys(journey))
                .setSelection(0)
                .setPublicRequest(true)
                .build()
        model.restoreTask(plan)
        val follow = Effect.Follow(journey, from, to)
        assertTrue(model.publicFollow(follow))
        model.joinPreview = JoinPreview(journey, JoinOption(journey, checked = true), from, to)
        assertFalse(model.publicFollow(follow))
        model.joinPreview = null
        val changed =
            TestTrips.access().toBuilder().setFrom(TestTrips.access().from.toBuilder().setPos(TestTrips.dest.coord()))
        val updated = journey.toBuilder().setLegs(0, Leg.newBuilder().setWalk(changed)).build()
        model.active = updated
        assertFalse(model.publicFollow(follow))
        assertFalse(model.publicFollow(follow.copy(journey = updated)))
        model.stack.add(Panel.Details)
        runBlocking { model.refreshTimes(now = TestTrips.T * 1000) }
        assertTrue(sent.isEmpty())
        assertFalse(model.snapshot().publicRequest)
        model.restoreTask(plan.toBuilder().setPublicRequest(false).build())
        assertFalse(model.publicFollow(follow))
    }

    private fun rejectHttp(sent: MutableList<String>) =
        OkHttpClient.Builder()
            .addInterceptor { chain ->
                sent.add(chain.request().url.pathSegments.last())
                throw java.io.IOException("A private journey reached HTTP")
            }
            .build()

    /** Followed before setting out: the walk to a late train starts later here too, as the trip itself says it. */
    @Test
    fun whoHasNotSetOutLeavesLaterForALateTrain() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        shadowOf(app)
            .denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        ShadowAlarmManager.setAutoSchedule(false)
        val now = System.currentTimeMillis() / 1000
        val ride = TestTrips.ride(now - TestTrips.T + 600)
        val walk =
            TestTrips.access()
                .toBuilder()
                .setDep(ride.from.dep - 300)
                .setArr(ride.from.dep - 300 + TestTrips.access().durationS)
                .build()
        val start =
            Journey.newBuilder()
                .setId("follow")
                .setDep(walk.dep)
                .setArr(ride.to.arr)
                .addLegs(Leg.newBuilder().setWalk(walk))
                .addLegs(Leg.newBuilder().setRide(ride))
                .build()
        val late =
            Trip.newBuilder()
                .setTripId(ride.tripId)
                .setServiceDate(ride.serviceDate)
                .addCalls(ride.from.toBuilder().setDep(ride.from.dep + 420).setLive(true))
                .addAllCalls(ride.intermediateList)
                .addCalls(ride.to.toBuilder().setArr(ride.to.arr + 420).setLive(true))
                .build()
        val http =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    if (chain.request().url.pathSegments.last() != "Refresh")
                        throw java.io.IOException("Unexpected method")
                    val news = refreshed(late, start.dep + 420, walk.arr + 420)
                    val bytes = Buffer().writeByte(0).writeInt(news.serializedSize).write(news.toByteArray())
                    val status = "grpc-status:0\r\n".toByteArray()
                    bytes.writeByte(128).writeInt(status.size).write(status)
                    Response.Builder()
                        .request(chain.request())
                        .protocol(Protocol.HTTP_2)
                        .code(200)
                        .message("OK")
                        .header("Content-Type", "application/grpc-web+proto")
                        .body(bytes.readByteArray().toResponseBody())
                        .build()
                }
                .build()
        val previousClient = Follow.client
        try {
            Follow.client = KanteClient("https://example.invalid/", http)
            Follow.setAppVisible(true)
            Follow.start(app, start, "Start", "Gamma", publicRequest = true)
            val store = app.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)
            val publicRequest = store.getBoolean("publicRequest", false)
            assertTrue(publicRequest)
            pumpUntil { Follow.state.value!!.journey.getLegs(1).ride.from.dep == ride.from.dep + 420 }
            assertEquals(walk.dep + 420, Follow.state.value!!.journey.getLegs(0).walk.dep)
            assertEquals(walk.dep + 420, Follow.state.value!!.journey.dep)
            Follow.stop(app)
            store
                .edit()
                .putString("journey", Base64.encodeToString(start.toByteArray(), Base64.NO_WRAP))
                .putBoolean("publicRequest", publicRequest)
                .apply()
            Follow.restore(app, startService = false)
            pumpUntil { Follow.state.value!!.journey.dep == walk.dep + 420 }
        } finally {
            Follow.stop(app)
            Follow.setAppVisible(false)
            Follow.client = previousClient
            ShadowAlarmManager.setAutoSchedule(true)
            http.dispatcher.executorService.shutdown()
        }
    }

    /** Both the live refresh and the replacement private walk must stay on the phone. */
    @Test
    fun platformMoveWaitsForTheLatestAccessibleRouteAndReschedulesItsAlarm() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        shadowOf(app)
            .denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        ShadowAlarmManager.setAutoSchedule(false)
        val alarms = shadowOf(app.getSystemService(AlarmManager::class.java)!!)
        val now = System.currentTimeMillis() / 1000
        val ride = TestTrips.ride(now - TestTrips.T - 20)
        val walk = TestTrips.access().toBuilder().setDep((now - 20).toInt()).setArr((now + 160).toInt()).build()
        val start =
            Journey.newBuilder()
                .setId("follow")
                .setDep(walk.dep)
                .setArr(ride.to.arr)
                .addLegs(Leg.newBuilder().setWalk(walk))
                .addLegs(Leg.newBuilder().setRide(ride))
                .build()
        val changed =
            ride.from.quay
                .toBuilder()
                .setId("Platform12")
                .setLabel("12")
                .setPos(TestTrips.north(TestTrips.stopA, 55.0).coord())
                .build()
        val trip =
            Trip.newBuilder()
                .setTripId(ride.tripId)
                .setServiceDate(ride.serviceDate)
                .addCalls(ride.from.toBuilder().setPlannedLabel("B").setQuay(changed))
                .addAllCalls(ride.intermediateList)
                .addCalls(ride.to.toBuilder().setArr(ride.to.arr + 120))
                .build()
        val requests = CopyOnWriteArrayList<WalkRequest>()
        val refreshes = CopyOnWriteArrayList<RefreshRequest>()
        val local =
            LocalEngine(
                LocalEngine.Parts(
                    folder.root,
                    { _, _, _ ->
                        WalkSession({ request ->
                            refreshes.add(request)
                            if (request.journeysList.single().legsCount == 3)
                                RefreshResponse.newBuilder().setRealtime(true).addTrips(trip).build()
                            else refreshed(trip, start.dep, walk.arr)
                        }) { request ->
                            requests.add(request)
                            val points = TestTrips.line(TestTrips.walkStart, changed.pos.ll(), 4)
                            walk
                                .toBuilder()
                                .setStepFree(true)
                                .setDistanceM(if (requests.size == 1) 111 else 222)
                                .setGeometry(TestTrips.encode(points))
                                .setNetwork(Range.newBuilder().setTo(4))
                                .addAllLevels(points.map { Floor.newBuilder().setLevel(0f).build() })
                                .setTo(walk.to.toBuilder().setQuay(changed).setPos(changed.pos))
                                .build()
                                .toByteArray()
                        }
                    },
                    { _, _, _ -> error("unexpected fetch") },
                ),
            )
        val sent = CopyOnWriteArrayList<String>()
        val http = rejectHttp(sent)
        val initial = PlanOptions.newBuilder().setWalkSpeed(1.1f).build()
        val accessible = initial.toBuilder().setWheelchair(true).setEscalators(false).build()
        val store = app.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)
        fun saved() = Journey.parseFrom(Base64.decode(store.getString("journey", null), Base64.NO_WRAP))
        val previousClient = Follow.client
        try {
            local.isInFront(true)
            runBlocking { withTimeout(2_000) { local.state.first { it == LocalEngine.State.Open } } }
            Follow.client = KanteClient("https://example.invalid/", http, EngineSides(local))
            Follow.preferences(false, true, false, app, initial)
            Follow.setAppVisible(false)
            Follow.start(app, start, "Start", "Gamma", publicRequest = true)
            Follow.start(app, start, "Start", "Gamma")
            assertFalse(store.getBoolean("publicRequest", true))
            val old = alarms.scheduledAlarms.single().triggerAtMs
            Follow.setAppVisible(true)
            pumpUntil { requests.isNotEmpty() }
            assertEquals(ride.tripId, refreshes.single().journeysList.single().getLegs(1).ride.tripId)
            assertEquals(initial, requests[0].options)
            assertEquals(changed.id, requests[0].to.quay)
            assertTrue(saved().getLegs(0).walk.directionsUnavailable)
            assertNull(Follow.state.value!!.walk)
            // (the question for the walk is under way before the alarm is moved)
            pumpUntil { alarms.scheduledAlarms.singleOrNull()?.triggerAtMs == old + 120_000L }
            Follow.preferences(false, true, false, app, accessible)
            pumpUntil { requests.size == 2 }
            assertEquals(accessible, requests[1].options)
            pumpUntil { Follow.state.value!!.journey.getLegs(0).walk.distanceM == 222 }
            assertTrue(sent.isEmpty())
            assertEquals(222, saved().getLegs(0).walk.distanceM)
            assertEquals(2, saved().legsCount)
            assertEquals(changed, saved().getLegs(0).walk.to.quay)
            assertEquals(old + 120_000L, alarms.scheduledAlarms.single().triggerAtMs)
            // A legacy trip has no public provenance, even when both ends of the change are quays.
            // Only the onward trip is still in the feed. Keep the first ride's delay without renewing it.
            Follow.stop(app)
            val first = TestTrips.ride(now - TestTrips.T - 980, live = true)
            val late = first.toBuilder().setTripId("incoming").setTo(first.to.toBuilder().setArr((now + 40).toInt()))
            val transfer =
                walk
                    .toBuilder()
                    .setKind(WalkKind.WALK_KIND_TRANSFER)
                    .setFrom(walk.from.toBuilder().setQuay(first.to.quay).setPos(first.to.quay.pos))
                    .setDep(late.to.arr)
                    .setArr(late.to.arr + walk.durationS)
            val legacy =
                start
                    .toBuilder()
                    .setDep(late.from.dep)
                    .setLegs(0, Leg.newBuilder().setWalk(transfer))
                    .addLegs(0, Leg.newBuilder().setRide(late))
                    .build()
            store.edit().putString("journey", Base64.encodeToString(legacy.toByteArray(), Base64.NO_WRAP)).apply()
            Follow.restore(app, startService = false)
            pumpUntil { requests.size == 3 }
            assertEquals(2, refreshes.size)
            assertEquals(first.to.quay.id, requests.last().from.quay)
            assertEquals(changed.id, requests.last().to.quay)
            assertEquals(late.to.arr, Follow.state.value!!.journey.getLegs(0).ride.to.arr)
            assertNull(Follow.state.value!!.liveAtMs)
            assertTrue(sent.isEmpty())
        } finally {
            Follow.stop(app)
            local.isInFront(false)
            Follow.setAppVisible(false)
            Follow.client = previousClient
            ShadowAlarmManager.setAutoSchedule(true)
            http.dispatcher.executorService.shutdown()
        }
    }

    /** Hold the first walk until a new mobility setting prompts the second. Return the obsolete answer last. */
    private class WalkSession(
        val refresh: (RefreshRequest) -> RefreshResponse,
        val answer: (WalkRequest) -> ByteArray,
    ) : EngineSession {
        private val tasks = ArrayDeque<EngineTask>()
        private var held: EngineTask.Said? = null

        override fun front(on: Boolean, now: Long) {
            tasks += if (on) EngineTask.Is(LocalEngine.State.Open) else EngineTask.Ended
        }

        override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) {
            if (method == "CachedRefresh" && alone) {
                val result = refresh(RefreshRequest.parseFrom(request))
                tasks += EngineTask.Said(id, LocalEngine.Answer.Done(result.toByteArray(), true))
                return
            }
            if (method != "CachedWalk" || !alone) {
                tasks += EngineTask.Said(id, LocalEngine.Answer.None)
                return
            }
            val completed = EngineTask.Said(id, LocalEngine.Answer.Done(answer(WalkRequest.parseFrom(request)), true))
            val first = held
            if (first == null) held = completed
            else {
                tasks += completed
                tasks += first
                held = null
            }
        }

        override fun next(now: Long) = tasks.removeFirstOrNull() ?: EngineTask.Wait(-1)

        override fun again(online: Boolean, now: Long) {}

        override fun memoryIsShort(now: Long) {}

        override fun prepare(request: ByteArray, wakes: Boolean, now: Long) = error("unexpected prepare")

        override fun cancel(id: Long, now: Long) {}

        override fun room(memory: Boolean, storage: Boolean) {}

        override fun got(id: Long, file: EngineFile, came: Long, now: Long) {}

        override fun free() {}
    }
}
