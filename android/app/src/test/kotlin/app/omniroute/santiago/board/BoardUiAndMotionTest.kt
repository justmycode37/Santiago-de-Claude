package app.omniroute.santiago.board

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import app.omniroute.santiago.journeys.LineColors
import app.omniroute.santiago.ui.LocalReducedMotion
import kante.v1.Formation
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.StopCall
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
    private val icLine = Line.newBuilder()
        .setMode(Mode.MODE_RAIL)
        .setCategory("IC")
        .setName("8")
        .setOperator("SBB")
        .build()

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
        assertNotNull(boardBadgeEdgeColor(whiteBus, isDark = false))
        assertNull(boardBadgeEdgeColor(whiteBus, isDark = true))

        val darkLine = LineColors(bg = "#181A1F", fg = "#FFFFFF", line = "#181A1F", dline = "#F2F3F5")
        assertNull(boardBadgeEdgeColor(darkLine, isDark = false))
        assertNotNull(boardBadgeEdgeColor(darkLine, isDark = true))

        val sbbRed = LineColors(bg = "#EB0000", fg = "#FFFFFF", line = "#EB0000", dline = "#EB0000")
        assertNull(boardBadgeEdgeColor(sbbRed, isDark = false))
        assertNull(boardBadgeEdgeColor(sbbRed, isDark = true))

        assertFalse(showBoardModeIcon(icLine, "IC 8"))
        val tram9 = Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").build()
        assertTrue(showBoardModeIcon(tram9, "9"))
    }

    @Test
    fun boardIconsProvideAllWebVectorGlyphs() {
        val icons = listOf(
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
            BoardIcons.forMode(null),
        )
        assertEquals(19, icons.size)
        assertTrue(icons.all { it.viewportWidth == 24f && it.viewportHeight == 24f })
    }

    @Test
    fun trainFormationCardRendersCoachesFiltersAndSingleNodeCoachSemantics() {
        var pickedClass = 2
        var wheelchairToggled = 0
        val coaches = listOf(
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
        val crowd = Occupancy.newBuilder()
            .setFirst(OccupancyLevel.OCCUPANCY_LEVEL_LOW)
            .setSecond(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM)
            .build()

        show(dark = false) {
            TrainFormationCard(
                formationState = FormationLoadState.Loaded(Formation.getDefaultInstance()),
                stopView = StopFormationView(coaches = coaches, unplacedCoaches = null, sectors = listOf("A", "B", "C"), missing = null),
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

        val boardRow = BoardRow(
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
        val stopItem = TripStopItem(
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

        val stopDesc = "Bern, $time, Platform 7, Sectors A-D, Step-free boarding"
        val stopNode = ui.onNodeWithContentDescription(stopDesc)
        assertNull(stopNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text))
        stopNode.performClick()

        ui.onNodeWithText("Directions").performClick()
        ui.onNodeWithText("Platform 7").assertIsSelected()
        ui.onNodeWithText("Platform 7").performClick()

        ui.runOnIdle {
            assertEquals(1, rowTapped)
            assertEquals(1, rowFollowed)
            assertEquals(1, stopTapped)
            assertEquals(1, pillClicked)
            assertEquals(1, filterClicked)
        }
    }
}
