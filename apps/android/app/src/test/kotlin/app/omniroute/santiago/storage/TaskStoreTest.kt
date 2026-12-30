package app.omniroute.santiago.storage

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import java.io.File
import kante.v1.Place
import kante.v1.PlanRequest
import kante.v1.TripRequest
import kante.v1.WalkKind
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import santiago.android.v1.SessionSnapshot

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class TaskStoreTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val start = Place.newBuilder().setName("Bern").setPos(coord(46.95, 7.44)).build()
    private val end = Place.newBuilder().setName("Zürich").setPos(coord(47.37, 8.55)).build()
    private val a = trip("transfer", ride("1", 20, 40), walk(40, 20), ride("2", 90, 200))
    private val b = trip("direct", ride("3", 100, 250))
    private val onFoot = trip("onFoot", walk(0, 4500, WalkKind.WALK_KIND_DIRECT))

    private fun snapshot(store: TaskStore, now: Long, index: Int = 1) =
        SessionSnapshot.newBuilder()
            .setKey(store.key)
            .setSavedAtMs(now)
            .setFreshAtMs(now)
            .setCenter(start.pos)
            .setZoom(15.8)
            .setBearing(87.0)
            .setTilt(46.0)
            .setOrigin(start)
            .setDestination(end)
            .setPlannedFrom(start)
            .setPlannedTo(end)
            .setTime(T)
            .setArriveBy(true)
            .setRequest(PlanRequest.newBuilder().setOptions(Preferences().options()))
            .setRoutingPreferences(Preferences().options())
            .setPlan(offer(a, b, direct = onFoot))
            .setSelection(index)
            .setSheetFraction(.58f)
            .addPages(Panel.Results.savePage())
            .addPages(Panel.Details.savePage())
            .addPages(Panel.Settings.savePage())
            .addPages(Panel.Language.savePage())
            .build()

    @Test
    fun onlyTheOriginalAndroidTaskCanReadItsCopyAndItExpires() = runBlocking {
        val file = TaskStore(app)
        val now = System.currentTimeMillis()
        val saved = snapshot(file, now)
        file.schedule(saved).join()
        assertNull(TaskStore(app).restore("other", now + 1))
        assertEquals(saved, TaskStore(app).restore(file.key, now + 2))
        assertNull(file.restore(file.key, now + 12 * 3600_000L))
        assertNull(file.restore(file.key, now + 3))
    }

    @Test
    fun coldLaunchRestoreDoesNotSuspendAndStillDeletesStaleTask() = runBlocking {
        val file = TaskStore(app)
        file.schedule(snapshot(file, System.currentTimeMillis())).join()
        var completed = false
        val job =
            launch(start = CoroutineStart.UNDISPATCHED) {
                assertNull(file.restore(null))
                completed = true
            }
        assertTrue("Cold launch restore(null) must not suspend before the first frame", completed)
        job.join()
        assertNull(file.restore(file.key))
    }

    @Test
    fun coldLaunchAndCorruptBytesDoNotResurrectTheLastDestination() = runBlocking {
        val file = TaskStore(app)
        file.schedule(snapshot(file, System.currentTimeMillis())).join()
        assertNull(file.restore(null))
        assertNull(file.restore(file.key))
        File(app.cacheDir, "planner.task").writeBytes(byteArrayOf(0, 127, 1))
        assertNull(file.restore(file.key))
    }

    @Test
    fun originalSelectionCameraAndBackStackSurviveAProcessRestartWithoutAPlanCall() = runBlocking {
        val first = Planner(app)
        val now = System.currentTimeMillis()
        first.ready = true
        first.restoreTask(snapshot(TaskStore(app), now))
        first.push(Panel.Search(false))
        first.query = "do not keep an unfinished query"
        first.saveTask()
        val restored = TaskStore(app).restore(first.taskKey)
        assertNotNull(restored)
        val reopened = Planner(app)
        reopened.restoreTask(restored!!)
        assertEquals(b, reopened.active)
        assertEquals(start, reopened.origin)
        assertEquals(end, reopened.destination)
        assertEquals(T, reopened.time)
        assertTrue(reopened.arriveBy)
        assertEquals("", reopened.query)
        assertEquals(46.0, reopened.tilt, 0.0)
        assertEquals(15.8, reopened.zoom, 0.0)
        assertEquals(Panel.Language, reopened.panel)
        assertTrue(reopened.back())
        assertEquals(Panel.Settings, reopened.panel)
        assertTrue(reopened.back())
        assertEquals(Panel.Details, reopened.panel)
        assertTrue(reopened.back())
        assertEquals(Panel.Results, reopened.panel)
        assertFalse(reopened.loading)
        assertEquals("direct", reopened.active?.id)
        first.discardTask()
    }

    @Test
    fun walkOnlyAndPlatformBoardSelectionsSurvive() {
        val planner = Planner(app)
        val state = snapshot(TaskStore(app), System.currentTimeMillis(), -1)
        planner.restoreTask(state)
        assertEquals(onFoot, planner.active)
        val station = Panel.Board(start, "5")
        station.filter = "7"
        val saved = station.savePage()!!.restorePage()
        assertEquals("7", (saved as Panel.Board).platform)
        val req = TripRequest.newBuilder().setId("abc").setDate("20270115").build()
        val trip = Panel.TripInfo(req, "quay-id")
        assertEquals(trip, trip.savePage()!!.restorePage())
        assertNull(Panel.Addon("ar").savePage())
    }
}
