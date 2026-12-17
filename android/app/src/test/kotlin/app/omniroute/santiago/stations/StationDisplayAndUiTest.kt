package app.omniroute.santiago.stations

import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.board.BoardingCoach
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.ui.SantiagoTheme
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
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
import kotlin.coroutines.CoroutineContext

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StationDisplayAndUiTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val baseModel get() = StationRouterTest.F

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun bernLikeModel(): Station3D.Model = baseModel.copy(
        key = "bern",
        name = "Bern",
        notices = listOf(Station3D.Notice("Construction in the main underpass: follow the signs on site")),
        levels = listOf(
            Station3D.Level(-2.0, -8.5, "RBS station"),
            Station3D.Level(-1.0, -5.0, "Lower level"),
            Station3D.Level(0.0, 0.0, "Street level"),
            Station3D.Level(1.0, 6.5, "Level 1"),
            Station3D.Level(2.0, 8.2, "Level 2"),
            Station3D.Level(5.0, 21.6, "University terrace"),
        ),
        stops = baseModel.stops + listOf(
            Station3D.Stop("8507000", "7", "train", "Bern", 0.0, XY(-30.0, 14.0), 12),
            Station3D.Stop("8507000", "8", "train", "Bern", 0.0, XY(-40.0, 14.0), 13),
            Station3D.Stop("8507000", "23", "train", "Bern RBS", -2.0, XY(32.0, 99.0), 10),
            Station3D.Stop("8507000", "24", "train", "Bern RBS", -2.0, XY(32.0, 99.0), 10),
            Station3D.Stop("8507001", "W", "bus", "Bern, PostAuto", 2.0, XY(-50.0, 7.7), 1),
            Station3D.Stop("8507001", "V", "bus", "Bern, PostAuto", 2.0, XY(-44.8, 11.5), 1),
            Station3D.Stop("8507001", "U", "bus", "Bern, PostAuto", 2.0, XY(-39.6, 15.3), 1),
            Station3D.Stop("8507001", "T", "bus", "Bern, PostAuto", 2.0, XY(-34.4, 19.1), 1),
            Station3D.Stop("8507001", "S", "bus", "Bern, PostAuto", 2.0, XY(-29.2, 23.0), 1),
            Station3D.Stop("8507001", "R", "bus", "Bern, PostAuto", 2.0, XY(-23.3, 27.0), 1),
        ),
        entrances = baseModel.entrances + listOf(
            Station3D.Entrance("Generationenhaus (edge F)", 0.0, XY(85.0, -36.14), 0),
            Station3D.Entrance("Bahnhofplatz (main hall)", 0.0, XY(0.0, -34.0), 0),
        ),
    )

    private fun bernLikeSolid(model: Station3D.Model): StationSolid = StationSolid(
        key = "bern",
        name = "Bern",
        levels = model.levels,
        slabs = listOf(
            StationSolid.Slab(-1.0, -5.0, listOf(listOf(XY(-30.0, -25.0), XY(40.0, -25.0), XY(40.0, 30.0), XY(-30.0, 30.0)))),
            StationSolid.Slab(0.0, 0.0, listOf(listOf(XY(-70.0, -20.0), XY(60.0, -20.0), XY(60.0, 25.0), XY(-70.0, 25.0)))),
            StationSolid.Slab(2.0, 8.2, listOf(listOf(XY(-60.0, 0.0), XY(-15.0, 0.0), XY(-15.0, 32.0), XY(-60.0, 32.0)))),
        ),
        walls = emptyList(),
        rooms = emptyList(),
        pins = emptyList(),
        connectors = emptyList(),
        tracks = emptyList(),
        labels = emptyList(),
        shell = emptyList(),
        attribution = listOf("© OpenStreetMap contributors"),
    )

    @Test
    fun bernRoutePrioritizesRailPlatformsAndLabeledFloorsOverBusBaysAndDistantEntrances() {
        val model = bernLikeModel()
        val solid = bernLikeSolid(model)
        val route = requireNotNull(
            StationRouter.route(
                model,
                StationRouter.Endpoint.Stop(StationRouter.StopRef("0000001", "3")),
                StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "8")),
                StationRouter.Prefs(day = StationRouterTest.DAY),
            ),
        )
        // SceneLabel stores world coordinates: (x = east, y = height, z = -north)
        val sceneLabels = listOf(
            SceneLabel("W", "platform", -50.0, 10.4, -7.7, 2.0),
            SceneLabel("V", "platform", -44.8, 10.4, -11.5, 2.0),
            SceneLabel("U", "platform", -39.6, 10.4, -15.3, 2.0),
            SceneLabel("T", "platform", -34.4, 10.4, -19.1, 2.0),
            SceneLabel("S", "platform", -29.2, 10.4, -23.0, 2.0),
            SceneLabel("R", "platform", -23.3, 10.4, -27.0, 2.0),
            SceneLabel("1 / 2", "platform", 10.0, 2.2, -14.0, 0.0),
            SceneLabel("3 / 4", "platform", 10.0, 2.2, 14.0, 0.0),
            SceneLabel("7 / 8", "platform", -35.0, 2.2, -14.0, 0.0),
            SceneLabel("23 / 24", "platform", 32.0, -6.3, -99.0, -2.0),
            // From the start (10, -14), one entrance is 46 m away and the other is 78 m away.
            SceneLabel("Near entry", "entrance", 50.0, 3.2, 36.14, 0.0),
            SceneLabel("Generationenhaus (edge F)", "entrance", 85.0, 3.2, 36.14, 0.0),
            SceneLabel("Main underpass", "place", 0.0, -1.8, 0.0, -1.0),
            SceneLabel("Drinks of the World", "room", 2.0, -2.1, -2.0, -1.0),
        )
        val floorLabels = buildFloorSlabLabels(model, solid, "fr")
        // The fixture has upper-level walkable areas on level 1 even without an explicit slab.
        assertTrue(model.areas.any { it.level == 1.0 && it.ring.size >= 3 })
        assertEquals(listOf("−1 · Niveau inférieur", "0 · Niveau de la rue", "Niveau 1", "Niveau 2"),
            floorLabels.map { it.text })

        val active = prepareDisplayLabels(
            sceneLabels = sceneLabels,
            trainLabels = emptyList(),
            floorLabels = floorLabels,
            model = model,
            route = route,
            from = StationPoint.Platform("3"),
            to = StationPoint.Platform("8"),
            focusLevel = null,
            allFloors = false,
            frameWhole = false,
            step = null,
            playing = false,
            pov = false,
            language = "fr",
        )

        val texts = active.map { it.displayText }
        // Endpoint platforms win top priority and highlight
        assertEquals("platform-selected", active.first { it.rawText == "7 / 8" }.visualKind)
        assertEquals("platform-selected", active.first { it.rawText == "3 / 4" }.visualKind)
        assertTrue(active.indexOfFirst { it.rawText == "7 / 8" } < active.indexOfFirst { it.rawText == "1 / 2" })
        // Route floors are clearly labeled
        assertTrue("0 · Niveau de la rue" in texts)
        assertTrue("−1 · Niveau inférieur" in texts)
        // Nearby generic place sign is translated in French; shop brand proper noun stays untouched
        assertTrue("Passage souterrain principal" in texts)
        assertTrue("Drinks of the World" in texts)
        // Level +2 PostAuto bays W..R and distant 78 m Generationenhaus entrance do not clutter the rail walk
        for (bay in listOf("W", "V", "U", "T", "S", "R")) {
            assertFalse("unexpected bus bay $bay on active rail route", bay in texts)
        }
        assertTrue("nearby entrance stays available", "Near entry" in texts)
        assertFalse("distant entrance on unrelated building should be culled", texts.any { it.contains("Generationenhaus") })

        // Exploring the whole station (`frameWhole = true`) brings back distant entrances translated and keeps bays secondary
        val whole = prepareDisplayLabels(
            sceneLabels = sceneLabels,
            trainLabels = emptyList(),
            floorLabels = floorLabels,
            model = model,
            route = route,
            from = StationPoint.Platform("3"),
            to = StationPoint.Platform("8"),
            focusLevel = null,
            allFloors = true,
            frameWhole = true,
            step = null,
            playing = false,
            pov = false,
            language = "fr",
        )
        val gen = whole.firstOrNull { it.rawText == "Generationenhaus (edge F)" }
        assertNotNull(gen)
        assertEquals("Generationenhaus (quai F)", gen!!.displayText)
        val bayW = whole.first { it.rawText == "W" }
        val plat12 = whole.first { it.rawText == "1 / 2" }
        assertEquals("bay", bayW.visualKind)
        assertTrue("rail platforms must outrank bus bays", plat12.priority > bayW.priority)
        assertTrue(bayW.maxDistance < 250.0)
    }

    @Test
    fun safeInsetsKeepLabelsClearOfZoomButtonsHeaderAndSheet() {
        val viewportOrigin = Offset(0f, 0f)
        val rightZoomButtons = expandObstacleRect(Rect(348f, 240f, 402f, 420f), viewportOrigin, clearancePx = 6f)
        val topHeader = expandObstacleRect(Rect(10f, 10f, 260f, 74f), viewportOrigin, clearancePx = 6f)
        val bottomSheet = expandObstacleRect(Rect(0f, 560f, 412f, 892f), viewportOrigin, clearancePx = 6f)
        val obstacles = listOf(topHeader, rightZoomButtons, bottomSheet)

        // Label '23 / 24' projected behind the '+' zoom button is rejected cleanly
        val underPlusButton = Rect(336f, 252f, 396f, 278f)
        assertFalse(labelFitsInViewport(underPlusButton, 412f, 892f, edgePadPx = 6f, obstacles = obstacles))

        // Labels overlapping top header, bottom sheet, or screen edge margin are rejected
        assertFalse(labelFitsInViewport(Rect(40f, 58f, 110f, 82f), 412f, 892f, edgePadPx = 6f, obstacles = obstacles))
        assertFalse(labelFitsInViewport(Rect(140f, 548f, 210f, 570f), 412f, 892f, edgePadPx = 6f, obstacles = obstacles))
        assertFalse(labelFitsInViewport(Rect(2f, 200f, 52f, 224f), 412f, 892f, edgePadPx = 6f, obstacles = obstacles))

        // Label in open 3D canvas space fits cleanly
        val openCanvasLabel = Rect(140f, 260f, 204f, 286f)
        assertTrue(labelFitsInViewport(openCanvasLabel, 412f, 892f, edgePadPx = 6f, obstacles = obstacles))
    }

    @Test
    fun floorRailAndCameraShareAdaptToRouteAndHorizontalDevices() {
        val model = bernLikeModel()
        val route = requireNotNull(
            StationRouter.route(
                model,
                StationRouter.Endpoint.Stop(StationRouter.StopRef("0000001", "3")),
                StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "8")),
                StationRouter.Prefs(day = StationRouterTest.DAY),
            ),
        )
        val rail = selectRailFloors(model.levels, route, focusLevel = null, indoorShown = null, language = "fr", levelTemplate = "Niveau {1}")
        // Only the floors used by the walk (0 and −1) are shown in the compact rail rather than all 6 levels
        assertEquals(listOf("0", "−1"), rail.map { it.tag })
        assertTrue(rail.all { it.usedByRoute })

        // Portrait bottom sheet reserves camera bottom clearance; horizontal side-docked card leaves right canvas free
        val portraitShare = computeCameraBottomShare(412f, 892f, Rect(0f, 580f, 412f, 892f), isHorizontal = false)
        assertTrue(portraitShare in 0.30..0.40)
        val horizontalShare = computeCameraBottomShare(840f, 412f, Rect(10f, 90f, 380f, 402f), isHorizontal = true)
        assertEquals(0.08, horizontalShare, 1e-6)
    }

    private val mainLooperDispatcher = object : CoroutineDispatcher() {
        private val handler = Handler(Looper.getMainLooper())
        override fun dispatch(context: CoroutineContext, block: Runnable) {
            if (Looper.myLooper() == Looper.getMainLooper()) block.run() else handler.post(block)
        }
    }

    private fun prepareLoadedState(
        model: Station3D.Model = bernLikeModel(),
        from: StationPoint? = StationPoint.Coordinate(46.9488, 7.4391, 0.0),
        to: StationPoint? = StationPoint.Platform("8", "8507000"),
    ): StationViewState {
        val solid = bernLikeSolid(model)
        val state = StationViewState(
            stationId = "bern",
            scope = CoroutineScope(mainLooperDispatcher),
            initialFrom = from,
            initialTo = to,
            initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
            firstPersonOffered = true,
        )
        state.key = "bern"
        state.loaded = StationCatalog.Loaded(model, solid)
        state.scene = StationScene(MeshData.EMPTY, MeshData.EMPTY, FloatArray(0), emptyList(), emptyList(), doubleArrayOf(-70.0, -8.5, -30.0, 60.0, 24.0, 30.0))
        state.drawn = true
        state.computeRoute()
        awaitRoute(state)
        return state
    }

    private fun awaitRoute(state: StationViewState) {
        // The real routing job resumes on a Handler after work on Dispatchers.Default.
        // Under Robolectric the main looper is paused independently of the test clock.
        ui.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            !state.routing
        }
    }

    @Test
    fun frenchBernFirstScreenHasSingleRouteSummaryNoEnglishUnderpassClutterAndScrollableDetails() {
        val state = prepareLoadedState()
        val r = requireNotNull(state.route)
        val expectedSummary = "${RouterWords.fmtDist(r.length.toDouble())} · ${fmtDuration(r.seconds)}"

        host.get().setContent {
            SantiagoTheme("fr", dark = true) {
                StationScreenLayout(
                    state = state,
                    palette = StationPalette.DARK,
                    backdrop = Color(0xFF101317),
                    reduceMotion = true,
                    uic = "8507000",
                    onBack = {},
                    onOpenWeb = {},
                    onScanSign = {},
                    renderGlSurface = false,
                )
            }
        }
        ui.waitForIdle()

        // Title and focal French destination headline
        ui.onNodeWithText("Bern").assertIsDisplayed()
        ui.onNodeWithText("Le chemin vers Voie 8").assertIsDisplayed()
        ui.onNodeWithText("Départ").assertIsDisplayed()
        ui.onNodeWithText("Sans marches").assertIsDisplayed()
        ui.onNodeWithText("Lire un panneau").assertIsDisplayed()

        // Single authoritative distance/duration summary in top header (never duplicated above and below)
        ui.onAllNodesWithText(expectedSummary, substring = true).assertCountEquals(1)

        // Raw English underpass construction notice never leaks or clutters the first screen
        ui.onNodeWithText("Construction in the main underpass: follow the signs on site").assertDoesNotExist()
        ui.onNodeWithText("Travaux dans le passage souterrain principal : suivez la signalétique sur place").assertDoesNotExist()

        // Opening the endpoint picker translates 'Generationenhaus (edge F)' -> 'Generationenhaus (quai F)'
        ui.onNodeWithContentDescription("À: Voie 8").performScrollTo().performClick()
        ui.onNodeWithText("Generationenhaus (quai F)").performScrollTo().assertIsDisplayed()
        // Dismiss dropdown by re-selecting Voie 8 and wait for async routing on Dispatchers.Default to settle
        ui.onNodeWithText("Voie 8").performScrollTo().performClick()
        awaitRoute(state)
        ui.waitForIdle()

        // Expanding 'Toutes les étapes' reveals every step and the translated French station notice via scrolling
        ui.onNodeWithContentDescription("Toutes les étapes").performScrollTo().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Travaux dans le passage souterrain principal : suivez la signalétique sur place")
            .performScrollTo()
            .assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w840dp-h412dp-land-mdpi")
    fun selectedCoachFloorFocusLargeFontScaleAndHorizontalLayoutRespectControls() {
        val model = bernLikeModel()
        val state = prepareLoadedState(
            model = model,
            from = StationPoint.Platform("3", "0000001"),
            to = StationPoint.Platform("1", "0000001", "B"),
        )
        val boarding = BoardingCoaches(
            stationUic = "8507000",
            platformLabel = "1",
            sectors = listOf("A", "B", "C"),
            pickSectors = listOf("B"),
            coaches = listOf(
                BoardingCoach(11, 1, listOf("A"), recommended = false, wheelchair = false, bike = false, closed = false),
                BoardingCoach(12, 2, listOf("B"), recommended = true, wheelchair = true, bike = false, closed = false),
                BoardingCoach(13, 2, listOf("C"), recommended = false, wheelchair = false, bike = true, closed = false),
            ),
            unplaced = false,
        )
        state.train = requireNotNull(StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors))

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.35f)) {
                    Box(Modifier.size(width = 840.dp, height = 412.dp)) {
                        StationScreenLayout(
                            state = state,
                            palette = StationPalette.LIGHT,
                            backdrop = Color(0xFFEEF1F4),
                            reduceMotion = true,
                            uic = "8507000",
                            boarding = boarding,
                            onBack = {},
                            onOpenWeb = {},
                            renderGlSurface = false,
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        // Horizontal device at 1.35x large font scale keeps floor rail, zoom controls, and boarding strip accessible
        ui.onNodeWithContentDescription("Zoom in").assertIsDisplayed()
        ui.onNodeWithContentDescription("Level −1, Lower level").assertIsDisplayed().performClick()
        ui.runOnIdle { assertEquals(-1.0, state.focusLevel ?: 99.0, 1e-6) }

        // Selecting recommended Coach 12 reveals train floor, opens SelectedCoachOverlayCard, and steps cleanly to Coach 13
        ui.onNodeWithContentDescription("Coach 12, Class 2, Sector B, Wheelchair space, Recommended")
            .performScrollTo()
            .performClick()
        ui.waitForIdle()
        ui.runOnIdle {
            assertEquals(1, state.selectedCoach)
            assertEquals(0.0, state.trainFloor ?: -99.0, 1e-6)
        }
        ui.onNodeWithText("Coach 12").assertIsDisplayed()
        ui.onNodeWithContentDescription("Coach 13").performClick()
        ui.runOnIdle { assertEquals(2, state.selectedCoach) }
        ui.onNodeWithText("Coach 13").assertIsDisplayed()

        // Dismissing selected coach restores guidance card
        ui.onNodeWithContentDescription("Close").performClick()
        ui.runOnIdle { assertEquals(null, state.selectedCoach) }
        ui.onNodeWithText("The way to Platform 1 · sector B").assertIsDisplayed()
    }
}
