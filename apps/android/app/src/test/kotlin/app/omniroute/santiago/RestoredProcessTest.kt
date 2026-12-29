package app.omniroute.santiago

import android.app.Application
import android.os.Bundle
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.journeys.JourneyData
import app.omniroute.santiago.journeys.LineChoice
import app.omniroute.santiago.journeys.LineColors
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.search.SEARCH_HEADER_SURFACE_TAG
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.storage.TaskStore
import app.omniroute.santiago.storage.restorePage
import app.omniroute.santiago.storage.savePage
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.ui.PlannerBar
import app.omniroute.santiago.ui.SHEET_SURFACE_TAG
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.Place
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Via
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import santiago.android.v1.SessionSnapshot

/**
 * Verifies process-death / Activity-recreation restoration for deferred UI mounts: restored sheets, expanded planner
 * rows, travel-time overlay, Search, and Settings appear immediately on frame 0 without playing a first-open entrance
 * animation.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RestoredProcessTest {
    @get:Rule val ui = createEmptyComposeRule()
    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val bern = Place.newBuilder().setName("Bern").setPos(coord(46.95, 7.44)).build()
    private val zurich = Place.newBuilder().setName("Zürich").setPos(coord(47.37, 8.55)).build()
    private var host: ActivityController<ComponentActivity>? = null

    @Before
    fun setUp() {
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        NativeStorage(app)["onboarding"] = "done"
    }

    @After
    fun tearDown() {
        host?.pause()?.stop()?.destroy()
        host = null
    }

    @Test
    fun aNearbyBoardAndItsTripsStayLocalAfterRestart() {
        val board = Panel.Board(bern, localOnly = true)
        val trip = Panel.TripInfo(kante.v1.TripRequest.getDefaultInstance(), localOnly = true)
        for (page in listOf(board, trip)) assertEquals(page, page.savePage()?.restorePage())
    }

    /**
     * A shared trip through a place is still one after Android ended the app: shared, saved and planned again with it.
     */
    @Test
    fun aTripThroughAPlaceKeepsItToBeSharedAgain() {
        val via =
            Via.newBuilder()
                .setPlace(PlaceRef.newBuilder().setId("st:8505000").setPos(coord(47.05, 8.31)).setName("Café am See"))
                .setStayS(1800)
                .build()
        val journey = trip("via", ride("a", 0, 600)).toBuilder().addVia(via).build()
        val model = Planner(app)
        model.restoreTask(
            SessionSnapshot.newBuilder()
                .setDestination(zurich)
                .setPlannedFrom(bern)
                .setPlannedTo(zurich)
                .setPlan(PlanResponse.newBuilder().setFrom(bern).setTo(zurich).addJourneys(journey))
                .setSelection(0)
                .setRequest(PlanRequest.newBuilder().addVia(via))
                .build(),
        )
        val shared = requireNotNull(model.shareRecord())
        assertEquals(listOf(via), shared.vias)
        // the page of the trip that is followed names its ends anew
        model.plannedTo = zurich.toBuilder().setName("Zürich").build()
        assertEquals(listOf(via), model.shareRecord()?.vias)
    }

    /**
     * Android ended the app during a ride: opened again, the map moves along as before, and does not stay where one
     * was.
     */
    @Test
    fun theMapMovesAlongAgainAfterARideWasBroughtBack() {
        Follow.start(app, trip("ride", ride("a", 0, 600)), "Bern", "Zürich")
        try {
            val saved = SessionSnapshot.newBuilder().addPages(requireNotNull(Panel.FollowRide.savePage(.5f))).build()
            val model = Planner(app)
            model.restoreTask(saved)
            assertEquals(Panel.FollowRide, model.panel)
            assertTrue(model.lockPosition && model.faceForward)
            model.mapGesture()
            assertFalse("until one moves the map", model.lockPosition)
            model.openGuidance()
            assertTrue("a tap on the notification", model.lockPosition && model.faceForward)
            assertEquals(1, model.stack.size)
        } finally {
            Follow.stop(app)
        }
    }

    private fun newHost(): ActivityController<ComponentActivity> {
        host?.pause()?.stop()?.destroy()
        return Robolectric.buildActivity(ComponentActivity::class.java).setup().also { host = it }
    }

    private fun mountRestoredSantiago(model: Planner) {
        val controller = newHost()
        ui.mainClock.autoAdvance = false
        controller.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    Santiago(model, dark = false)
                }
            }
        }
        shadowOf(Looper.getMainLooper()).idle()
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun mountPlanner(activity: ComponentActivity, model: Planner) {
        // Single setContent call site so original and restored Activities share the exact same
        // Compose composite key hash for rememberSaveable (just like MainActivity.onCreate).
        activity.setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) {
                    PlannerBar(model = model)
                }
            }
        }
    }

    @Test
    fun restoredExpandedPlannerAppearsImmediatelyWithoutEntranceAnimation() {
        val first = newHost()
        mountPlanner(first.get(), Planner(app))
        ui.waitForIdle()
        // Expand the empty planner via the plan button.
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Your location").assertIsDisplayed()
        ui.onNodeWithText("Close").assertIsDisplayed()

        // Save instance state, dispose the first ComposeView, and destroy the Activity, then
        // recreate from the saved Bundle with a fresh Planner and frozen clock.
        val savedState = Bundle()
        first.saveInstanceState(savedState)
        first.get().setContentView(android.view.View(first.get()))
        first.pause().stop().destroy()
        host = null

        val restored = Robolectric.buildActivity(ComponentActivity::class.java).setup(savedState)
        host = restored
        ui.mainClock.autoAdvance = false
        try {
            mountPlanner(restored.get(), Planner(app))
            shadowOf(Looper.getMainLooper()).idle()
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeByFrame()
            Snapshot.sendApplyNotifications()
            ui.onNodeWithText("Your location").assertIsDisplayed()
            ui.onNodeWithText("Close").assertIsDisplayed()
            ui.onNodeWithContentDescription("Swap start and destination").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun restoredSheetAppearsImmediatelyOnFirstFrame() {
        val store = TaskStore(app)
        val j = trip("direct", ride("1", 100, 250))
        val saved =
            SessionSnapshot.newBuilder()
                .setKey(store.key)
                .setSavedAtMs(System.currentTimeMillis())
                .setFreshAtMs(System.currentTimeMillis())
                .setCenter(bern.pos)
                .setZoom(14.0)
                .setOrigin(bern)
                .setDestination(zurich)
                .setPlannedFrom(bern)
                .setPlannedTo(zurich)
                .setTime(T)
                .setArriveBy(false)
                .setRequest(PlanRequest.newBuilder().setOptions(Preferences().options()))
                .setRoutingPreferences(Preferences().options())
                .setPlan(offer(j))
                .setSelection(0)
                .setSheetFraction(0.55f)
                .addPages(Panel.Results.savePage(0.55f))
                .build()
        runBlocking { store.schedule(saved).join() }

        val model = Planner(app)
        runBlocking { model.initialize(app, store.key) }
        assertEquals(Panel.Results, model.panel)

        try {
            mountRestoredSantiago(model)
            ui.onNodeWithTag(SHEET_SURFACE_TAG).assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
            model.home()
        }
    }

    /** The first composition keeps the colours it finds, so a route that comes back must not come before them. */
    @Test
    fun aRestoredRouteWaitsForItsLineColours() {
        fun field(name: String) = JourneyData::class.java.getDeclaredField(name).apply { isAccessible = true }
        val names = listOf("colorSource", "colorTask", "colors")
        val before = names.map { field(it).get(JourneyData) }
        val table =
            mapOf("test" to mapOf("1" to listOf(LineChoice(LineColors("#FF0000", "#FFFFFF", "#FF0000", "#FF0000")))))
        try {
            field("colorTask").set(JourneyData, null)
            field("colors").set(JourneyData, emptyMap<String, Any>())
            field("colorSource")
                .set(
                    JourneyData,
                    {
                        Thread.sleep(300)
                        table
                    },
                )
            val store = TaskStore(app)
            val saved =
                SessionSnapshot.newBuilder()
                    .setKey(store.key)
                    .setSavedAtMs(System.currentTimeMillis())
                    .setFreshAtMs(System.currentTimeMillis())
                    .setCenter(bern.pos)
                    .setZoom(14.0)
                    .setOrigin(bern)
                    .setDestination(zurich)
                    .setPlannedFrom(bern)
                    .setPlannedTo(zurich)
                    .setTime(T)
                    .setArriveBy(false)
                    .setRequest(PlanRequest.newBuilder().setOptions(Preferences().options()))
                    .setRoutingPreferences(Preferences().options())
                    .setPlan(offer(trip("direct", ride("1", 100, 250))))
                    .setSelection(0)
                    .setSheetFraction(0.55f)
                    .addPages(Panel.Results.savePage(0.55f))
                    .build()
            runBlocking { store.schedule(saved).join() }
            val model = Planner(app)
            runBlocking { model.initialize(app, store.key) }
            assertEquals(Panel.Results, model.panel)
            assertEquals(table, JourneyData.colors)
            model.home()
        } finally {
            names.forEachIndexed { i, name -> field(name).set(JourneyData, before[i]) }
        }
    }

    @Test
    fun restoredTimeOverlayAppearsImmediatelyOnFirstFrame() {
        val store = TaskStore(app)
        val j = trip("direct", ride("1", 100, 250))
        val saved =
            SessionSnapshot.newBuilder()
                .setKey(store.key)
                .setSavedAtMs(System.currentTimeMillis())
                .setFreshAtMs(System.currentTimeMillis())
                .setCenter(bern.pos)
                .setZoom(14.0)
                .setOrigin(bern)
                .setDestination(zurich)
                .setPlannedFrom(bern)
                .setPlannedTo(zurich)
                .setTime(T)
                .setArriveBy(false)
                .setRequest(PlanRequest.newBuilder().setOptions(Preferences().options()))
                .setRoutingPreferences(Preferences().options())
                .setPlan(offer(j))
                .setSelection(0)
                .setSheetFraction(0.55f)
                .addPages(Panel.Results.savePage(0.55f))
                .addPages(Panel.Time.savePage(0.55f))
                .build()
        runBlocking { store.schedule(saved).join() }

        val model = Planner(app)
        runBlocking { model.initialize(app, store.key) }
        assertEquals(Panel.Time, model.panel)

        try {
            mountRestoredSantiago(model)
            ui.onNodeWithText("Depart at").assertIsDisplayed()
            ui.onNodeWithText("Arrive by").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
            model.home()
        }
    }

    @Test
    fun restoredSettingsAppearsImmediatelyOnFirstFrame() {
        val store = TaskStore(app)
        val saved =
            SessionSnapshot.newBuilder()
                .setKey(store.key)
                .setSavedAtMs(System.currentTimeMillis())
                .setCenter(bern.pos)
                .setZoom(14.0)
                .addPages(Panel.Settings.savePage())
                .build()
        runBlocking { store.schedule(saved).join() }

        val model = Planner(app)
        runBlocking { model.initialize(app, store.key) }
        assertEquals(Panel.Settings, model.panel)

        try {
            mountRestoredSantiago(model)
            ui.onNodeWithTag("settings-list").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
            model.home()
        }
    }

    @Test
    fun restoredSearchAppearsImmediatelyOnFirstFrame() {
        val model = Planner(app)
        runBlocking { model.initialize(app, null) }
        model.search(start = false)
        assertTrue(model.panel is Panel.Search)

        try {
            mountRestoredSantiago(model)
            ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG).assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
            model.home()
        }
    }
}
