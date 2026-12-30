package app.omniroute.santiago.board

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.StopCall
import org.junit.After
import org.junit.Assert.assertEquals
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

/**
 * The real departure row, stop row and their parts, as TalkBack sees them: one accessibility node per row, with one
 * clear description, still tappable (and long-pressable on a departure), and no second copy of the row's texts.
 * Offline; no map, no backend.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class BoardAccessibilityTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val departureSec = 1_800_000_000L
    private val arrivalSec = 1_800_000_000L - 300L
    private val ic = Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("1").setOperator("SBB").build()
    private val moderate =
        Occupancy.newBuilder()
            .setFirst(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM)
            .setSecond(OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM)
            .build()

    private fun show(content: @Composable () -> Unit) {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                MaterialTheme { Column { content() } }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun row(
        cancelled: Boolean = false,
        lateMin: Int = 1,
        live: Boolean = true,
        access: QuayAccess = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
        towards: String? = "Zürich HB",
    ) =
        BoardRow(
            key = "trip#1",
            tripId = "trip",
            serviceDate = "2026-12-16",
            seq = 1,
            line = ic,
            lineLabel = "IC 1",
            trainNumber = "1",
            headsign = "St. Gallen",
            towards = towards,
            depSec = departureSec,
            aimedDepSec = departureSec - 60L * lateMin,
            lateMin = lateMin,
            live = live,
            cancelled = cancelled,
            headwayS = null,
            quayId = "q7",
            quay = null,
            platformLabel = "7",
            plannedLabel = "8",
            platformChanged = true,
            platformKey = "7",
            plannedPlatformKey = "8",
            nounKey = "Platform",
            sectors = null,
            access = access,
        )

    private fun stop(skipped: Boolean = false, quay: Quay? = Quay.newBuilder().setLabel("7").build()) =
        TripStopItem(
            call = StopCall.getDefaultInstance(),
            index = 1,
            totalCount = 3,
            seq = 2,
            stationName = "Bern",
            quay = quay,
            uic = null,
            arrSec = arrivalSec,
            depSec = departureSec,
            aimedArrSec = arrivalSec - 60L,
            aimedDepSec = departureSec - 60L,
            arrDelayMin = 1,
            depDelayMin = 1,
            platformLabel = "7",
            plannedLabel = "8",
            platformChanged = true,
            sectors = null,
            nounKey = "Platform",
            access = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
            skipped = skipped,
            onRequest = false,
            live = true,
            occupancy = moderate,
            isOrigin = false,
            isDestination = false,
            isPassed = false,
            isCurrent = false,
            isNext = false,
            vehicleBetweenAfter = false,
            vehicleBetweenFrac = 0f,
            hasFormationAtStop = false,
        )

    private fun SemanticsNodeInteraction.descriptions(): List<String>? =
        fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription)

    private fun SemanticsNodeInteraction.hasNoMergedText(): Boolean =
        fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text) == null

    @Test
    fun departureExposesConsolidatedRowAndExplicitDiscoverableFollowButton() {
        var tapped = 0
        var followed = 0
        val time = formatSwissTime(departureSec)
        show {
            DepartureRowItem(
                row = row(),
                nowSec = departureSec - 600L,
                showPlatform = true,
                onFollow = { followed++ },
                onClick = { tapped++ },
            )
        }
        val clickable = ui.onAllNodes(hasClickAction())
        clickable.assertCountEquals(2)
        val expected =
            "IC 1 St. Gallen, via Zürich HB, $time, +1 min, Live times, Platform 7, not 8, Step-free boarding"
        val depNode = ui.onNodeWithContentDescription(expected)
        assertEquals(listOf(expected), depNode.descriptions())
        assertTrue(depNode.hasNoMergedText())
        // nothing of the row is a second copy of its inner labels
        ui.onAllNodesWithText("St. Gallen").assertCountEquals(0)
        ui.onAllNodesWithText("not 8").assertCountEquals(0)
        assertTrue(SemanticsActions.OnLongClick in depNode.fetchSemanticsNode().config)
        depNode.performClick()
        depNode.performSemanticsAction(SemanticsActions.OnLongClick)

        // Explicit 48dp Follow button for people who don't know long-press
        val followBtn = ui.onNodeWithContentDescription("Follow vehicle: IC 1 St. Gallen")
        assertTrue(followBtn.hasNoMergedText())
        val bounds = followBtn.fetchSemanticsNode().boundsInRoot
        assertTrue(bounds.width >= 47.5f && bounds.height >= 47.5f)
        followBtn.performClick()

        ui.runOnIdle {
            assertEquals(1, tapped)
            assertEquals(2, followed)
        }
    }

    @Test
    fun cancelledDepartureSaysSoAndDropsLiveAndDelay() {
        val time = formatSwissTime(departureSec)
        show {
            DepartureRowItem(
                row = row(cancelled = true, towards = null),
                nowSec = departureSec - 600L,
                showPlatform = true,
                onFollow = null,
                onClick = {},
            )
        }
        val node = ui.onAllNodes(hasClickAction())
        node.assertCountEquals(1)
        assertEquals(
            listOf("IC 1 St. Gallen, Cancelled, $time, Platform 7, not 8, Step-free boarding"),
            node[0].descriptions(),
        )
        assertTrue(SemanticsActions.OnLongClick !in node[0].fetchSemanticsNode().config)
    }

    @Test
    fun departureJustAboutToLeaveSaysLeavingNowInsteadOfAMovingCountdown() {
        show {
            DepartureRowItem(
                row = row(lateMin = 0, live = false, access = QuayAccess.QUAY_ACCESS_UNSPECIFIED, towards = null),
                nowSec = departureSec - 20L,
                showPlatform = true,
                onFollow = null,
                onClick = {},
            )
        }
        val expected = "IC 1 St. Gallen, ${formatSwissTime(departureSec)}, leaving now, Platform 7, not 8"
        assertEquals(listOf(expected), ui.onAllNodes(hasClickAction())[0].descriptions())
    }

    @Test
    fun tripStopIsOneNodeWithTimesPlatformAccessAndCrowding() {
        var tapped = 0
        val arr = formatSwissTime(arrivalSec)
        val dep = formatSwissTime(departureSec)
        show {
            TripStopRow(item = stop(), lineColor = Color.Red, isSelectedForFormation = false, onClick = { tapped++ })
        }
        val node = ui.onAllNodes(hasClickAction())
        node.assertCountEquals(1)
        assertEquals(
            listOf(
                "Bern, $arr – $dep, +1 min, Platform 7, not 8, Step-free boarding, Expected crowding: 1st moderate, 2nd moderate",
            ),
            node[0].descriptions(),
        )
        assertTrue(node[0].hasNoMergedText())
        ui.onAllNodesWithText("Bern").assertCountEquals(0)
        node[0].performClick()
        ui.runOnIdle { assertEquals(1, tapped) }
    }

    @Test
    fun skippedStopKeepsItsStatusAndDropsPlatformAndCrowding() {
        show {
            TripStopRow(
                item = stop(skipped = true),
                lineColor = Color.Red,
                isSelectedForFormation = false,
                onClick = {},
            )
        }
        val arr = formatSwissTime(arrivalSec)
        val dep = formatSwissTime(departureSec)
        assertEquals(listOf("Bern, Skipped, $arr – $dep"), ui.onAllNodes(hasClickAction())[0].descriptions())
    }

    @Test
    fun crowdingMeterAndPlatformChipAreDescribedOnceEach() {
        show {
            OccupancyMeter(occupancy = moderate.toBuilder().setSecond(OccupancyLevel.OCCUPANCY_LEVEL_LOW).build())
            PlatformChip(label = "7", plannedLabel = "8", nounKey = "Platform", sectors = "A-C")
        }
        val meter = ui.onNodeWithContentDescription("Expected crowding: 1st moderate, 2nd low")
        assertEquals(listOf("Expected crowding: 1st moderate, 2nd low"), meter.descriptions())
        assertTrue(meter.hasNoMergedText())
        val chip = ui.onNodeWithContentDescription("Platform 7, Sectors A-C, not 8")
        assertEquals(listOf("Platform 7, Sectors A-C, not 8"), chip.descriptions())
        assertTrue(chip.hasNoMergedText())
    }

    @Test
    fun wheelchairBadgeIsNotReadTwice() {
        show { WheelchairBadge(access = QuayAccess.QUAY_ACCESS_ASSISTED, compact = false) }
        val badge = ui.onNodeWithContentDescription("Boarding with staff help")
        assertEquals(listOf("Boarding with staff help"), badge.descriptions())
        assertTrue(badge.hasNoMergedText())
    }

    @Test
    fun sheetHeaderButtonsKeepTheirNamesWhileRefreshing() {
        var closed = 0
        show {
            CompactSheetHeader(
                title = "Bern",
                subtitle = null,
                leading = {},
                isRefreshing = true,
                onRefresh = {},
                onClose = { closed++ },
            )
        }
        ui.onNodeWithContentDescription("Refresh").assertIsNotEnabled()
        ui.onNodeWithContentDescription("Close").performClick()
        ui.runOnIdle { assertEquals(1, closed) }
    }

    @Test
    fun sheetHeaderRefreshIsLabelledAndClickableWhenIdle() {
        var refreshed = 0
        show {
            CompactSheetHeader(
                title = "Bern",
                subtitle = null,
                leading = {},
                isRefreshing = false,
                onRefresh = { refreshed++ },
                onClose = {},
            )
        }
        val refresh = ui.onNodeWithContentDescription("Refresh")
        assertEquals(listOf("Refresh"), refresh.descriptions())
        refresh.performClick()
        ui.runOnIdle { assertEquals(1, refreshed) }
    }

    @Test
    fun loadingStateIsOneAnnouncedMessage() {
        show { SheetLoadingState(message = "Loading departures…") }
        val node = ui.onNodeWithContentDescription("Loading departures…")
        assertEquals(listOf("Loading departures…"), node.descriptions())
        assertNull(node.fetchSemanticsNode().config.getOrNull(SemanticsProperties.ProgressBarRangeInfo))
    }

    @Test
    fun descriptionsAreLocalisedAndOmitWhatTheRowDoesNotHave() {
        val german =
            BoardWords(
                mapOf(
                    "Platform" to "Gleis",
                    "not" to "nicht",
                    "via" to "über",
                    "min" to "Min.",
                    "Cancelled" to "Fällt aus",
                    "Live times" to "Echtzeit",
                    "leaving now" to "fährt jetzt ab",
                    "Sectors" to "Sektoren",
                    "Step-free boarding" to "Stufenloser Einstieg",
                    "Expected crowding" to "Erwartete Auslastung",
                    "1st" to "1. Kl.",
                    "2nd" to "2. Kl.",
                    "moderate" to "mittel",
                    "low" to "gering",
                    "high" to "hoch",
                    "early" to "früher",
                    "Extra journey, not in the timetable" to "Zusatzfahrt, nicht im Fahrplan",
                ),
            )
        val time = formatSwissTime(departureSec)
        assertEquals(
            "IC 1 St. Gallen, über Zürich HB, $time, +1 Min., Echtzeit, Gleis 7, nicht 8, Stufenloser Einstieg",
            departureDescription(german, row(), time, leavingNow = false),
        )
        assertEquals(
            "IC 1 St. Gallen, $time, −2 Min. früher, Echtzeit, Zusatzfahrt, nicht im Fahrplan, Gleis 7, nicht 8, Stufenloser Einstieg",
            departureDescription(
                german,
                row(lateMin = 0, towards = null).copy(earlyMin = 2, isExtra = true),
                time,
                leavingNow = false,
            ),
        )
        assertEquals(
            "IC 1 St. Gallen, Fällt aus, $time, Gleis 7, nicht 8, Stufenloser Einstieg",
            departureDescription(german, row(cancelled = true, towards = "St. Gallen"), time, leavingNow = true),
        )
        assertEquals("1. Kl. mittel, 2. Kl. mittel", occupancyDescription(german, moderate, withLabel = false))
        assertNull(occupancyDescription(german, Occupancy.getDefaultInstance()))
        assertNull(platformDescription(german, "Platform", "", "8", null))
        assertEquals("Gleis 7", platformDescription(german, "Platform", "7", "7", null))
    }
}
