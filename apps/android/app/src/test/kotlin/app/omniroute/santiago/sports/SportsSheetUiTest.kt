package app.omniroute.santiago.sports

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.Density
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

private const val SHEET_TEST_LIST = """[{"id":"testhorn","n":"Testhorn/Nebenhorn","b":[6.99,45.99,7.02,46.02]}]"""
private const val SHEET_TEST_AREA =
    """{"n":"Testhorn","b":[6.99,45.99,7.02,46.02],
 "lifts":[{"n":"Testhorn-Express","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
 "pistes":[{"n":"Blue 1","r":"1","d":"easy","c":[[7.0,46.01],[7.01,46.005],[7.0,46.0002]]},{"n":"Red 2","r":"2","d":"intermediate","c":[[7.0,46.01],[7.0,46.0002]]}],
 "places":[{"n":"Hütte","k":"restaurant","c":[7.0,46.0052]}]}"""

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SportsSheetUiTest {
    @get:Rule val rules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private var host: ActivityController<ComponentActivity>? = null
    private val files = mapOf("ski/areas.json" to SHEET_TEST_LIST, "ski/testhorn.json" to SHEET_TEST_AREA)
    private val repo = SportsRepository(SportsSource { files[it] })
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @After
    fun tearDown() {
        host?.get()?.let { AppLocalization.setLanguage(it, "en") }
        host?.pause()?.stop()?.destroy()
        host = null
    }

    private fun launch(content: @androidx.compose.runtime.Composable () -> Unit): ComponentActivity {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        activity.setContent(content = content)
        ui.waitForIdle()
        return activity
    }

    private fun readySkiController(withMine: Boolean = false): SportsController {
        val store = SportsStore(null)
        if (withMine) store.setHistory(Sport.SKI, """{"2026-12-12":{"easy":{"s":900,"m":9000,"top":50}}}""")
        val speed = SportsSpeed(Sport.SKI, repo, store)
        val c = SportsController(Sport.SKI, repo, store, scope, null, speed)
        runBlocking {
            withTimeout(5000) { while (c.indexState != Load.READY) delay(5) }
            c.openArea(c.areas[0])
            withTimeout(5000) { while (c.area == null) delay(5) }
            c.beginRoute(to = Endpoint("Bottom", LngLat(7.0, 46.0)), from = Endpoint("Top", LngLat(7.0, 46.01)))
            withTimeout(5000) { while (c.computing || c.options.size < 2) delay(5) }
        }
        return c
    }

    @Test
    fun everySportsGlyphPathParsesCleanly() {
        assertTrue(SportsGlyphs.allPaths.isNotEmpty())
        for (path in SportsGlyphs.allPaths) {
            val parsed = PathParser().parsePathString(path).toPath()
            assertFalse(parsed.isEmpty)
        }
    }

    @Test
    fun routeScreenShowsWebOptionCardsFoldableStepsSegmentedSpeedAndTransportCallback() {
        val c = readySkiController(withMine = true)
        var directionsTo: Endpoint? = null
        var transportTapped = false

        launch {
            SantiagoTheme(language = "en", dark = false) {
                RouteScreen(
                    c = c,
                    onDirections = { directionsTo = it },
                    onTransport = { transportTapped = true },
                    transportTime = "14:25",
                )
            }
        }

        ui.onNodeWithTag("sports-route-option-0").assertIsDisplayed().assertIsSelected()
        ui.onNodeWithTag("sports-route-option-1").assertIsDisplayed().assertIsNotSelected()

        // Tap alternative route card
        ui.onNodeWithTag("sports-route-option-1").performClick()
        ui.waitForIdle()
        assertEquals(1, c.chosen)
        ui.onNodeWithTag("sports-route-option-1").assertIsSelected()

        // Steps start folded; tapping disclosure reveals leg name
        assertFalse(c.stepsOpen)
        ui.onNodeWithTag("sports-route-list").performScrollToNode(hasTestTag("sports-steps-toggle"))
        ui.onNodeWithTag("sports-steps-toggle").performClick()
        ui.waitForIdle()
        assertTrue(c.stepsOpen)
        ui.onNodeWithText("Red 2").assertIsDisplayed()

        // Speed segmented control offers Mine when measured
        ui.onNodeWithTag("sports-route-list").performScrollToNode(hasTestTag("sports-speed-seg"))
        ui.onNodeWithText("Mine").assertIsDisplayed().performClick()
        ui.waitForIdle()
        assertTrue(c.useMine)

        // Transport pill in header and Public transport action both invoke callbacks
        ui.onNodeWithText("14:25").performClick()
        assertTrue(transportTapped)
        ui.onNodeWithTag("sports-route-list").performScrollToNode(hasText("Get there by public transport"))
        ui.onNodeWithText("Get there by public transport").performClick()
        assertEquals("Bottom", directionsTo?.title)
    }

    @Test
    fun areaScreenSelectionCardDisplaysCompactActionsAndStartsRoute() {
        val c = readySkiController()
        c.endRoute()
        c.pick(Pick(PickType.SPOT, 0))
        var directionsTo: Endpoint? = null

        launch {
            SantiagoTheme(language = "en", dark = false) {
                AreaScreen(
                    c = c,
                    onDirections = { directionsTo = it },
                    onLink = {},
                    onClose = {},
                )
            }
        }

        ui.onNodeWithTag("sports-selection-card").assertIsDisplayed()
        ui.onNodeWithText("Hütte").assertIsDisplayed()
        ui.onNodeWithText("Public transport").assertIsDisplayed().performClick()
        assertEquals("Hütte", directionsTo?.title)

        ui.onNodeWithText("Ski here").assertIsDisplayed().performClick()
        ui.waitForIdle()
        assertTrue(c.planning)
        assertEquals("Hütte", c.end?.title)
    }

    @Test
    fun darkModeLargeFontReducedMotionAndSwissGermanStayReadable() {
        val c = readySkiController()
        c.choose(1)
        c.stepsOpen = true

        launch {
            val baseDensity = LocalDensity.current
            SantiagoTheme(language = "de", dark = true) {
                CompositionLocalProvider(
                    LocalDensity provides Density(baseDensity.density, fontScale = 2.0f),
                    LocalReducedMotion provides true,
                ) {
                    RouteScreen(
                        c = c,
                        onDirections = {},
                    )
                }
            }
        }

        ui.onNodeWithTag("sports-route-list").performScrollToNode(hasTestTag("sports-route-option-1"))
        ui.onNodeWithTag("sports-route-option-1").assertIsDisplayed().assertIsSelected()
        ui.onNodeWithText("Mit Rot", substring = true).assertIsDisplayed()
        ui.onNodeWithTag("sports-route-list").performScrollToNode(hasText("Normal"))
        ui.onNodeWithText("Normal").assertIsDisplayed()
        ui.onNodeWithTag("sports-route-list").performScrollToNode(hasText("Mit dem öV hinkommen"))
        ui.onNodeWithText("Mit dem öV hinkommen").assertIsDisplayed()
        // Never collides with the stairs translation "Treppen"
        ui.onNodeWithText("Treppen", substring = true).assertDoesNotExist()
    }
}
