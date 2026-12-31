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
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.board.BoardingCoach
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.ui.SantiagoTheme
import kotlin.coroutines.CoroutineContext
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StationDisplayAndUiTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val baseModel
        get() = StationRouterTest.F

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun bernLikeModel(): Station3D.Model =
        baseModel
            .copy(
                key = "bern",
                name = "Bern",
                notices = listOf(Station3D.Notice("Construction in the main underpass: follow the signs on site")),
                levels =
                    listOf(
                        Station3D.Level(-2.0, -8.5, "RBS station"),
                        Station3D.Level(-1.0, -5.0, "Lower level"),
                        Station3D.Level(0.0, 0.0, "Street level"),
                        Station3D.Level(1.0, 6.5, "Level 1"),
                        Station3D.Level(2.0, 8.2, "Level 2"),
                        Station3D.Level(5.0, 21.6, "University terrace"),
                    ),
                stops =
                    baseModel.stops +
                        listOf(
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
                entrances =
                    baseModel.entrances +
                        listOf(
                            Station3D.Entrance("Generationenhaus (edge F)", 0.0, XY(85.0, -36.14), 0),
                            Station3D.Entrance("Bahnhofplatz (main hall)", 0.0, XY(0.0, -34.0), 0),
                        ),
            )
            .let { it.copy(heights = it.levels.heights()) }
            .open()

    private fun bernLikeSolid(model: Station3D.Model): StationSolid =
        StationSolid(
            key = "bern",
            name = "Bern",
            levels = model.levels,
            slabs =
                listOf(
                    StationSolid.Slab(
                        -1.0,
                        -5.0,
                        listOf(listOf(XY(-30.0, -25.0), XY(40.0, -25.0), XY(40.0, 30.0), XY(-30.0, 30.0))),
                    ),
                    StationSolid.Slab(
                        0.0,
                        0.0,
                        listOf(listOf(XY(-70.0, -20.0), XY(60.0, -20.0), XY(60.0, 25.0), XY(-70.0, 25.0))),
                    ),
                    StationSolid.Slab(
                        2.0,
                        8.2,
                        listOf(listOf(XY(-60.0, 0.0), XY(-15.0, 0.0), XY(-15.0, 32.0), XY(-60.0, 32.0))),
                    ),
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
        val route =
            requireNotNull(
                model.rules.route(
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("0000001", "3")),
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "8")),
                    StationRouter.Prefs(day = StationRouterTest.DAY),
                ),
            )
        val floorLabels =
            stationScene(model.open(solid), StationPalette.LIGHT, buildings = false).labels.filter {
                it.kind == "level"
            }
        assertEquals(listOf(-1.0, 0.0, 2.0), floorLabels.map { it.level })
        // SceneLabel stores world coordinates: (x = east, y = height, z = -north)
        val sceneLabels =
            floorLabels +
                listOf(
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

        val boarding =
            prepareDisplayLabels(
                sceneLabels = sceneLabels,
                trainLabels = listOf(SceneLabel("6", "coach-selected", 1.0, 4.0, 0.0, 0.0)),
                model = model,
                route = null,
                from = null,
                to = StationPoint.Platform("1"),
                focusLevel = null,
                allFloors = false,
                frameWhole = false,
                step = null,
                playing = false,
                pov = false,
                language = "fr",
                boardingFloor = 0.0,
            )
        assertTrue(boarding.all { it.level == 0.0 && it.visualKind != "room" })
        assertTrue(boarding.any { it.visualKind == "coach-selected" })
        assertTrue(boarding.any { it.rawText == "1 / 2" })

        val active =
            prepareDisplayLabels(
                sceneLabels = sceneLabels,
                trainLabels = emptyList(),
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
        assertFalse(
            "distant entrance on unrelated building should be culled",
            texts.any { it.contains("Generationenhaus") },
        )

        // Exploring the whole station (`frameWhole = true`) brings back distant entrances translated and keeps bays
        // secondary
        val whole =
            prepareDisplayLabels(
                sceneLabels = sceneLabels,
                trainLabels = emptyList(),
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
        assertFalse(
            labelFitsInViewport(Rect(140f, 548f, 210f, 570f), 412f, 892f, edgePadPx = 6f, obstacles = obstacles),
        )
        assertFalse(labelFitsInViewport(Rect(2f, 200f, 52f, 224f), 412f, 892f, edgePadPx = 6f, obstacles = obstacles))

        // Label in open 3D canvas space fits cleanly
        val openCanvasLabel = Rect(140f, 260f, 204f, 286f)
        assertTrue(labelFitsInViewport(openCanvasLabel, 412f, 892f, edgePadPx = 6f, obstacles = obstacles))
    }

    @Test
    fun floorRailAndCameraShareAdaptToRouteAndHorizontalDevices() {
        val model = bernLikeModel()
        val route =
            requireNotNull(
                model.rules.route(
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("0000001", "3")),
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "8")),
                    StationRouter.Prefs(day = StationRouterTest.DAY),
                ),
            )
        val rail =
            selectRailFloors(
                model.levels,
                route,
                focusLevel = null,
                indoorShown = null,
                language = "fr",
                levelTemplate = "Niveau {1}",
            )
        // Only the floors used by the walk (0 and −1) are shown in the compact rail rather than all 6 levels
        assertEquals(listOf("0", "−1"), rail.map { it.tag })
        assertTrue(rail.all { it.usedByRoute })

        // Portrait bottom sheet reserves camera bottom clearance; horizontal side-docked card leaves right canvas free
        val portraitShare = computeCameraBottomShare(412f, 892f, Rect(0f, 580f, 412f, 892f), isHorizontal = false)
        assertTrue(portraitShare in 0.30..0.40)
        val horizontalShare = computeCameraBottomShare(840f, 412f, Rect(10f, 90f, 380f, 402f), isHorizontal = true)
        assertEquals(0.08, horizontalShare, 1e-6)
    }

    private val mainLooperDispatcher =
        object : CoroutineDispatcher() {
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
        val state =
            StationViewState(
                stationId = "bern",
                scope = CoroutineScope(mainLooperDispatcher),
                initialFrom = from,
                initialTo = to,
                initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
                firstPersonOffered = true,
            )
        state.key = "bern"
        state.loaded = StationCatalog.Loaded(model.copy(heights = model.levels.heights()).open(solid), solid)
        state.scene =
            StationScene(
                MeshData.EMPTY,
                MeshData.EMPTY,
                FloatArray(0),
                emptyList(),
                emptyList(),
                doubleArrayOf(-70.0, -8.5, -30.0, 60.0, 24.0, 30.0),
            )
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
    fun routeHeaderPreservesShortPlatformDistances() {
        val state = prepareLoadedState()
        state.route = requireNotNull(state.route).copy(length = 2, seconds = 2)
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                StationTopHeader(state, titleFallback = null, indoorShown = null, onBack = {})
            }
        }
        ui.onNodeWithText("2 m · 2 s", substring = true).assertIsDisplayed()
    }

    @Test
    fun shortFloorRailFramesCompleteRowsAroundTheActivePlatformAtLargeText() {
        val state = prepareLoadedState()
        val levels =
            selectRailFloors(
                bernLikeModel().levels,
                null,
                null,
                null,
                language = "en",
                activeFloorLevel = -1.0,
            )
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                CompositionLocalProvider(LocalDensity provides Density(1f, 2f)) {
                    StationFloorRail(state, levels, maxHeight = 169.dp)
                }
            }
        }
        ui.waitForIdle()
        val visible = levels.filter { floor ->
            ui.onAllNodesWithContentDescription(floor.displayName).fetchSemanticsNodes().any {
                it.boundsInRoot.height > 0f
            }
        }
        assertEquals(listOf(0.0, -1.0, -2.0), visible.map { it.level.id })
        for (floor in visible) {
            val row = ui.onNodeWithContentDescription(floor.displayName).assertIsDisplayed()
            val bounds = row.getUnclippedBoundsInRoot()
            val height = (bounds.bottom - bounds.top).value
            assertTrue(height >= 44f)
            assertEquals(height, row.fetchSemanticsNode().boundsInRoot.height, 0.5f)
        }
    }

    @Test
    fun stationToolbarAndLoadFailureBothOpenDepartures() {
        val state =
            StationViewState(
                stationId = "bern",
                scope = CoroutineScope(mainLooperDispatcher),
                initialFrom = null,
                initialTo = null,
                initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
            )
        var requests = 0
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                StationScreenLayout(
                    state = state,
                    palette = StationPalette.LIGHT,
                    backdrop = Color.White,
                    reduceMotion = true,
                    uic = null,
                    onBack = {},
                    onDepartures = { requests++ },
                    renderGlSurface = false,
                )
            }
        }
        ui.onNodeWithContentDescription("Departures").assertIsDisplayed().performClick()
        ui.runOnIdle {
            assertEquals(1, requests)
            state.loadError = "The 3D view could not be loaded."
        }
        ui.onNodeWithText("Departures").assertIsDisplayed().performClick()
        ui.runOnIdle { assertEquals(2, requests) }
    }

    @Test
    fun frenchBernFirstScreenHasSingleRouteSummaryNoEnglishUnderpassClutterAndScrollableDetails() {
        val state = prepareLoadedState()
        val r = requireNotNull(state.route)
        val expectedSummary = "${r.length} m · ${fmtDuration(r.seconds)}"

        host.get().setContent {
            SantiagoTheme("fr", dark = true) {
                StationScreenLayout(
                    state = state,
                    palette = StationPalette.DARK,
                    backdrop = Color(0xFF101317),
                    reduceMotion = true,
                    uic = "8507000",
                    onBack = {},
                    onDepartures = {},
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
        ui.onNodeWithText("Travaux dans le passage souterrain principal : suivez la signalétique sur place")
            .assertDoesNotExist()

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
        val state =
            prepareLoadedState(
                model = model,
                from = StationPoint.Platform("3", "0000001"),
                to = StationPoint.Platform("1", "0000001", "B"),
            )
        val boarding =
            BoardingCoaches(
                stationUic = "8507000",
                platformLabel = "1",
                sectors = listOf("A", "B", "C"),
                pickSectors = listOf("B"),
                coaches =
                    listOf(
                        BoardingCoach(
                            11,
                            1,
                            listOf("A"),
                            recommended = false,
                            wheelchair = false,
                            bike = false,
                            closed = false,
                        ),
                        BoardingCoach(
                            12,
                            2,
                            listOf("B"),
                            recommended = true,
                            wheelchair = true,
                            bike = false,
                            closed = false,
                        ),
                        BoardingCoach(
                            13,
                            2,
                            listOf("C"),
                            recommended = false,
                            wheelchair = false,
                            bike = true,
                            closed = false,
                        ),
                    ),
                unplaced = false,
            )
        state.train =
            requireNotNull(
                StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors),
            )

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
                            onDepartures = {},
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

        // Selecting recommended Coach 12 reveals train floor, opens SelectedCoachOverlayCard, and steps cleanly to
        // Coach 13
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

    @Test
    fun allSixViewsFitDeterministicallyInsideUsableViewportAndTapPicksFramedCoach() {
        val base = bernLikeModel()
        val model =
            base
                .copy(
                    levels =
                        listOf(
                            Station3D.Level(-2.0, -8.5, "RBS station"),
                            Station3D.Level(-1.0, -5.0, "Lower level"),
                            Station3D.Level(0.0, 0.0, "Street level"),
                            Station3D.Level(1.0, 6.5, "Level 1"),
                            Station3D.Level(2.0, 8.2, "Level 2"),
                            Station3D.Level(3.0, 17.0, "Level 3"),
                            Station3D.Level(4.0, 19.8, "Grosse Schanze"),
                            Station3D.Level(5.0, 21.6, "University terrace"),
                        ),
                    graph =
                        base.graph.copy(
                            nodes =
                                base.graph.nodes +
                                    listOf(
                                        XYL(-15.0, 210.0, 5.0),
                                        XYL(-60.0, 180.0, 5.0),
                                    ),
                        ),
                )
                .open()
        val solid =
            bernLikeSolid(model)
                .copy(
                    slabs =
                        bernLikeSolid(model).slabs +
                            listOf(
                                StationSolid.Slab(
                                    -2.0,
                                    -8.5,
                                    listOf(listOf(XY(-12.0, 41.0), XY(93.0, 41.0), XY(93.0, 154.0), XY(-12.0, 154.0))),
                                ),
                            ),
                )
        val scene =
            StationScene(
                MeshData.EMPTY,
                MeshData.EMPTY,
                FloatArray(0),
                emptyList(),
                emptyList(),
                doubleArrayOf(-614.0, -8.5, -384.0, 286.0, 22.8, 339.0),
            )

        // Exact probe09-station.png portrait screen & chrome bounds (1080×2400: header y=0..540, sheet y=1317..2400,
        // rail x=920..1080)
        val size = IntSize(1080, 2400)
        val w = size.width.toFloat()
        val h = size.height.toFloat()
        val portraitInsets =
            computeCameraViewportInsets(
                viewportWidthPx = w,
                viewportHeightPx = h,
                topStartRect = Rect(26f, 136f, 905f, 540f),
                topEndRect = Rect(930f, 136f, 1052f, 256f),
                rightRailRect = Rect(920f, 300f, 1052f, 1290f),
                bottomCardRect = Rect(0f, 1317f, 1080f, 2400f),
                isHorizontal = false,
                statusBarTopPx = 128f,
                navBarBottomPx = 72f,
            )
        assertEquals(540.0 / 2400.0, portraitInsets.topShare, 1e-4)
        assertEquals((2400.0 - 1317.0) / 2400.0, portraitInsets.bottomShare, 1e-4)

        val state =
            StationViewState(
                stationId = "bern",
                scope = CoroutineScope(mainLooperDispatcher),
                initialFrom = null,
                initialTo = StationPoint.Platform("1", "8507000", "B"),
                initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
                firstPersonOffered = true,
            )
        state.key = "bern"
        state.loaded = StationCatalog.Loaded(model.copy(heights = model.levels.heights()).open(solid), solid)
        state.scene = scene
        val coaches =
            (1..8).map { i ->
                val sec =
                    when {
                        i <= 3 -> "A"
                        i <= 6 -> "B"
                        else -> "C"
                    }
                StationTrain.Coach(i, if (i <= 3) 1 else 2, listOf(sec), recommended = i >= 4)
            }
        state.train = requireNotNull(StationTrain.layout(model, "1", coaches, listOf("A", "B", "C")))

        fun assertPointInUsableViewport(
            label: String,
            cam: StationCamera,
            wx: Double,
            wy: Double,
            wz: Double,
            ins: StationViewportInsets = portraitInsets,
        ) {
            val p =
                requireNotNull(
                    StationCamera.project(cam.viewProjection(w, h), wx.toFloat(), wy.toFloat(), wz.toFloat(), w, h),
                )
            val minX = (ins.leftShare * w).toFloat()
            val maxX = ((1.0 - ins.rightShare) * w).toFloat()
            val minY = (ins.topShare * h).toFloat()
            val maxY = ((1.0 - ins.bottomShare) * h).toFloat()
            assertTrue("$label projected outside usable X [$minX..$maxX]: ${p[0]}", p[0] in minX..maxX)
            assertTrue("$label projected outside usable Y [$minY..$maxY]: ${p[1]}", p[1] in minY..maxY)
        }

        // 1. Opening boarding view (no route yet, boarding platform + sector B): train & platform sit inside
        // y=540..1317
        val openCam = framingFor(state, scene, model, size, portraitInsets)
        state.snapCamera(openCam)
        assertTrue("boarding open distance blew up: ${openCam.distance}", openCam.distance in 25.0..240.0)
        assertEquals(0.0, state.trainFloor ?: -99.0, 1e-6)
        val car5 = state.train!!.cars.first { it.coach?.number == 5 }
        val mid5 = (car5.a + car5.b) * 0.5
        assertPointInUsableViewport("boarding open coach 5", openCam, mid5.x, 2.0 * state.stretch, -mid5.y)

        // Tapping the projected pixel of Coach 5 accurately selects Coach 5
        val pCoach5 =
            requireNotNull(
                StationCamera.project(
                    openCam.viewProjection(w, h),
                    mid5.x.toFloat(),
                    (1.8 * state.stretch).toFloat(),
                    (-mid5.y).toFloat(),
                    w,
                    h,
                ),
            )
        assertTrue(state.tap(pCoach5[0], pCoach5[1], w, h))
        assertEquals(car5.index, state.selectedCoach)

        // 2. Coach view (probe09-coach.png insets: header y=0..350, coach card y=1835..2400)
        val coachInsets =
            computeCameraViewportInsets(
                viewportWidthPx = w,
                viewportHeightPx = h,
                topStartRect = Rect(26f, 136f, 480f, 350f),
                topEndRect = Rect(930f, 136f, 1052f, 256f),
                rightRailRect = Rect(920f, 300f, 1052f, 1790f),
                bottomCardRect = Rect(28f, 1835f, 1052f, 2360f),
                isHorizontal = false,
            )
        val coachCam = framingFor(state, scene, model, size, coachInsets)
        assertTrue(coachCam.distance < openCam.distance)
        assertPointInUsableViewport("selected coach 5", coachCam, mid5.x, 2.0 * state.stretch, -mid5.y, coachInsets)
        val flyToCoach = StationFly.plan(openCam, coachCam, reduceMotion = false)
        assertTrue(flyToCoach.durationMs in StationFly.MIN_DURATION_MS..StationFly.MAX_DURATION_MS)

        // 3. Explicit Show the train view
        state.showTrain()
        val trainCam = framingFor(state, scene, model, size, portraitInsets)
        assertPointInUsableViewport("show train", trainCam, mid5.x, 2.0 * state.stretch, -mid5.y)

        // 4. Route overview, active step, and First-person (POV) view + exit transition
        state.setEnds(StationPoint.Platform("3", "0000001"), StationPoint.Platform("1", "0000001", "B"))
        awaitRoute(state)
        val route = requireNotNull(state.route)
        val routeCam = framingFor(state, scene, model, size, portraitInsets)
        val rMid = route.points[route.points.size / 2]
        assertPointInUsableViewport(
            "route overview mid",
            routeCam,
            rMid.x,
            model.z(rMid.level) * state.stretch,
            -rMid.y,
        )

        state.goToStep(0)
        val stepCam = framingFor(state, scene, model, size, portraitInsets)
        val s0 = route.points[route.steps[0].from]
        assertPointInUsableViewport("step 0 start", stepCam, s0.x, model.z(s0.level) * state.stretch, -s0.y)

        state.setFirstPerson(true)
        assertTrue(state.pov)
        val eye = requireNotNull(state.povEye())
        val povCam = StationFirstPerson.camera(eye, state.povLook, StationFirstPerson.fovFor(w.toDouble() / h))
        assertTrue(povCam.firstPerson)
        state.camera = povCam
        state.setFirstPerson(false)
        assertFalse(state.pov)
        val afterPovCam = framingFor(state, scene, model, size, portraitInsets)
        assertPointInUsableViewport(
            "after leaving first person",
            afterPovCam,
            s0.x,
            model.z(s0.level) * state.stretch,
            -s0.y,
        )

        // 5. Floor views: Level -2 (RBS slab) and Level +5 (graph-nodes-only floor)
        state.chooseFloor(-2.0)
        assertEquals(Pair(-2f, -2f), state.focus)
        val rbsCam = framingFor(state, scene, model, size, portraitInsets)
        assertPointInUsableViewport("floor -2 RBS center", rbsCam, 40.5, -8.5 * state.stretch, -97.5)

        state.chooseFloor(5.0)
        assertEquals(Pair(5f, 5f), state.focus)
        val terraceCam = framingFor(state, scene, model, size, portraitInsets)
        assertPointInUsableViewport("floor +5 terrace node", terraceCam, -37.5, 21.6 * state.stretch, -195.0)

        // Stepping along route automatically clears manual floor lock
        state.goToStep(0)
        assertEquals(null, state.focusLevel)

        // 6. Show all / Whole station view restores all floors and fits the complex inside usable viewport
        state.showWholeStation()
        assertTrue(state.frameWhole)
        assertEquals(null, state.focusLevel)
        assertEquals(null, state.selectedCoach)
        assertEquals(Pair(-10000f, 10000f), state.focus)
        val wholeCam = framingFor(state, scene, model, size, portraitInsets)
        assertPointInUsableViewport("whole station hall", wholeCam, -5.0, 0.0, -5.0)
    }

    @Test
    fun portraitBoardingOpenKeepsLowerRightButtonsReachableAboveSheetAndAutoScrollsActiveFloor() {
        val base = bernLikeModel()
        val model =
            base
                .copy(
                    levels =
                        listOf(
                            Station3D.Level(-2.0, -8.5, "RBS station"),
                            Station3D.Level(-1.0, -5.0, "Lower level"),
                            Station3D.Level(0.0, 0.0, "Street level"),
                            Station3D.Level(1.0, 6.5, "Level 1"),
                            Station3D.Level(2.0, 8.2, "Level 2"),
                            Station3D.Level(3.0, 17.0, "Level 3"),
                            Station3D.Level(4.0, 19.8, "Grosse Schanze"),
                            Station3D.Level(5.0, 21.6, "University terrace"),
                        ),
                )
                .open()
        val state =
            prepareLoadedState(
                model = model,
                from = null,
                to = StationPoint.Platform("1", "8507000", "B"),
            )
        val boarding =
            BoardingCoaches(
                stationUic = "8507000",
                platformLabel = "1",
                sectors = listOf("A", "B", "C"),
                pickSectors = listOf("B"),
                coaches =
                    (1..8).map { i ->
                        val sec =
                            when {
                                i <= 3 -> "A"
                                i <= 6 -> "B"
                                else -> "C"
                            }
                        BoardingCoach(
                            i,
                            if (i <= 3) 1 else 2,
                            listOf(sec),
                            recommended = i >= 4,
                            wheelchair = i == 5,
                            bike = false,
                            closed = false,
                        )
                    },
                unplaced = false,
            )
        state.train =
            requireNotNull(
                StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors),
            )

        host.get().setContent {
            SantiagoTheme("en", dark = true) {
                Box(Modifier.size(width = 412.dp, height = 892.dp)) {
                    StationScreenLayout(
                        state = state,
                        palette = StationPalette.DARK,
                        backdrop = Color(0xFF141518),
                        reduceMotion = true,
                        uic = "8507000",
                        boarding = boarding,
                        onBack = {},
                        onDepartures = {},
                        renderGlSurface = false,
                    )
                }
            }
        }
        ui.waitForIdle()

        // Lowest right-hand camera buttons ("Show the whole station" and "Show the train") sit strictly above the sheet
        val showTrainNode = ui.onNodeWithContentDescription("Show the train")
        val showWholeNode = ui.onNodeWithContentDescription("Show the whole station")
        showTrainNode.assertIsDisplayed()
        showWholeNode.assertIsDisplayed()
        val trainBtnBottom = showTrainNode.getUnclippedBoundsInRoot().bottom
        val sheetGripTop = ui.onNodeWithContentDescription("Show more of the card").getUnclippedBoundsInRoot().top
        assertTrue(
            "lower right button ($trainBtnBottom) overlapped bottom sheet ($sheetGripTop)",
            trainBtnBottom <= sheetGripTop,
        )

        // Active train floor 0 is auto-scrolled into view on 8-floor Bern rail (not stuck showing only +5..+2)
        val floor0Node = ui.onNodeWithContentDescription("Level 0, Street level")
        floor0Node.assertIsDisplayed().performClick()
        ui.waitForIdle()
        floor0Node.assertIsSelected()
        ui.runOnIdle { assertEquals(0.0, state.focusLevel ?: -99.0, 1e-6) }

        // Clicking lowest button "Show the train" is reachable and frames the train
        showTrainNode.performClick()
        ui.waitForIdle()
        ui.runOnIdle {
            assertTrue(state.frameOnTrain)
            assertEquals(0.0, state.trainFloor ?: -99.0, 1e-6)
        }
    }

    @Test
    fun deskAndCompactLandscapeSizingDockSideSheetAndReserveOpenRightViewport() {
        assertFalse(isHorizontalStationLayout(412f, 892f))
        assertTrue("compact landscape phone must dock side sheet", isHorizontalStationLayout(560f, 330f))
        assertTrue("desk / square tablet window must dock side sheet", isHorizontalStationLayout(760f, 800f))

        // Desk window: side-docked card on left leaves wide unobstructed right pane for 3D camera
        val deskInsets =
            computeCameraViewportInsets(
                viewportWidthPx = 1024f,
                viewportHeightPx = 800f,
                topStartRect = Rect(10f, 10f, 340f, 86f),
                topEndRect = Rect(968f, 10f, 1012f, 54f),
                rightRailRect = Rect(956f, 64f, 1012f, 420f),
                bottomCardRect = Rect(10f, 260f, 406f, 790f),
                isHorizontal = true,
            )
        assertTrue(
            "desk left share should reserve side sheet: ${deskInsets.leftShare}",
            deskInsets.leftShare in 0.38..0.42,
        )
        assertTrue("desk vertical span should remain open: ${deskInsets.bottomShare}", deskInsets.bottomShare < 0.05)

        val model = bernLikeModel()
        val state =
            prepareLoadedState(
                model = model,
                from = StationPoint.Platform("3", "0000001"),
                to = StationPoint.Platform("1", "0000001", "B"),
            )
        val boarding =
            BoardingCoaches(
                stationUic = "8507000",
                platformLabel = "1",
                sectors = listOf("A", "B", "C"),
                pickSectors = listOf("B"),
                coaches =
                    listOf(
                        BoardingCoach(
                            1,
                            1,
                            listOf("A"),
                            recommended = false,
                            wheelchair = false,
                            bike = false,
                            closed = false,
                        ),
                        BoardingCoach(
                            2,
                            2,
                            listOf("B"),
                            recommended = true,
                            wheelchair = false,
                            bike = false,
                            closed = false,
                        ),
                    ),
                unplaced = false,
            )
        state.train =
            requireNotNull(
                StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors),
            )

        // Render desk layout (760×800 dp) and verify side-docking + full right-control reachability
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.size(width = 760.dp, height = 800.dp)) {
                    StationScreenLayout(
                        state = state,
                        palette = StationPalette.LIGHT,
                        backdrop = Color(0xFFF3F1EC),
                        reduceMotion = true,
                        uic = "8507000",
                        boarding = boarding,
                        onBack = {},
                        onDepartures = {},
                        renderGlSurface = false,
                    )
                }
            }
        }
        ui.waitForIdle()

        val gripRight = ui.onNodeWithContentDescription("Show more of the card").getUnclippedBoundsInRoot().right
        assertTrue("desk guidance sheet should side-dock (< 430dp), got $gripRight", gripRight <= 430.dp)
        ui.onNodeWithContentDescription("Show the train").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(state.frameOnTrain) }
    }
}
