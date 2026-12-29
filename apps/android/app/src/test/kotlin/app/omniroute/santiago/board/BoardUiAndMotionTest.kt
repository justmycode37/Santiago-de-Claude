package app.omniroute.santiago.board

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.journeys.KIcons
import app.omniroute.santiago.journeys.LineColors
import app.omniroute.santiago.journeys.badgeEdgeColor
import app.omniroute.santiago.journeys.showChainModeIcon
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.ui.LocalReducedMotion
import kante.v1.Departure
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.Place
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class BoardUiAndMotionTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val departureSec = 1_800_000_000L
    private val icLine =
        Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("8").setOperator("SBB").build()

    private fun show(
        dark: Boolean = false,
        reducedMotion: Boolean = true,
        content: @Composable () -> Unit,
    ) {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides reducedMotion,
            ) {
                MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme()) {
                    Column { content() }
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun boardPaletteMatchesWebLightAndDarkTokens() {
        val customLightSurface = Color(0xFFFAFAFA)
        val light = boardPaletteFor(isDark = false, hostSurface = customLightSurface)
        assertFalse(light.isDark)
        assertEquals(customLightSurface, light.surface)
        assertEquals(Color(0xFF9E7B00), light.firstClassBand)
        assertEquals(Color(0xFFFFD34B), light.brand)
        assertEquals(Color(0xFF344D77), light.onBrand)
        assertEquals(Color(0xFFA8456B), light.alert)
        assertEquals(Color(0xFFA64826), light.warnTextOnTint)

        val customDarkSurface = Color(0xFF1C1C1E)
        val dark = boardPaletteFor(isDark = true, hostSurface = customDarkSurface)
        assertTrue(dark.isDark)
        assertEquals(customDarkSurface, dark.surface)
        assertEquals(Color(0xFFE8B600), dark.firstClassBand)
        assertEquals(Color(0xFFE28CAD), dark.alert)
        assertEquals(Color(0xFFFF8E67), dark.warnTextOnTint)
    }

    @Test
    fun badgeEdgeContrastMatchesWebLineColorRules() {
        val whiteBus = LineColors(bg = "#FFFFFF", fg = "#14161A", line = "#14161A", dline = "#FFFFFF")
        assertEquals(Color(149, 150, 152), badgeEdgeColor(whiteBus, dark = false))
        assertNull(badgeEdgeColor(whiteBus, dark = true))

        val darkLine = LineColors(bg = "#181A1F", fg = "#FFFFFF", line = "#181A1F", dline = "#F2F3F5")
        assertNull(badgeEdgeColor(darkLine, dark = false))
        assertEquals(Color(128, 129, 132), badgeEdgeColor(darkLine, dark = true))

        val sbbRed = LineColors(bg = "#EB0000", fg = "#FFFFFF", line = "#EB0000", dline = "#EB0000")
        assertNull(badgeEdgeColor(sbbRed, dark = false))
        assertNull(badgeEdgeColor(sbbRed, dark = true))

        assertFalse(showChainModeIcon(icLine, "IC 8"))
        val tram9 = Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").build()
        assertTrue(showChainModeIcon(tram9, "9"))
    }

    @Test
    fun boardIconsProvideAllWebVectorGlyphs() {
        val icons =
            listOf(
                BoardIcons.Directions,
                BoardIcons.Widget,
                BoardIcons.Cube,
                BoardIcons.Alert,
                BoardIcons.Refresh,
                BoardIcons.Close,
                BoardIcons.Check,
                BoardIcons.Right,
                BoardIcons.Clock,
                BoardIcons.Info,
                BoardIcons.Bookmark,
                BoardIcons.BookmarkFilled,
                BoardIcons.OriginRing,
                BoardIcons.forMode(Mode.MODE_RAIL),
                BoardIcons.forMode(Mode.MODE_TRAM),
                BoardIcons.forMode(Mode.MODE_BUS),
                BoardIcons.forMode(Mode.MODE_BOAT),
                BoardIcons.forMode(Mode.MODE_CABLEWAY),
                BoardIcons.Follow,
                BoardIcons.Offline,
            )
        assertEquals(20, icons.distinct().size)
        assertTrue(icons.all { it.viewportWidth == 24f && it.viewportHeight == 24f && it.root.size > 0 })
        for (set in listOf(BoardIcons, KIcons)) {
            assertEquals(set.Rail, set.forMode(Mode.MODE_RACK))
            assertEquals(set.Tram, set.forMode(Mode.MODE_METRO))
            assertEquals(set.Cable, set.forMode(Mode.MODE_LIFT))
            assertEquals(set.Cable, set.forMode(Mode.MODE_FUNICULAR))
            assertEquals(set.Bus, set.forMode(null))
        }
    }

    @Test
    fun trainFormationCardRendersCoachesFiltersAndSingleNodeCoachSemantics() {
        var pickedClass = 2
        var wheelchairToggled = 0
        val coaches =
            listOf(
                TrainCoach(
                    pos = 1,
                    number = 11,
                    id = "c1",
                    sectors = listOf("A"),
                    travelClass = 1,
                    kind = CoachKind.COACH,
                    lengthM = 26.5f,
                    closed = false,
                    declassed = false,
                    wheelchair = false,
                    bike = false,
                    stroller = false,
                    family = false,
                    business = true,
                    lowFloor = false,
                    goesTo = null,
                    reaches = true,
                ),
                TrainCoach(
                    pos = 2,
                    number = 12,
                    id = "c2",
                    sectors = listOf("B", "C"),
                    travelClass = 2,
                    kind = CoachKind.COACH,
                    lengthM = 26.5f,
                    closed = false,
                    declassed = false,
                    wheelchair = true,
                    bike = false,
                    stroller = false,
                    family = false,
                    business = false,
                    lowFloor = true,
                    goesTo = null,
                    reaches = true,
                ),
            )
        val crowd =
            Occupancy.newBuilder()
                .setFirst(OccupancyLevel.OCCUPANCY_LEVEL_LOW)
                .setSecond(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM)
                .build()

        show(dark = false) {
            TrainFormationCard(
                formationState = FormationLoadState.Loaded(Formation.getDefaultInstance()),
                stopView =
                    StopFormationView(
                        coaches = coaches,
                        unplacedCoaches = null,
                        sectors = listOf("A", "B", "C"),
                        missing = null,
                    ),
                selectedStopName = "Bern",
                selectableStops = emptyList(),
                selectedStopSeq = 1,
                onSelectStop = {},
                occupancy = crowd,
                selectedClass = 2,
                wheelchairRequired = false,
                onSelectClass = { pickedClass = it },
                onToggleWheelchair = { wheelchairToggled++ },
                onRetry = {},
            )
        }

        ui.onNodeWithContentDescription("Coach 11, Class 1, Sector A, Business").assertExists()
        ui.onNodeWithContentDescription("Coach 12, Class 2, Sector B, C, Wheelchair accessible").assertExists()
        ui.onNodeWithContentDescription("Expected crowding: 1st low, 2nd moderate").assertExists()

        ui.onNodeWithText("2nd").assertIsSelected()
        ui.onNodeWithText("1st").assertIsNotSelected()
        ui.onNodeWithText("1st").performClick()
        ui.onNodeWithText("Wheelchair accessible").performClick()
        ui.runOnIdle {
            assertEquals(1, pickedClass)
            assertEquals(1, wheelchairToggled)
        }
    }

    /** German has "Erwartete Auslastung", "1. Klasse mittel", "2. Klasse mittel": the last word was cut off. */
    @Test
    fun crowdingThatDoesNotFitOnOneLineWraps() {
        val crowd =
            Occupancy.newBuilder()
                .setFirst(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM)
                .setSecond(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM)
                .build()
        show {
            Box(Modifier.testTag("wide")) { OccupancyMeter(crowd) }
            Box(Modifier.width(240.dp).testTag("card")) { CrowdingForecast(crowd) }
            Box(Modifier.width(110.dp).testTag("narrow")) { OccupancyMeter(crowd) }
        }
        fun bounds(tag: String) = ui.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot
        val meter =
            ui.onAllNodesWithContentDescription("Expected crowding: 1st moderate, 2nd moderate")[1]
                .fetchSemanticsNode()
                .boundsInRoot
        assertEquals("as wide as it needs", bounds("wide").width, meter.width, 1f)
        assertTrue("below the heading", meter.top > bounds("card").top)
        assertTrue("one class below the other", bounds("narrow").height > 1.8f * bounds("wide").height)
    }

    @Test
    fun trainFormationCardHandlesLoadingFailedCompactCrowdRetryAndQuietEmptyStates() {
        var formationRetries = 0
        var crowdRetries = 0
        show(dark = true) {
            TrainFormationCard(
                formationState = FormationLoadState.Loading(),
                stopView = StopFormationView(null, null, emptyList(), null),
                selectedStopName = null,
                selectableStops = emptyList(),
                selectedStopSeq = null,
                onSelectStop = {},
                occupancy = null,
                selectedClass = 2,
                wheelchairRequired = false,
                onSelectClass = {},
                onToggleWheelchair = {},
                onRetry = {},
            )
            TrainFormationCard(
                formationState = FormationLoadState.Unavailable(FormationMissing.FAILED),
                stopView = StopFormationView(null, null, emptyList(), FormationMissing.FAILED),
                selectedStopName = null,
                selectableStops = emptyList(),
                selectedStopSeq = null,
                onSelectStop = {},
                occupancy = null,
                selectedClass = 2,
                wheelchairRequired = false,
                onSelectClass = {},
                onToggleWheelchair = {},
                onRetry = { formationRetries++ },
            )
            TrainFormationCard(
                formationState = FormationLoadState.Unavailable(FormationMissing.NONE),
                stopView = StopFormationView(null, null, emptyList(), FormationMissing.NONE),
                selectedStopName = null,
                selectableStops = emptyList(),
                selectedStopSeq = null,
                onSelectStop = {},
                occupancy = null,
                selectedClass = 2,
                wheelchairRequired = false,
                onSelectClass = {},
                onToggleWheelchair = {},
                onRetry = {},
                compact = true,
                crowdFailed = true,
                onRetryCrowd = { crowdRetries++ },
            )
            TrainFormationCard(
                formationState = FormationLoadState.Unavailable(FormationMissing.OPERATOR),
                stopView = StopFormationView(null, null, emptyList(), FormationMissing.OPERATOR),
                selectedStopName = null,
                selectableStops = emptyList(),
                selectedStopSeq = null,
                onSelectStop = {},
                occupancy = null,
                selectedClass = 2,
                wheelchairRequired = false,
                onSelectClass = {},
                onToggleWheelchair = {},
                onRetry = {},
            )
        }

        ui.onNodeWithText("Loading coach order…").assertExists()
        ui.onNodeWithText("Coach order couldn’t be loaded").assertExists()
        ui.onNodeWithText("Crowding couldn’t be loaded").assertExists()
        ui.onNodeWithText("No coach order or crowding forecast is published for this train").assertExists()

        val retryButtons = ui.onAllNodesWithText("Try again")
        retryButtons.assertCountEquals(2)
        retryButtons[0].performClick()
        retryButtons[1].performClick()
        ui.runOnIdle {
            assertEquals(1, formationRetries)
            assertEquals(1, crowdRetries)
        }
    }

    @Test
    fun darkThemeAndReducedMotionPreserveBoardAndTripRowSemanticsAndControls() {
        var rowTapped = 0
        var rowFollowed = 0
        var stopTapped = 0
        var pillClicked = 0
        var filterClicked = 0

        val boardRow =
            BoardRow(
                key = "ic8#1",
                tripId = "ic8",
                serviceDate = "2026-12-16",
                seq = 1,
                line = icLine,
                lineLabel = "IC 8",
                trainNumber = "8",
                headsign = "Romanshorn",
                towards = null,
                depSec = departureSec,
                aimedDepSec = departureSec,
                lateMin = 0,
                live = true,
                cancelled = false,
                headwayS = null,
                quayId = "q7",
                quay = null,
                platformLabel = "7",
                plannedLabel = null,
                platformChanged = false,
                platformKey = "7",
                plannedPlatformKey = "",
                nounKey = "Platform",
                sectors = "A-D",
                access = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
            )
        val stopItem =
            TripStopItem(
                call = StopCall.getDefaultInstance(),
                index = 0,
                totalCount = 2,
                seq = 1,
                stationName = "Bern",
                quay = Quay.newBuilder().setLabel("7").build(),
                uic = "8507000",
                arrSec = null,
                depSec = departureSec,
                aimedArrSec = null,
                aimedDepSec = departureSec,
                arrDelayMin = 0,
                depDelayMin = 0,
                platformLabel = "7",
                plannedLabel = null,
                platformChanged = false,
                sectors = "A-D",
                nounKey = "Platform",
                access = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
                skipped = false,
                onRequest = false,
                live = true,
                occupancy = null,
                isOrigin = true,
                isDestination = false,
                isPassed = true,
                isCurrent = false,
                isNext = false,
                vehicleBetweenAfter = true,
                vehicleBetweenFrac = 0.6f,
                hasFormationAtStop = true,
            )

        show(dark = true, reducedMotion = true) {
            BoardActionPill(
                label = "Directions",
                onClick = { pillClicked++ },
                style = BoardPillStyle.PRIMARY,
                icon = BoardIcons.Directions,
            )
            BoardFilterPill(
                label = "Platform 7",
                selected = true,
                onClick = { filterClicked++ },
            )
            DepartureRowItem(
                row = boardRow,
                nowSec = departureSec - 300L,
                showPlatform = true,
                onFollow = { rowFollowed++ },
                onClick = { rowTapped++ },
            )
            TripStopRow(
                item = stopItem,
                lineColor = boardLineStrokeColor(icLine, "Romanshorn", isDark = true),
                isSelectedForFormation = true,
                onClick = { stopTapped++ },
            )
        }

        val time = formatSwissTime(departureSec)
        val depDesc = "IC 8 Romanshorn, $time, Live times, Platform 7, Sectors A-D, Step-free boarding"
        val depNode = ui.onNodeWithContentDescription(depDesc)
        assertNull(depNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text))
        assertTrue(SemanticsActions.OnLongClick in depNode.fetchSemanticsNode().config)
        depNode.performClick()
        depNode.performSemanticsAction(SemanticsActions.OnLongClick)
        ui.onNodeWithTag("board-follow-ic8#1").performClick()

        val stopDesc = "Bern, $time, Platform 7, Sectors A-D, Step-free boarding"
        val stopNode = ui.onNodeWithContentDescription(stopDesc)
        assertNull(stopNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text))
        stopNode.performClick()

        ui.onNodeWithText("Directions").performClick()
        ui.onNodeWithText("Platform 7").assertIsSelected()
        ui.onNodeWithText("Platform 7").performClick()

        ui.runOnIdle {
            assertEquals(1, rowTapped)
            assertEquals(2, rowFollowed)
            assertEquals(1, stopTapped)
            assertEquals(1, pillClicked)
            assertEquals(1, filterClicked)
        }
    }

    @Test
    fun boardSheetInlinePaginationRetryKeepsBoardHealthyAndPreservesFollowAndTripTargets() {
        val nowSec = EngineClock.nowMs() / 1000L
        val station = Place.newBuilder().setId("st:Parentch:1:sloid:7000").setName("Bern").build()
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").setAccess(QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE).build()
        val q1 = Quay.newBuilder().setId("q1").setLabel("1").setAccess(QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE).build()

        // 2 rows on Platform 7 + 98 rows on Platform 1 -> 100 rows (>= BOARD_SERVER_LIMIT / 2) so server pagination
        // is immediately active when filtered to Platform 7 without needing to scroll 100 rows.
        val depA = (nowSec + 180L).toInt()
        val depB = (nowSec + 900L).toInt()
        val depLater = (nowSec + 7200L).toInt()
        val initialDeps = buildList {
            add(
                Departure.newBuilder()
                    .setTripId("ic8-a")
                    .setServiceDate("2026-12-21")
                    .setSeq(3)
                    .setDep(depA)
                    .setAimedDep(depA)
                    .setLive(true)
                    .setQuayId("q7")
                    .setHeadsign("Romanshorn")
                    .setLine(icLine)
                    .build(),
            )
            add(
                Departure.newBuilder()
                    .setTripId("ic8-b")
                    .setServiceDate("2026-12-21")
                    .setSeq(4)
                    .setDep(depB)
                    .setAimedDep(depB)
                    .setLive(true)
                    .setQuayId("q7")
                    .setHeadsign("Zürich HB")
                    .setLine(icLine)
                    .build(),
            )
            repeat(98) { idx ->
                val depOther = (nowSec + 1000L + idx * 60L).toInt()
                add(
                    Departure.newBuilder()
                        .setTripId("other-$idx")
                        .setServiceDate("2026-12-21")
                        .setSeq(1)
                        .setDep(depOther)
                        .setAimedDep(depOther)
                        .setLive(true)
                        .setQuayId("q1")
                        .setHeadsign("Thun")
                        .setLine(icLine)
                        .build(),
                )
            }
        }

        var failLater = true
        val fakeSource =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    if (request.hasTime()) {
                        if (failLater) throw KanteException(14, "UNAVAILABLE")
                        return DeparturesResponse.newBuilder()
                            .setRealtime(true)
                            .addQuays(q7)
                            .addQuays(q1)
                            .addDepartures(
                                Departure.newBuilder()
                                    .setTripId("ic8-later")
                                    .setServiceDate("2026-12-21")
                                    .setSeq(5)
                                    .setDep(depLater)
                                    .setAimedDep(depLater)
                                    .setLive(true)
                                    .setQuayId("q7")
                                    .setHeadsign("Brig")
                                    .setLine(icLine)
                                    .build(),
                            )
                            .build()
                    }
                    return DeparturesResponse.newBuilder()
                        .setStation(station)
                        .setRealtime(true)
                        .addQuays(q7)
                        .addQuays(q1)
                        .addAllDepartures(initialDeps)
                        .build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        var openedTrip: Pair<String, String>? = null
        val followedTrips = mutableListOf<String>()

        show(dark = false, reducedMotion = true) {
            internalBoardSheet(
                dataSource = fakeSource,
                station = station,
                initialPlatform = "7",
                cache = BoardCache(),
                onClose = {},
                onTrip = { req -> openedTrip = req.id to "" },
                onTripAt = { req, quayId -> openedTrip = req.id to quayId },
                onDirections = {},
                onStation = {},
                onWidget = {},
                onFollowVehicle = { tripId, _, _, _, _ -> followedTrips += tripId },
            )
        }

        // Grouping splits imminent (3 min -> Leaves now) and upcoming (15 min -> Later, or Tomorrow just before
        // midnight)
        fun day(sec: Int) = java.time.Instant.ofEpochSecond(sec.toLong()).atZone(java.time.ZoneId.of("Europe/Zurich"))
        val isToday = day(depB).toLocalDate() == day(nowSec.toInt()).toLocalDate()
        ui.onNodeWithText("Leaves now").assertIsDisplayed()
        ui.onNodeWithText(if (isToday) "Later" else "Tomorrow").assertIsDisplayed()

        // Tap "Later departures" -> server fails -> top stale banner does NOT appear; inline retry DOES appear
        ui.onNodeWithTag("board-later-btn").performClick()
        ui.waitForIdle()
        ui.onAllNodesWithTag("board-stale-banner").assertCountEquals(0)
        ui.onNodeWithTag("board-later-error").assertIsDisplayed()
        ui.onNodeWithTag("board-later-retry").assertIsDisplayed()

        // Tap inline "Try again" -> loads later departure and clears inline error
        failLater = false
        ui.onNodeWithTag("board-later-retry").performClick()
        ui.waitForIdle()
        ui.onAllNodesWithTag("board-later-error").assertCountEquals(0)
        val laterTime = formatSwissTime(depLater.toLong())
        ui.onNodeWithContentDescription(
                "IC 8 Brig, $laterTime, Live times, Platform 7, Not wheelchair accessible",
            )
            .assertIsDisplayed()

        // Visible Follow button triggers follow; row tap opens trip at quayId; row long-press also triggers follow
        ui.onNodeWithTag("board-follow-ic8-a|2026-12-21|3").performClick()
        val firstRowTime = formatSwissTime(depA.toLong())
        val firstRowDesc = "IC 8 Romanshorn, $firstRowTime, Live times, Platform 7, Not wheelchair accessible"
        val firstRowNode = ui.onNodeWithContentDescription(firstRowDesc)
        firstRowNode.performClick()
        firstRowNode.performSemanticsAction(SemanticsActions.OnLongClick)

        // Step-free filter with zero autonomous departures shows specific empty message + "Show all" recovery
        ui.onNodeWithText("Step-free boarding").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("No step-free departures in the next hours.").assertIsDisplayed()
        ui.onNodeWithText("Show all").performClick()
        ui.waitForIdle()
        ui.onNodeWithContentDescription(firstRowDesc).assertIsDisplayed()

        ui.runOnIdle {
            assertEquals("ic8-a" to "q7", openedTrip)
            assertEquals(listOf("ic8-a", "ic8-a"), followedTrips)
        }
    }

    @Test
    fun rtlAnd13xFontScaleOn360dpPreserve48dpTouchTargets() {
        val boardRow =
            BoardRow(
                key = "rtl#1",
                tripId = "rtl",
                serviceDate = "2026-12-21",
                seq = 1,
                line = icLine,
                lineLabel = "IC 8",
                trainNumber = "8",
                headsign = "Zürich Flughafen",
                towards = "Bern",
                depSec = departureSec,
                aimedDepSec = departureSec - 360L,
                lateMin = 6,
                live = true,
                cancelled = false,
                headwayS = null,
                quayId = "q7",
                quay = null,
                platformLabel = "12",
                plannedLabel = "7",
                platformChanged = true,
                platformKey = "12",
                plannedPlatformKey = "7",
                nounKey = "Platform",
                sectors = "A-D",
                access = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
            )

        val longExtraRow =
            boardRow.copy(
                key = "ltr#1",
                tripId = "ltr",
                headsign = "Rapperswil SG, Bahnhof",
                towards = "Zürich Stadelhofen",
                aimedDepSec = null,
                lateMin = 0,
                isExtra = true,
            )

        var rowTapped = 0
        var rowFollowed = 0
        var rtlMetrics: DepartureRowLayoutMetrics? = null
        var ltrMetrics: DepartureRowLayoutMetrics? = null

        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides true,
                LocalLayoutDirection provides LayoutDirection.Rtl,
                LocalDensity provides Density(baseDensity.density, fontScale = 1.3f),
            ) {
                MaterialTheme(colorScheme = darkColorScheme()) {
                    Column {
                        CompactSheetHeader(
                            title = "Zürich HB",
                            subtitle = "Live times",
                            leading = {},
                            isRefreshing = false,
                            onRefresh = {},
                            onClose = {},
                        )
                        BoardActionPill(
                            label = "Directions",
                            onClick = {},
                            style = BoardPillStyle.PRIMARY,
                        )
                        BoardFilterPill(
                            label = "Step-free boarding",
                            selected = false,
                            onClick = {},
                        )
                        DepartureRowItem(
                            row = boardRow,
                            nowSec = departureSec - 180L,
                            showPlatform = true,
                            onFollow = { rowFollowed++ },
                            onClick = { rowTapped++ },
                            onLayoutMetrics = { rtlMetrics = it },
                        )
                        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                            DepartureRowItem(
                                row = longExtraRow,
                                nowSec = departureSec - 180L,
                                showPlatform = true,
                                onFollow = { rowFollowed++ },
                                onClick = { rowTapped++ },
                                onLayoutMetrics = { ltrMetrics = it },
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val controls =
            listOf(
                ui.onNodeWithContentDescription("Refresh"),
                ui.onNodeWithContentDescription("Close"),
                ui.onNodeWithText("Directions"),
                ui.onNodeWithText("Step-free boarding"),
                ui.onNodeWithTag("board-follow-rtl#1"),
                ui.onNodeWithTag("board-follow-ltr#1"),
            )
        for (control in controls) {
            val bounds = control.fetchSemanticsNode().boundsInRoot
            assertTrue("Expected >= 48dp width, got ${bounds.width}", bounds.width >= 47.5f)
            assertTrue("Expected >= 48dp height, got ${bounds.height}", bounds.height >= 47.5f)
        }

        // Adaptive two-tier layout gives destinations uncrushed width on 360dp @ 1.3x in both RTL and LTR
        val rtl = rtlMetrics
        assertNotNull(rtl)
        assertTrue(rtl!!.compact)
        val rtlFollowBounds = ui.onNodeWithTag("board-follow-rtl#1").fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected uncrushed RTL destination width >= 160dp, got ${rtl.headsignBounds.width}",
            rtl.headsignBounds.width >= 160f,
        )
        assertNotNull(rtl.platformBounds)
        assertTrue(
            "Expected platform tier below destination (${rtl.platformBounds!!.top} vs ${rtl.headsignBounds.bottom})",
            rtl.platformBounds!!.top >= rtl.headsignBounds.bottom - 1f,
        )
        assertTrue(
            "Expected RTL headsign clear of Follow button (${rtl.headsignBounds.left} vs ${rtlFollowBounds.right})",
            rtl.headsignBounds.left >= rtlFollowBounds.right - 0.5f,
        )

        val ltr = ltrMetrics
        assertNotNull(ltr)
        assertTrue(ltr!!.compact)
        val ltrFollowBounds = ui.onNodeWithTag("board-follow-ltr#1").fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected uncrushed LTR destination width >= 160dp, got ${ltr.headsignBounds.width}",
            ltr.headsignBounds.width >= 160f,
        )
        assertTrue(
            "Expected LTR headsign clear of Follow button (${ltr.headsignBounds.right} vs ${ltrFollowBounds.left})",
            ltr.headsignBounds.right <= ltrFollowBounds.left + 0.5f,
        )

        val expectedTime = formatSwissTime(departureSec)
        val rowDesc =
            "IC 8 Zürich Flughafen, via Bern, $expectedTime, +6 min, Live times, Platform 12, Sectors A-D, not 7, Step-free boarding"
        val rowNode = ui.onNodeWithContentDescription(rowDesc)
        rowNode.performClick()
        rowNode.performSemanticsAction(SemanticsActions.OnLongClick)
        ui.onNodeWithTag("board-follow-rtl#1").performClick()
        ui.runOnIdle {
            assertEquals(1, rowTapped)
            assertEquals(2, rowFollowed)
        }
    }

    @Test
    fun tripSheetSwitchCancelsStaleTripAndGuardsOnLoadedCallback() {
        val reqA = TripRequest.newBuilder().setId("trip-a").setDate("2026-12-21").build()
        val reqB = TripRequest.newBuilder().setId("trip-b").setDate("2026-12-21").build()
        val tripA =
            Trip.newBuilder()
                .setTripId("trip-a")
                .setServiceDate("2026-12-21")
                .setHeadsign("Genève")
                .setLine(icLine)
                .build()
        val tripB =
            Trip.newBuilder()
                .setTripId("trip-b")
                .setServiceDate("2026-12-21")
                .setHeadsign("Lugano")
                .setLine(icLine)
                .build()

        val tripAGate = CompletableDeferred<Unit>()
        var tripACancelled = false
        val fakeSource =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                    DeparturesResponse.getDefaultInstance()

                override suspend fun getTrip(request: TripRequest): Trip {
                    if (request.id == "trip-a") {
                        try {
                            tripAGate.await()
                        } catch (ce: CancellationException) {
                            tripACancelled = true
                            throw ce
                        }
                        return tripA
                    }
                    return tripB
                }

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        var activeRequest by mutableStateOf(reqA)
        val loadedIds = mutableListOf<String>()

        show(dark = false, reducedMotion = true) {
            internalTripSheet(
                dataSource = fakeSource,
                publicSource = null,
                request = activeRequest,
                onClose = {},
                onStation = {},
                onRide = {},
                onLoaded = { loadedIds += it.tripId },
            )
        }

        ui.onNodeWithContentDescription("Loading trip…").assertExists()

        // Switch to Trip B before Trip A finishes: Trip A cancels and never overwrites B
        ui.runOnUiThread { activeRequest = reqB }
        ui.waitForIdle()
        ui.onNodeWithText("Lugano").assertIsDisplayed()

        tripAGate.complete(Unit)
        ui.waitForIdle()

        ui.onNodeWithText("Lugano").assertIsDisplayed()
        ui.onAllNodesWithText("Genève").assertCountEquals(0)
        ui.runOnIdle {
            assertTrue("Expected in-flight Trip A load to cancel on switch", tripACancelled)
            assertEquals(listOf("trip-b"), loadedIds)
        }
    }

    /** A board in a sheet at half height, whose clock and answers the test sets. */
    private inner class ShortBoard(vararg minutesAway: Long) {
        val startSec = departureSec
        var nowMs = startSec * 1_000L
        private val station = Place.newBuilder().setId("st:short-board").setName("Bern").build()
        var departures = minutesAway.map { departure("trip-$it", startSec + it * 60L) }

        private val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                    DeparturesResponse.newBuilder()
                        .setStation(station)
                        .setRealtime(true)
                        .addQuays(Quay.newBuilder().setId("q7").setLabel("7"))
                        .addAllDepartures(departures)
                        .build()

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        fun departure(trip: String, depSec: Long): Departure =
            Departure.newBuilder()
                .setTripId(trip)
                .setServiceDate("2027-01-15")
                .setSeq(1)
                .setDep(depSec.toInt())
                .setAimedDep(depSec.toInt())
                .setLive(true)
                .setQuayId("q7")
                .setHeadsign("To $trip")
                .setLine(icLine)
                .build()

        fun open() =
            show(reducedMotion = true) {
                Box(Modifier.height(330.dp)) {
                    internalBoardSheet(
                        dataSource = source,
                        station = station,
                        cache = BoardCache(),
                        networkOnline = MutableStateFlow(true),
                        clockMs = { nowMs },
                        onClose = {},
                        onTrip = {},
                        onDirections = {},
                        onStation = {},
                        onWidget = {},
                        onFollowVehicle = { _, _, _, _, _ -> },
                    )
                }
            }

        /** The clock goes on, and with it the page's timers. */
        fun pass(seconds: Long) {
            repeat(seconds.toInt()) {
                nowMs += 1_000L
                ui.mainClock.advanceTimeBy(1_000L)
            }
            ui.waitForIdle()
        }

        fun followButton(trip: String) =
            ui.onNode(
                hasContentDescription("To $trip", substring = true) and
                    SemanticsMatcher("follow button") {
                        it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("board-follow-") == true
                    },
            )

        fun assertWholeFollowButton(trip: String) {
            val node = followButton(trip).assertIsDisplayed().fetchSemanticsNode()
            val shown = node.boundsInRoot
            assertEquals("$trip is cut off: $shown", node.size.height.toFloat(), shown.height, 0.5f)
        }
    }

    /**
     * At five minutes the first departure gets a heading of its own, "Leaves now", above the heading that was first
     * until then. The list kept that one at its top and so hid the row that leaves next.
     */
    @Test
    fun boardAtItsTopStaysThereWhenTheFirstDepartureComesUnderFiveMinutes() {
        val board = ShortBoard(5, 8, 11, 14, 17, 20)
        board.open()
        ui.onAllNodesWithText("Leaves now").assertCountEquals(0)
        board.assertWholeFollowButton("trip-5")

        board.pass(2)

        ui.onNodeWithText("Leaves now").assertIsDisplayed()
        board.assertWholeFollowButton("trip-5")
    }

    @Test
    fun boardAtItsTopShowsANoticeThatComesWithARefresh() {
        val board = ShortBoard(9, 12, 15, 18, 21, 24)
        board.open()

        board.departures =
            board.departures.toMutableList().also { it[1] = it[1].toBuilder().setCancelled(true).build() }
        ui.onNodeWithContentDescription("Refresh").performClick()
        ui.waitForIdle()

        ui.onNodeWithText("Cancelled (1)").assertIsDisplayed()
        board.assertWholeFollowButton("trip-9")
    }

    @Test
    fun boardScrolledDownKeepsItsPlaceWhenAHeadingComes() {
        val board = ShortBoard(5, 8, 11, 14, 17, 20, 23, 26)
        board.open()
        ui.onNode(hasScrollToNodeAction() and hasAnyDescendant(hasContentDescription("To trip-", substring = true)))
            .performScrollToNode(hasContentDescription("To trip-17", substring = true))
        fun top() = board.followButton("trip-17").fetchSemanticsNode().boundsInRoot.top
        val before = top()

        board.pass(2)

        assertEquals(before, top(), 0.5f)
    }

    @Test
    fun boardSheetOfflineReconnectPreservesFreshRowsAndTruthfulErrors() {
        val nowSec = EngineClock.nowMs() / 1000L
        val depSec = (nowSec + 600L).toInt()
        val station = Place.newBuilder().setId("st:offline-test").setName("Bern").build()
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
        val online = MutableStateFlow(false)
        var shouldFail = true

        val fakeSource =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    if (shouldFail) throw KanteException(14, "UNAVAILABLE")
                    return DeparturesResponse.newBuilder()
                        .setStation(station)
                        .setRealtime(true)
                        .addQuays(q7)
                        .addDepartures(
                            Departure.newBuilder()
                                .setTripId("ic8-live")
                                .setServiceDate("2026-12-21")
                                .setSeq(1)
                                .setDep(depSec)
                                .setAimedDep(depSec)
                                .setLive(true)
                                .setQuayId("q7")
                                .setHeadsign("Zürich HB")
                                .setLine(icLine)
                                .build(),
                        )
                        .build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        show(dark = false, reducedMotion = true) {
            internalBoardSheet(
                dataSource = fakeSource,
                station = station,
                cache = BoardCache(),
                networkOnline = online,
                onClose = {},
                onTrip = {},
                onDirections = {},
                onStation = {},
                onWidget = {},
            )
        }

        // Starts offline -> truthful offline error and guidance
        ui.onNodeWithText("No connection").assertIsDisplayed()
        ui.onNodeWithText("Check your connection, then try again.").assertIsDisplayed()

        // Reconnect while backend still fails -> automatic retry clears stale offline state and shows server error
        online.value = true
        ui.waitForIdle()
        ui.onAllNodesWithText("No connection").assertCountEquals(0)
        ui.onAllNodesWithText("Check your connection, then try again.").assertCountEquals(0)
        ui.onNodeWithText("Departures could not be loaded.").assertIsDisplayed()

        // Backend recovers -> retry loads fresh departure row
        shouldFail = false
        ui.onNodeWithText("Try again").performClick()
        ui.waitForIdle()
        val depTime = formatSwissTime(depSec.toLong())
        val rowDesc = "IC 8 Zürich HB, $depTime, Live times, Platform 7"
        ui.onNodeWithContentDescription(rowDesc).assertIsDisplayed()
        ui.onNodeWithText("Live times").assertIsDisplayed()

        // Connection drops after fresh load -> keep fresh rows visible while header truthfully indicates offline
        online.value = false
        ui.waitForIdle()
        ui.onNodeWithContentDescription(rowDesc).assertIsDisplayed()
        ui.onNodeWithText("No connection").assertIsDisplayed()

        // Reconnect again -> clears offline subtitle without hiding rows
        online.value = true
        ui.waitForIdle()
        ui.onNodeWithContentDescription(rowDesc).assertIsDisplayed()
        ui.onNodeWithText("Live times").assertIsDisplayed()
    }

    @Test
    fun boardSheetHeadingNeverCallsVisibleLiveRowsTimetableOnly() {
        val nowSec = EngineClock.nowMs() / 1000L
        val station = Place.newBuilder().setId("st:heading-test").setName("Bern").build()
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
        val q1 = Quay.newBuilder().setId("q1").setLabel("1").build()
        var primaryRequests = 0

        fun dep(id: String, sec: Long, quay: String, headsign: String, live: Boolean) =
            Departure.newBuilder()
                .setTripId(id)
                .setServiceDate("2026-12-21")
                .setSeq(1)
                .setDep(sec.toInt())
                .setAimedDep(sec.toInt())
                .setLive(live)
                .setQuayId(quay)
                .setHeadsign(headsign)
                .setLine(icLine)
                .build()

        // The primary answer is timetable-only throughout; only the later page carries live data. One row on Platform 7
        // and 99 on Platform 1 keep server pagination available under the Platform 7 filter.
        val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    val response = DeparturesResponse.newBuilder().addQuays(q7).addQuays(q1)
                    if (request.hasTime()) {
                        return response
                            .setRealtime(true)
                            .addDepartures(dep("later", nowSec + 7200L, "q7", "Brig", live = true))
                            .build()
                    }
                    primaryRequests++
                    response
                        .setStation(station)
                        .setRealtime(false)
                        .addDepartures(dep("first", nowSec + 600L, "q7", "Romanshorn", live = false))
                    repeat(99) {
                        response.addDepartures(dep("other-$it", nowSec + 1000L + it * 60L, "q1", "Thun", false))
                    }
                    return response.build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        show {
            internalBoardSheet(
                dataSource = source,
                station = station,
                initialPlatform = "7",
                cache = BoardCache(),
                onClose = {},
                onTrip = {},
                onDirections = {},
                onStation = {},
                onWidget = {},
            )
        }

        val liveRow = "IC 8 Brig, ${formatSwissTime(nowSec + 7200L)}, Live times, Platform 7"
        ui.onNodeWithText("Platform 7 · Timetable only").assertIsDisplayed()

        // The later page brings live data back
        ui.onNodeWithTag("board-later-btn").performClick()
        ui.waitForIdle()
        ui.onNodeWithContentDescription(liveRow).assertIsDisplayed()
        ui.onNodeWithText("Platform 7 · Live times").assertIsDisplayed()

        // The next 30 s refresh is timetable-only again, but the kept page row still shows its live dot
        ui.mainClock.advanceTimeBy(BOARD_REFRESH_MS + 1_000L)
        ui.waitForIdle()
        ui.runOnIdle { assertEquals(2, primaryRequests) }
        ui.onNodeWithContentDescription(liveRow).assertIsDisplayed()
        ui.onNodeWithText("Platform 7 · Departures").assertIsDisplayed()
    }

    @Test
    fun boardSheetRefreshesImmediatelyOnReconnectAfterOfflinePollWasSkipped() {
        val baseNowMs = System.currentTimeMillis()
        var fakeNowMs = baseNowMs
        val baseSec = EngineClock.fromPhone(baseNowMs) / 1000L
        val station = Place.newBuilder().setId("st:reconnect-aged").setName("Bern").build()
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
        val online = MutableStateFlow(true)
        var requests = 0

        val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    requests++
                    return DeparturesResponse.newBuilder()
                        .setStation(station)
                        .setRealtime(true)
                        .addQuays(q7)
                        .addDepartures(
                            Departure.newBuilder()
                                .setTripId("ic8-aged")
                                .setServiceDate("2026-12-22")
                                .setSeq(1)
                                .setDep((baseSec + 600L).toInt())
                                .setAimedDep((baseSec + 600L).toInt())
                                .setLive(true)
                                .setQuayId("q7")
                                .setHeadsign("Zürich HB")
                                .setLine(icLine)
                                .build(),
                        )
                        .build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        show(dark = false, reducedMotion = true) {
            internalBoardSheet(
                dataSource = source,
                station = station,
                cache = BoardCache(),
                networkOnline = online,
                clockMs = { fakeNowMs },
                onClose = {},
                onTrip = {},
                onDirections = {},
                onStation = {},
                onWidget = {},
            )
        }

        ui.runOnIdle { assertEquals(1, requests) }

        // Enter a tunnel and stay offline past the 30 s refresh interval: resilient polling skips while offline.
        online.value = false
        ui.waitForIdle()
        fakeNowMs = baseNowMs + BOARD_REFRESH_MS + 1_000L
        ui.mainClock.advanceTimeBy(BOARD_REFRESH_MS + 1_000L)
        ui.waitForIdle()
        ui.runOnIdle { assertEquals(1, requests) }

        // Reconnect 4 s later while resilient polling is asleep for another ~26 s: must refresh immediately.
        fakeNowMs = baseNowMs + BOARD_REFRESH_MS + 5_000L
        online.value = true
        ui.waitForIdle()
        ui.runOnIdle {
            assertEquals("Expected immediate refresh on reconnect after skipped offline poll", 2, requests)
        }
    }

    @Test
    fun tripSheetRefreshesImmediatelyOnReconnectAfterOfflinePollWasSkipped() {
        val baseNowMs = System.currentTimeMillis()
        var fakeNowMs = baseNowMs
        val baseSec = EngineClock.fromPhone(baseNowMs) / 1000L
        val req = TripRequest.newBuilder().setId("trip-aged").setDate("2026-12-22").build()
        val trip =
            Trip.newBuilder()
                .setTripId("trip-aged")
                .setServiceDate("2026-12-22")
                .setHeadsign("Lugano")
                .setLine(icLine)
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setDep((baseSec - 120L).toInt())
                        .setQuay(Quay.newBuilder().setStationName("Bern").setLabel("7")),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setArr((baseSec + 600L).toInt())
                        .setQuay(Quay.newBuilder().setStationName("Thun").setLabel("3")),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(2)
                        .setDep((baseSec - 120L).toInt())
                        .setArr((baseSec + 600L).toInt())
                        .setT(baseSec.toInt())
                        .setFrac(0.2f),
                )
                .build()
        val online = MutableStateFlow(true)
        var requests = 0

        val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                    DeparturesResponse.getDefaultInstance()

                override suspend fun getTrip(request: TripRequest): Trip {
                    requests++
                    return trip
                }

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        show(dark = false, reducedMotion = true) {
            internalTripSheet(
                dataSource = source,
                publicSource = null,
                request = req,
                networkOnline = online,
                clockMs = { fakeNowMs },
                onClose = {},
                onStation = {},
                onRide = {},
                onLoaded = {},
            )
        }

        ui.runOnIdle { assertEquals(1, requests) }

        // Enter a tunnel and stay offline past the 30 s refresh interval: resilient polling skips while offline.
        online.value = false
        ui.waitForIdle()
        fakeNowMs = baseNowMs + TRIP_REFRESH_MS + 1_000L
        ui.mainClock.advanceTimeBy(TRIP_REFRESH_MS + 1_000L)
        ui.waitForIdle()
        ui.runOnIdle { assertEquals(1, requests) }

        // Reconnect while resilient polling is asleep for another ~26 s: must refresh immediately.
        fakeNowMs = baseNowMs + TRIP_REFRESH_MS + 5_000L
        online.value = true
        ui.waitForIdle()
        ui.runOnIdle {
            assertEquals("Expected immediate trip refresh on reconnect after skipped offline poll", 2, requests)
        }

        // Brief drops (< 30 s) and already-ended trips must not over-fetch on reconnect.
        assertFalse(
            shouldRefreshBoardOnReconnect(
                BoardUiState(isLoading = false, lastLoadedMs = baseNowMs),
                nowMs = baseNowMs + BOARD_REFRESH_MS - 1_000L,
            ),
        )
        val endedTrip =
            trip.toBuilder().setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_ENDED)).build()
        assertFalse(
            shouldRefreshTripOnReconnect(
                TripUiState(isLoading = false, trip = endedTrip, lastLoadedMs = baseNowMs),
                nowMs = baseNowMs + TRIP_REFRESH_MS + 10_000L,
                engineNowSec = baseSec + 40L,
            ),
        )
    }
}
