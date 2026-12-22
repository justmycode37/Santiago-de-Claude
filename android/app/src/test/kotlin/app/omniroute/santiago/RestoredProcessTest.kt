package app.omniroute.santiago

import android.app.Application
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.Preferences
import app.omniroute.santiago.storage.TaskStore
import app.omniroute.santiago.storage.WebStorage
import app.omniroute.santiago.storage.savePage
import app.omniroute.santiago.storage.sharedKeys
import app.omniroute.santiago.ui.PlannerBar
import app.omniroute.santiago.ui.SHEET_SURFACE_TAG
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.Place
import kante.v1.PlanRequest
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import santiago.android.v1.SessionSnapshot

/**
 * Verifies process-death / Activity-recreation restoration for deferred UI mounts:
 * restored sheets, expanded planner rows, travel-time overlay, and Settings appear immediately
 * on the first frame without playing a first-open entrance animation.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RestoredProcessTest {
    @get:Rule val ui = createComposeRule()
    private val app: Application get() = ApplicationProvider.getApplicationContext()
    private val bern = Place.newBuilder().setName("Bern").setPos(coord(46.95, 7.44)).build()
    private val zurich = Place.newBuilder().setName("Zürich").setPos(coord(47.37, 8.55)).build()

    @Before fun setUp() {
        assertTrue(app.getSharedPreferences("santiago.shared", 0).edit().clear().commit())
        val storage = WebStorage(app)
        val snapshot = sharedKeys.associateWith { if (it == "onboarding") "done" else null }
        runBlocking { assertTrue(storage.reconcile(snapshot, false) { error("Unexpected web write") }) }
    }

    @Test fun restoredExpandedPlannerAppearsImmediatelyWithoutEntranceAnimation() {
        val model = Planner(app)
        val restoration = StateRestorationTester(ui)
        restoration.setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) {
                    PlannerBar(model = model)
                }
            }
        }
        ui.waitForIdle()
        // Expand the empty planner via the plan button.
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Your location").assertIsDisplayed()
        ui.onNodeWithText("Close").assertIsDisplayed()

        // Simulate Activity recreation / state restoration while clock is frozen so any entrance animation
        // from collapsed->expanded would leave rows hidden on frame 0.
        ui.mainClock.autoAdvance = false
        try {
            restoration.emulateSavedInstanceStateRestore()
            ui.mainClock.advanceTimeByFrame()
            ui.onNodeWithText("Your location").assertIsDisplayed()
            ui.onNodeWithText("Close").assertIsDisplayed()
            ui.onNodeWithContentDescription("Swap start and destination").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test fun restoredSheetAndTimeOverlayAppearImmediatelyOnFirstFrame() {
        val store = TaskStore(app)
        val j = trip("direct", ride("1", 100, 250))
        val saved = SessionSnapshot.newBuilder()
            .setKey(store.key)
            .setSavedAtMs(System.currentTimeMillis())
            .setFreshAtMs(System.currentTimeMillis())
            .setCenter(bern.pos).setZoom(14.0)
            .setOrigin(bern).setDestination(zurich)
            .setPlannedFrom(bern).setPlannedTo(zurich)
            .setTime(T).setArriveBy(false)
            .setRequest(PlanRequest.newBuilder().setOptions(Preferences().options()))
            .setRoutingPreferences(Preferences().options())
            .setPlan(offer(j)).setSelection(0).setSheetFraction(0.55f)
            .addPages(Panel.Results.savePage(0.55f))
            .addPages(Panel.Time.savePage(0.55f))
            .build()
        runBlocking { store.schedule(saved).join() }

        val model = Planner(app)
        runBlocking { model.initialize(app, store.key) }
        assertEquals(Panel.Time, model.panel)

        val visible = mutableStateOf(true)
        ui.mainClock.autoAdvance = false
        try {
            ui.setContent {
                if (visible.value) {
                    SantiagoTheme("en", false) {
                        Santiago(model, dark = false)
                    }
                }
            }
            ui.mainClock.advanceTimeByFrame()
            // Both the restored Results sheet and the TravelTimeOverlay are already visible at frame 0.
            ui.onNodeWithTag(SHEET_SURFACE_TAG).assertIsDisplayed()
            ui.onNodeWithText("Leave").assertIsDisplayed()
            ui.onNodeWithText("Arrive by").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test fun restoredSettingsAndSearchAppearImmediatelyOnFirstFrame() {
        val store = TaskStore(app)
        val saved = SessionSnapshot.newBuilder()
            .setKey(store.key)
            .setSavedAtMs(System.currentTimeMillis())
            .setCenter(bern.pos).setZoom(14.0)
            .addPages(Panel.Settings.savePage())
            .build()
        runBlocking { store.schedule(saved).join() }

        val model = Planner(app)
        runBlocking { model.initialize(app, store.key) }
        assertEquals(Panel.Settings, model.panel)

        ui.mainClock.autoAdvance = false
        try {
            ui.setContent {
                SantiagoTheme("en", false) {
                    Santiago(model, dark = false)
                }
            }
            ui.mainClock.advanceTimeByFrame()
            ui.onNodeWithTag("settings-list").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test fun restoredSearchAppearsImmediatelyOnFirstFrame() {
        val model = Planner(app)
        runBlocking { model.initialize(app, null) }
        model.search(start = false)
        assertTrue(model.panel is Panel.Search)

        ui.mainClock.autoAdvance = false
        try {
            ui.setContent {
                SantiagoTheme("en", false) {
                    Santiago(model, dark = false)
                }
            }
            ui.mainClock.advanceTimeByFrame()
            ui.onNodeWithText("Choose on map").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }
}
