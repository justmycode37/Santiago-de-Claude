package app.omniroute.santiago.journeys

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.ChangeStop
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.OtherRide
import kante.v1.OtherWay
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JourneyUiParityTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun badgeEdgeColorAndChainModeIconMatchWebRules() {
        val white = colorsOf(0xFFFFFF)
        val black = colorsOf(0x000000)
        val yellow = colorsOf(0xFDC210)
        val sbbRed = colorsOf(0xEB0000)

        assertNotNull(badgeEdgeColor(white, dark = false))
        assertNull(badgeEdgeColor(white, dark = true))
        assertNull(badgeEdgeColor(black, dark = false))
        assertNotNull(badgeEdgeColor(black, dark = true))
        assertNull(badgeEdgeColor(yellow, dark = false))
        assertNull(badgeEdgeColor(yellow, dark = true))
        assertNull(badgeEdgeColor(sbbRed, dark = false))
        assertNull(badgeEdgeColor(sbbRed, dark = true))

        val ic = testLine(Mode.MODE_RAIL, "IC", "1", "SBB")
        val sBahn = testLine(Mode.MODE_RAIL, "S", "3", "SBB")
        val tram = testLine(Mode.MODE_TRAM, "T", "9", "BERNMOBIL")
        val bus = testLine(Mode.MODE_BUS, "B", "12", "BERNMOBIL")
        assertFalse(showChainModeIcon(ic, lineLabel(ic)))
        assertFalse(showChainModeIcon(sBahn, lineLabel(sBahn)))
        assertTrue(showChainModeIcon(tram, lineLabel(tram)))
        assertTrue(showChainModeIcon(bus, lineLabel(bus)))
    }

    @Test
    fun resultsTabsSelectionAndOnboardCardMatchMobileWeb() {
        val icLeg = ride("ic1", 300, 1200) {
            setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
            setHeadsign("Zürich HB")
            setFrom(testCall("Bern", 1, dep = 300).toBuilder().apply {
                setQuay(quay.toBuilder().setLabel("7"))
            })
            setTo(testCall("Zürich HB", 4, arr = 1200))
        }
        val first = trip("trip-pt", icLeg)
        val walkOnly = trip(
            "trip-walk",
            walk(300, 900, WalkKind.WALK_KIND_DIRECT) { setDistanceM(1100) },
        )
        val plan = offer(first, direct = walkOnly)
        var selectedJourney: Journey? = null
        var onboardClicked = false

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    JourneyResults(
                        plan = plan,
                        onSelect = { selectedJourney = it },
                        selected = first,
                        onOnboard = { onboardClicked = true },
                        onLessOutside = {},
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        ui.waitForIdle()

        // Selected PT tab, selected journey card and Already on board card are shown
        ui.onNodeWithContentDescription("Public transport, 15 min").assertIsSelected()
        ui.onAllNodes(isSelected()).assertCountEquals(2)
        ui.onNodeWithText("Already on board?").assertIsDisplayed().performClick()
        assertTrue(onboardClicked)

        // Switching to the On foot tab shows the walk-only card and selects it on tap
        ui.onNodeWithContentDescription("On foot, 15 min").assertIsDisplayed().performClick()
        ui.waitForIdle()
        ui.onNodeWithContentDescription("On foot, 15 min").assertIsSelected()
        ui.onNodeWithText("Walking directions").assertIsDisplayed().performClick()
        assertEquals("trip-walk", selectedJourney?.id)
    }

    @Test
    fun detailsHeaderPinnedFooterAndExpandableRowsWork() {
        val altRide = OtherWay.newBuilder()
            .setDep(T + 360)
            .setArr(T + 1260)
            .setRide(
                OtherRide.newBuilder()
                    .setLine(testLine(Mode.MODE_TRAM, "T", "10", "BERNMOBIL"))
                    .setHeadsign("Ostermundigen")
                    .setBoard(testCall("Bern", 1, dep = 360))
                    .setAlight(testCall("Zytglogge", 3, arr = 1260)),
            )
            .build()
        val accessWalk = walk(0, 240, WalkKind.WALK_KIND_ACCESS) {
            setDistanceM(280)
            addSteps(WalkStep.newBuilder().setText("Head east on Bahnhofplatz").setKind(WalkStepKind.WALK_STEP_KIND_WALK))
            addSteps(WalkStep.newBuilder().setText("Arrive at Bern").setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE))
        }
        val mainRide = ride("ic1", 300, 1500) {
            setLine(testLine(Mode.MODE_RAIL, "IC", "8", "SBB"))
            setHeadsign("Romanshorn")
            setFrom(testCall("Bern", 1, dep = 300).toBuilder().apply {
                setQuay(quay.toBuilder().setLabel("7").setSectors("A-D"))
            })
            addIntermediate(testCall("Olten", 2, dep = 900, arr = 840))
            setTo(testCall("Zürich HB", 4, arr = 1500))
            addOtherWays(altRide)
        }
        val journey = trip("detail-1", accessWalk, mainRide)
        var startClicked = false
        var savedClicked = false

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    JourneyDetails(
                        journey = journey,
                        onBack = {},
                        actions = JourneyActions(
                            onFollow = { startClicked = true },
                            onShare = {},
                            onSave = { savedClicked = true },
                            onTickets = {},
                        ),
                        from = "Waisenhausplatz",
                        to = "Zürich HB",
                        fare = { Text("CHF 25.50") },
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        ui.waitForIdle()

        // Pinned footer controls + fare slot
        ui.onNodeWithText("Start").assertIsDisplayed().performClick()
        assertTrue(startClicked)
        ui.onNodeWithContentDescription("Save journey").assertIsDisplayed().performClick()
        assertTrue(savedClicked)
        ui.onNodeWithContentDescription("Share journey").assertIsDisplayed()
        ui.onNodeWithContentDescription("Get a ticket for this journey on sbb.ch").assertIsDisplayed()
        ui.onNodeWithText("CHF 25.50").assertIsDisplayed()

        // Expand intermediate stops
        ui.onNodeWithText("Olten").assertDoesNotExist()
        ui.onAllNodesWithText("2 stops", substring = true).onFirst().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Olten").assertIsDisplayed()

        // Expand walking directions
        ui.onNodeWithText("Head east on Bahnhofplatz").assertDoesNotExist()
        ui.onNodeWithText("Walking directions (2)").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Head east on Bahnhofplatz").assertIsDisplayed()
        ui.onNodeWithText("Hide directions").assertIsDisplayed()

        // Expand other ways
        ui.onNodeWithText("Each gets you there about as soon").assertDoesNotExist()
        ui.onNodeWithText("Or").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Each gets you there about as soon").assertIsDisplayed()
    }

    @Test
    fun darkRtlAndLargeFontScaleStayUsableWithTransferLadder() {
        val stopA = ChangeStop.newBuilder()
            .setAlight(testCall("Bärenplatz", 2, arr = 600))
            .setBoard(testCall("Bärenplatz", 2, dep = 720))
            .setSpareS(120)
            .setPlanned(true)
            .setWalkS(0)
            .build()
        val stopB = ChangeStop.newBuilder()
            .setAlight(testCall("Zytglogge", 3, arr = 660))
            .setBoard(testCall("Zytglogge", 3, dep = 780))
            .setSpareS(120)
            .setPlanned(false)
            .setWalkS(0)
            .build()
        val r1 = ride("t6", 300, 660) {
            setLine(testLine(Mode.MODE_TRAM, "T", "6", "BERNMOBIL"))
            setHeadsign("Worb Dorf")
            addChangeStops(stopA)
            addChangeStops(stopB)
        }
        val r2 = ride("t9", 720, 1200) {
            setLine(testLine(Mode.MODE_TRAM, "T", "9", "BERNMOBIL"))
            setHeadsign("Wabern")
        }
        val journey = trip("ladder-trip", r1, r2)

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    CompositionLocalProvider(
                        LocalLayoutDirection provides LayoutDirection.Rtl,
                        LocalDensity provides Density(density = 1f, fontScale = 1.6f),
                    ) {
                        JourneyDetails(
                            journey = journey,
                            onBack = {},
                            actions = JourneyActions(onFollow = {}, onSave = {}, onTickets = {}),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithText("Start").assertIsDisplayed()
        ui.onNodeWithText("Bärenplatz").assertIsDisplayed()
        ui.onNodeWithText("Planned").assertIsDisplayed()
    }
}
