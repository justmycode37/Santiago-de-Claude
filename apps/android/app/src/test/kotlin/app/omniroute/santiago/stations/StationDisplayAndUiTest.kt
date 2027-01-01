package app.omniroute.santiago.stations

import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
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
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.board.BoardingCoach
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.ui.SantiagoTheme
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import org.json.JSONArray
import org.json.JSONObject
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
            .open {
                val notice = JSONObject().put("text", "Construction in the main underpass: follow the signs on site")
                put("notices", JSONArray().put(notice))
            }

    @Test
    fun floorRailHasTheFloorsOfTheWay() {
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
        val state =
            StationViewState(
                stationId = "bern",
                scope = CoroutineScope(mainLooperDispatcher),
                initialFrom = from,
                initialTo = to,
                initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
                firstPersonOffered = true,
            )
        state.withEngine()
        state.open("bern", StationCatalog.Loaded(model))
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
        val (lat, lng) = baseModel.toLatLng(baseModel.stops.first { it.ref == "1" }.xy + XY(2.0, 0.0))
        val state = prepareLoadedState(from = StationPoint.Coordinate(lat, lng, 0.0), to = StationPoint.Platform("1"))
        val route = requireNotNull(state.route)
        assertTrue(route.length in 1..9)
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                StationTopHeader(state, titleFallback = null, indoorShown = null, onBack = {})
            }
        }
        ui.onNodeWithText("${route.length} m · ${fmtDuration(route.seconds)}", substring = true).assertIsDisplayed()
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
                    backdrop = Color.White,
                    uic = null,
                    onBack = {},
                    onDepartures = { requests++ },
                    hasEngine = false,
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
                    backdrop = Color(0xFF101317),
                    uic = "8507000",
                    onBack = {},
                    onDepartures = {},
                    onScanSign = {},
                    hasEngine = false,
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
        state.board(
            StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors),
        )

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.35f)) {
                    Box(Modifier.size(width = 840.dp, height = 412.dp)) {
                        StationScreenLayout(
                            state = state,
                            backdrop = Color(0xFFEEF1F4),
                            uic = "8507000",
                            boarding = boarding,
                            onBack = {},
                            onDepartures = {},
                            hasEngine = false,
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
        state.board(
            StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors),
        )

        host.get().setContent {
            SantiagoTheme("en", dark = true) {
                Box(Modifier.size(width = 412.dp, height = 892.dp)) {
                    StationScreenLayout(
                        state = state,
                        backdrop = Color(0xFF141518),
                        uic = "8507000",
                        boarding = boarding,
                        onBack = {},
                        onDepartures = {},
                        hasEngine = false,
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

        // Desk window: the side-docked card on the left leaves the whole height of the right pane free.
        val desk =
            coveredEdges(
                viewportWidthPx = 1024f,
                viewportHeightPx = 800f,
                topStartRect = Rect(10f, 10f, 340f, 86f),
                topEndRect = Rect(968f, 10f, 1012f, 54f),
                rightRailRect = Rect(956f, 64f, 1012f, 420f),
                bottomCardRect = Rect(10f, 260f, 406f, 790f),
                isHorizontal = true,
            )
        assertTrue("the card's side: $desk", desk[0] in 390..430)
        assertTrue("open to the bottom: $desk", desk[3] < 40)
        // Upright: between the header and the sheet (exact bounds of a 1080×2400 screen).
        val upright =
            coveredEdges(
                viewportWidthPx = 1080f,
                viewportHeightPx = 2400f,
                topStartRect = Rect(26f, 136f, 905f, 540f),
                topEndRect = Rect(930f, 136f, 1052f, 256f),
                rightRailRect = Rect(920f, 300f, 1052f, 1290f),
                bottomCardRect = Rect(0f, 1317f, 1080f, 2400f),
                isHorizontal = false,
                statusBarTopPx = 128f,
                navBarBottomPx = 72f,
            )
        assertEquals(listOf(540, 2400 - 1317), listOf(upright[1], upright[3]))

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
        state.board(
            StationTrain.layout(model, "1", boarding.coaches.map { it.toTrainCoach() }, boarding.sectors),
        )

        // Render desk layout (760×800 dp) and verify side-docking + full right-control reachability
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.size(width = 760.dp, height = 800.dp)) {
                    StationScreenLayout(
                        state = state,
                        backdrop = Color(0xFFF3F1EC),
                        uic = "8507000",
                        boarding = boarding,
                        onBack = {},
                        onDepartures = {},
                        hasEngine = false,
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

    @Test
    fun povSchematicWallsDisclosureIsCompactLocalizedAccessibleAndClearOfControls() {
        val state =
            prepareLoadedState(
                from = StationPoint.Platform("3", "0000001"),
                to = StationPoint.Platform("2", "0000001"),
            )
        val strides = mutableListOf<Double>()
        state.setFirstPerson(true)
        assertTrue(state.pov)

        val cases =
            listOf(
                Triple("en", "Schematic walls", "First person: heights from the model; walls and rooms are schematic."),
                Triple(
                    "de",
                    "Schematische Wände",
                    "Ego-Perspektive: Höhen aus dem Modell; Wände und Räume sind schematisch.",
                ),
                Triple(
                    "fr",
                    "Murs schématiques",
                    "Première personne : hauteurs issues du modèle ; murs et pièces schématiques.",
                ),
                Triple(
                    "it",
                    "Pareti schematiche",
                    "Prima persona: altezze dal modello; pareti e locali sono schematici.",
                ),
            )

        for ((lang, shortText, fullText) in cases) {
            var closeClicks = 0
            host.get().setContent {
                SantiagoTheme(lang, dark = false) {
                    CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.45f)) {
                        Box(Modifier.size(width = 320.dp, height = 640.dp)) {
                            StationScreenLayout(
                                state = state,
                                backdrop = Color(0xFFF3F1EC),
                                uic = "8507000",
                                onBack = { closeClicks++ },
                                onDepartures = {},
                                hasEngine = false,
                            )
                        }
                    }
                }
            }
            ui.waitForIdle()

            // Collapsed by default: compact indication of schematic walls, full long notice stays hidden until tapped
            val badge = ui.onNodeWithText(shortText).assertIsDisplayed()
            ui.onNodeWithText(fullText).assertDoesNotExist()

            val sem = badge.fetchSemanticsNode()
            assertEquals(Role.Button, sem.config.getOrNull(SemanticsProperties.Role))
            assertTrue(SemanticsActions.Expand in sem.config)
            assertNull(sem.config.getOrNull(SemanticsActions.Collapse))

            // Compact footprint on narrow 320dp screen @ 1.45x fontScale: never spans screen or blocks controls
            val badgeBounds = badge.getUnclippedBoundsInRoot()
            val badgeW = badgeBounds.right - badgeBounds.left
            val badgeH = badgeBounds.bottom - badgeBounds.top
            assertTrue("Compact POV badge too wide: $badgeW", badgeW <= 248.dp)
            assertTrue("Compact POV badge too tall: $badgeH", badgeH <= 72.dp)

            val closeWord = translateStationUiString("Close the 3D view", lang)
            val closeNode = ui.onNodeWithContentDescription(closeWord).assertIsDisplayed()
            val closeBounds = closeNode.getUnclippedBoundsInRoot()
            assertTrue(
                "POV badge overlapped Close button ($badgeBounds vs $closeBounds)",
                badgeBounds.top >= closeBounds.bottom,
            )

            // Right-hand POV stride control stays unobstructed to the right of the badge and responds to taps
            val strideM = StationViewState.STRIDE.toInt()
            val strideUpDesc =
                when (lang) {
                    "de" -> "$strideM m weitergehen"
                    "fr" -> "Continuer sur $strideM m"
                    "it" -> "Prosegui per $strideM m"
                    else -> "Walk on $strideM m"
                }
            val strideNode = ui.onNodeWithContentDescription(strideUpDesc).assertIsDisplayed()
            val strideBounds = strideNode.getUnclippedBoundsInRoot()
            assertTrue(
                "POV badge overlapped right stride button ($badgeBounds vs $strideBounds)",
                badgeBounds.right <= strideBounds.left,
            )
            state.attach { channel, message ->
                if (channel == "station.do")
                    JSONObject(message).getJSONObject("do").optJSONObject("what")?.let {
                        if (it.has("stride")) strides += it.getDouble("stride")
                    }
            }
            strides.clear()
            strideNode.performClick()
            ui.waitForIdle()
            assertEquals(listOf(StationViewState.STRIDE), strides)

            // One tap (or accessibility Expand) reveals the full explanation; still clear of right stride buttons &
            // Close
            badge.performClick()
            ui.waitForIdle()
            val expanded = ui.onNodeWithText(fullText).assertIsDisplayed()
            val expSem = expanded.fetchSemanticsNode()
            assertTrue(SemanticsActions.Collapse in expSem.config)
            val expBounds = expanded.getUnclippedBoundsInRoot()
            val expH = expBounds.bottom - expBounds.top
            assertTrue("Expanded POV note ($expH) should be taller than compact badge ($badgeH)", expH > badgeH)
            assertTrue(
                "Expanded POV note overlapped right stride button ($expBounds vs $strideBounds)",
                expBounds.right <= strideBounds.left,
            )

            // Accessibility Collapse returns to compact disclosure; Close control remains clickable
            expanded.performSemanticsAction(SemanticsActions.Collapse)
            ui.waitForIdle()
            ui.onNodeWithText(shortText).assertIsDisplayed()
            ui.onNodeWithText(fullText).assertDoesNotExist()
            closeNode.performClick()
            assertEquals(1, closeClicks)
        }
    }
}
