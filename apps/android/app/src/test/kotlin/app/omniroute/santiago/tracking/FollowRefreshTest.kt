package app.omniroute.santiago.tracking

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.content.Context
import android.os.Looper
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.transfers.directionsUnavailable
import com.google.protobuf.MessageLite
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.JourneySaid
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.Range
import kante.v1.RefreshResponse
import kante.v1.SaidRide
import kante.v1.Trip
import kante.v1.WalkRequest
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowRefreshTest {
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
            Follow.start(app, start, "Start", "Gamma")
            pumpUntil { Follow.state.value!!.journey.getLegs(1).ride.from.dep == ride.from.dep + 420 }
            assertEquals(walk.dep + 420, Follow.state.value!!.journey.getLegs(0).walk.dep)
            assertEquals(walk.dep + 420, Follow.state.value!!.journey.dep)
        } finally {
            Follow.stop(app)
            Follow.setAppVisible(false)
            Follow.client = previousClient
        }
    }

    /**
     * A Refresh answer changes the platform and arrival time. Hold the first PlanWalk response until new mobility
     * settings cause a replacement request. All requests stay in-process.
     */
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
        val release = CountDownLatch(1)
        val http =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    val req = chain.request()
                    val result: MessageLite =
                        when (req.url.pathSegments.last()) {
                            "Refresh" -> refreshed(trip, start.dep, walk.arr)
                            "PlanWalk" -> {
                                val body = Buffer().also { req.body!!.writeTo(it) }
                                body.skip(5)
                                val query = WalkRequest.parseFrom(body.readByteArray())
                                requests.add(query)
                                val first = requests.size == 1
                                if (first) release.await(8, TimeUnit.SECONDS)
                                val points = TestTrips.line(TestTrips.walkStart, changed.pos.ll(), 4)
                                walk
                                    .toBuilder()
                                    .setStepFree(true)
                                    .setDistanceM(if (first) 111 else 222)
                                    .setGeometry(TestTrips.encode(points))
                                    .setNetwork(Range.newBuilder().setTo(4))
                                    .addAllLevels(points.map { Floor.newBuilder().setLevel(0f).build() })
                                    .setTo(walk.to.toBuilder().setQuay(changed).setPos(changed.pos))
                                    .build()
                            }
                            else -> throw java.io.IOException("Unexpected method")
                        }
                    val bytes = Buffer().writeByte(0).writeInt(result.serializedSize).write(result.toByteArray())
                    val status = "grpc-status:0\r\n".toByteArray()
                    bytes.writeByte(128).writeInt(status.size).write(status)
                    Response.Builder()
                        .request(req)
                        .protocol(Protocol.HTTP_2)
                        .code(200)
                        .message("OK")
                        .header("Content-Type", "application/grpc-web+proto")
                        .body(bytes.readByteArray().toResponseBody())
                        .build()
                }
                .build()
        val initial = PlanOptions.newBuilder().setWalkSpeed(1.1f).build()
        val accessible = initial.toBuilder().setWheelchair(true).setEscalators(false).build()
        val store = app.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)
        fun saved() = Journey.parseFrom(Base64.decode(store.getString("journey", null), Base64.NO_WRAP))
        val previousClient = Follow.client
        try {
            Follow.client = KanteClient("https://example.invalid/", http)
            Follow.preferences(false, true, false, app, initial)
            Follow.setAppVisible(true)
            Follow.start(app, start, "Start", "Gamma")
            val old = alarms.scheduledAlarms.single().triggerAtMs
            pumpUntil { requests.isNotEmpty() }
            assertEquals(initial, requests[0].options)
            assertEquals(changed.id, requests[0].to.quay)
            assertTrue(saved().getLegs(0).walk.directionsUnavailable)
            assertNull(Follow.state.value!!.walk)
            // (the question for the walk is under way before the alarm is moved)
            pumpUntil { alarms.scheduledAlarms.singleOrNull()?.triggerAtMs == old + 120_000L }
            Follow.preferences(false, true, false, app, accessible)
            pumpUntil { requests.size == 2 }
            assertEquals(accessible, requests[1].options)
            release.countDown()
            pumpUntil { Follow.state.value!!.journey.getLegs(0).walk.distanceM == 222 }
            assertEquals(222, saved().getLegs(0).walk.distanceM)
            assertEquals(2, saved().legsCount)
            assertEquals(changed, saved().getLegs(0).walk.to.quay)
            assertEquals(old + 120_000L, alarms.scheduledAlarms.single().triggerAtMs)
        } finally {
            release.countDown()
            Follow.stop(app)
            Follow.setAppVisible(false)
            Follow.client = previousClient
            ShadowAlarmManager.setAutoSchedule(true)
            http.dispatcher.executorService.shutdown()
        }
    }
}
