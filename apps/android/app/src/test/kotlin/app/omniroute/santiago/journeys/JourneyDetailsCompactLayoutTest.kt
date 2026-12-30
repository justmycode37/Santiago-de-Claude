package app.omniroute.santiago.journeys

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.isDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlin.math.abs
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
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h640dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JourneyDetailsCompactLayoutTest {
    @get:Rule val ui = createEmptyComposeRule()
    @get:Rule val journeyRules = app.omniroute.santiago.kante.SharedRules.use()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun awaitDictionary(language: String) {
        val engine = AppLocalization.engine(host.get())
        ui.waitUntil(5_000) {
            val snap = engine.state.value
            snap.language == language && !snap.loading
        }
        ui.waitForIdle()
    }

    private fun showDetails(
        journey: Journey,
        width: Dp,
        height: Dp,
        language: String = "en",
        fontScale: Float = 1f,
        layoutDirection: LayoutDirection? = null,
        collapsed: Boolean = false,
        onExpand: (() -> Unit)? = null,
        onFollow: (() -> Unit)? = {},
        following: Boolean = false,
        fare: (@Composable () -> Unit)? = {
            Row(
                modifier = Modifier.fillMaxWidth().heightIn(min = 24.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("CHF 56", fontWeight = FontWeight.Bold)
                Text("Full fare · 2nd class")
            }
        },
    ) {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = language, dark = false) {
                    val baseDensity = LocalDensity.current
                    val direction = layoutDirection ?: LocalLayoutDirection.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = baseDensity.density, fontScale = fontScale),
                        LocalLayoutDirection provides direction,
                    ) {
                        Box(Modifier.size(width = width, height = height)) {
                            JourneyDetails(
                                journey = journey,
                                onBack = {},
                                modifier = Modifier.size(width = width, height = height),
                                actions =
                                    JourneyActions(
                                        onFollow = onFollow,
                                        onTickets = {},
                                        onShare = {},
                                        onSave = {},
                                        onMore = {},
                                        onReminder = {},
                                        onStation = {},
                                        onTrain = {},
                                        onLeg = {},
                                        onStep = { _, _ -> },
                                    ),
                                from = "Bahnhofplatz",
                                onClose = {},
                                following = following,
                                collapsed = collapsed,
                                onExpand = onExpand,
                                fare = fare,
                            )
                        }
                    }
                }
            }
        }
        // A second setContent on the same Activity schedules a recomposition.
        // Let its language effect run before waiting for the background read.
        ui.waitForIdle()
        if (language != "en") awaitDictionary(language)
    }

    /** The dictionary's "Stop" is the place where a bus stops. */
    @Test
    fun theButtonThatEndsTheGuidanceDoesNotSayBusStop() {
        showDetails(trip("followed", ride("a", 0, 600)), 360.dp, 640.dp, language = "de", following = true)
        ui.onNodeWithText("Beenden", useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithText("Haltestelle", useUnmergedTree = true).assertDoesNotExist()
    }

    private fun assertTextFitsWithoutOverflow(text: String, maxWidthPx: Float): SemanticsNode {
        val matcher = ui.onNodeWithText(text, useUnmergedTree = true)
        matcher.assertIsDisplayed()
        val node = matcher.fetchSemanticsNode()
        val layouts = mutableListOf<TextLayoutResult>()
        val ok = node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(layouts) == true
        assertTrue("Expected TextLayoutResult for <$text>", ok && layouts.isNotEmpty())
        val layout = layouts.first()
        assertFalse("Text <$text> must not overflow vertically", layout.didOverflowHeight)
        for (line in 0 until layout.lineCount) {
            assertFalse("Text <$text> line $line must not be ellipsized", layout.isLineEllipsized(line))
        }
        val b = node.boundsInRoot
        assertTrue(
            "Text <$text> ($b) must stay within horizontal viewport 0..$maxWidthPx",
            b.left >= -1f && b.right <= maxWidthPx + 1f,
        )
        return node
    }

    private fun assertNoOverlap(aLabel: String, a: Rect, bLabel: String, b: Rect) {
        val overlapsX = a.left < b.right - 0.5f && b.left < a.right - 0.5f
        val overlapsY = a.top < b.bottom - 0.5f && b.top < a.bottom - 0.5f
        assertFalse("$aLabel ($a) must not overlap $bLabel ($b)", overlapsX && overlapsY)
    }

    private fun assertSameRow(aLabel: String, a: Rect, bLabel: String, b: Rect) {
        assertTrue(
            "$aLabel ($a) and $bLabel ($b) should share the same horizontal row",
            a.top < b.bottom - 1f && b.top < a.bottom - 1f,
        )
    }

    private fun liveCall(
        stop: String,
        seq: Int,
        platform: String = "",
        dep: Int? = null,
        aimedDep: Int? = dep,
        arr: Int? = null,
        aimedArr: Int? = arr,
        live: Boolean = false,
    ): StopCall =
        StopCall.newBuilder()
            .setQuay(
                Quay.newBuilder()
                    .setStationName(stop)
                    .setStationId("st:${stop.lowercase()}")
                    .setId("ch:1:sloid:${stop.lowercase()}:$seq")
                    .setLabel(platform),
            )
            .setSeq(seq)
            .setLive(live)
            .apply {
                if (dep != null) setDep(dep)
                if (aimedDep != null) setAimedDep(aimedDep)
                if (arr != null) setArr(arr)
                if (aimedArr != null) setAimedArr(aimedArr)
            }
            .build()

    private fun bernToZurichJourney(
        now: Int,
        id: String = "bern-zh",
        platform: String = "2",
        extraIntermediateCount: Int = 0,
    ): Journey {
        val start = now + 29 * 60 + 30
        val access =
            Leg.newBuilder()
                .setWalk(
                    Walk.newBuilder()
                        .setDep(start)
                        .setArr(start + 45)
                        .setDurationS(45)
                        .setDistanceM(39)
                        .setStairsUp(30)
                        .setKind(WalkKind.WALK_KIND_ACCESS)
                        .apply {
                            for (step in 1..6) {
                                addSteps(
                                    WalkStep.newBuilder()
                                        .setText("Walk segment $step")
                                        .setDistM(6)
                                        .setKind(WalkStepKind.WALK_STEP_KIND_WALK),
                                )
                            }
                        },
                )
                .build()
        val rideDep = start + 120
        val rideArr = start + 3420
        val ride =
            Leg.newBuilder()
                .setRide(
                    RideLeg.newBuilder()
                        .setTripId("ic-81")
                        .setServiceDate("20261217")
                        .setLine(testLine(Mode.MODE_RAIL, "IC", "81", "SBB"))
                        .setHeadsign("Romanshorn")
                        .setTowards("Zürich HB")
                        .setBearing(65f)
                        .setFrom(
                            liveCall(
                                stop = "Bern",
                                seq = 1,
                                platform = platform,
                                dep = rideDep,
                                aimedDep = rideDep - 60,
                                live = true,
                            ),
                        )
                        .apply {
                            for (i in 1..extraIntermediateCount) {
                                val t = rideDep + i * 180
                                addIntermediate(liveCall("Intermediate $i", seq = 1 + i, arr = t, dep = t + 30))
                            }
                        }
                        .setTo(
                            liveCall(stop = "Zürich HB", seq = 20, platform = "14", arr = rideArr, aimedArr = rideArr),
                        ),
                )
                .build()
        return trip(id, access, ride)
    }

    @Test
    fun chromeDecisionMatchesCompactLargeTextAndTallWebThresholds() {
        // Collapsed peek always shows only the pinned header
        assertEquals(
            DetailsChromeLayout(pinHeader = true, pinActions = false, pinFare = false),
            decideDetailsChromeLayout(
                collapsed = true,
                boundedHeight = true,
                availableHeightPx = 120,
                headerHeightPx = 76,
                actionsHeightPx = 57,
                fareHeightPx = 30,
                hasActions = true,
                hasFare = true,
                minTimelineHeightPx = 176,
                minScrollViewportPx = 144,
            ),
        )

        // Tall phone (806dp) and 360x640 FULL (554dp) at normal font keep full web layout
        for (avail in listOf(806, 554)) {
            assertEquals(
                DetailsChromeLayout(pinHeader = true, pinActions = true, pinFare = true),
                decideDetailsChromeLayout(
                    collapsed = false,
                    boundedHeight = true,
                    availableHeightPx = avail,
                    headerHeightPx = 108,
                    actionsHeightPx = 57,
                    fareHeightPx = 30,
                    hasActions = true,
                    hasFare = true,
                    minTimelineHeightPx = 176,
                    minScrollViewportPx = 144,
                ),
            )
        }

        // Expanded fare form (245dp) on 360x640 FULL (554dp) unpins only fare while keeping header + actions pinned
        assertEquals(
            DetailsChromeLayout(pinHeader = true, pinActions = true, pinFare = false),
            decideDetailsChromeLayout(
                collapsed = false,
                boundedHeight = true,
                availableHeightPx = 554,
                headerHeightPx = 108,
                actionsHeightPx = 57,
                fareHeightPx = 245,
                hasActions = true,
                hasFare = true,
                minTimelineHeightPx = 176,
                minScrollViewportPx = 144,
            ),
        )

        // 360x640 rest MID (270dp, narrow-detail.png): header + fare scroll with timeline, Start & actions stay pinned
        assertEquals(
            DetailsChromeLayout(pinHeader = false, pinActions = true, pinFare = false),
            decideDetailsChromeLayout(
                collapsed = false,
                boundedHeight = true,
                availableHeightPx = 270,
                headerHeightPx = 108,
                actionsHeightPx = 57,
                fareHeightPx = 30,
                hasActions = true,
                hasFare = true,
                minTimelineHeightPx = 176,
                minScrollViewportPx = 144,
            ),
        )

        // Large font on 360x640 FULL (554dp): header + fare scroll, wrapped actions stay pinned
        assertEquals(
            DetailsChromeLayout(pinHeader = false, pinActions = true, pinFare = false),
            decideDetailsChromeLayout(
                collapsed = false,
                boundedHeight = true,
                availableHeightPx = 554,
                headerHeightPx = 228,
                actionsHeightPx = 112,
                fareHeightPx = 58,
                hasActions = true,
                hasFare = true,
                minTimelineHeightPx = 238,
                minScrollViewportPx = 144,
            ),
        )

        // Ultra-compact height + tall wrapped action bar: everything scrolls cleanly in one container
        assertEquals(
            DetailsChromeLayout(pinHeader = false, pinActions = false, pinFare = false),
            decideDetailsChromeLayout(
                collapsed = false,
                boundedHeight = true,
                availableHeightPx = 240,
                headerHeightPx = 210,
                actionsHeightPx = 116,
                fareHeightPx = 58,
                hasActions = true,
                hasFare = true,
                minTimelineHeightPx = 238,
                minScrollViewportPx = 144,
            ),
        )

        // Unbounded parent height: never pin or nest scrollables
        assertEquals(
            DetailsChromeLayout(pinHeader = false, pinActions = false, pinFare = false),
            decideDetailsChromeLayout(
                collapsed = false,
                boundedHeight = false,
                availableHeightPx = 0,
                headerHeightPx = 108,
                actionsHeightPx = 57,
                fareHeightPx = 30,
                hasActions = true,
                hasFare = true,
                minTimelineHeightPx = 176,
                minScrollViewportPx = 144,
            ),
        )
    }

    @Test
    fun narrow360x640MidSheetExposesFirstWalkAndScrollsSmoothlyToRideAndFare() {
        val now = EngineClock.nowS().toInt()
        val journey = bernToZurichJourney(now, platform = "2")
        var startClicked = false

        // Exact narrow-detail.png MID geometry: 360dp wide, 270dp content height below the 26dp sheet grip
        showDetails(
            journey = journey,
            width = 360.dp,
            height = 270.dp,
            onFollow = { startClicked = true },
        )

        // Pinned compact action bar keeps Start + Ticket + Share + Save + More on one single row
        val startBefore = assertTextFitsWithoutOverflow("Start", 360f).boundsInRoot
        val ticket =
            ui.onNodeWithContentDescription("Get a ticket for this journey on sbb.ch")
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val share =
            ui.onNodeWithContentDescription("Share journey").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val save = ui.onNodeWithContentDescription("Save journey").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val more = ui.onNodeWithContentDescription("More").assertIsDisplayed().fetchSemanticsNode().boundsInRoot

        assertSameRow("Start", startBefore, "Ticket", ticket)
        assertSameRow("Ticket", ticket, "Share", share)
        assertSameRow("Share", share, "Save", save)
        assertSameRow("Save", save, "More", more)
        assertNoOverlap("Ticket", ticket, "Share", share)
        assertNoOverlap("Share", share, "Save", save)
        assertNoOverlap("Save", save, "More", more)

        // Header AND first walk ("Walk to Platform 2") are already visible at rest without a 25dp cropped sliver
        assertTextFitsWithoutOverflow("Leave in 29 min", 360f)
        assertTextFitsWithoutOverflow("Bahnhofplatz", 360f)
        val walkTitle = assertTextFitsWithoutOverflow("Walk to Platform 2", 360f).boundsInRoot
        val footerButtonsTop = minOf(startBefore.top, ticket.top)
        assertTrue(
            "First walk title ($walkTitle) must be unclipped above pinned action bar ($footerButtonsTop)",
            walkTitle.bottom <= footerButtonsTop,
        )

        // Vertical scrolling brings the first ride and the fare into full view without moving pinned Start
        ui.onNodeWithText("Romanshorn").performScrollTo().assertIsDisplayed()
        val rideBounds = assertTextFitsWithoutOverflow("Romanshorn", 360f).boundsInRoot
        assertTrue(
            "Ride row ($rideBounds) must sit above pinned actions ($footerButtonsTop)",
            rideBounds.bottom <= footerButtonsTop,
        )

        ui.onNodeWithText("CHF 56").performScrollTo().assertIsDisplayed()
        val fareBounds = assertTextFitsWithoutOverflow("CHF 56", 360f).boundsInRoot
        assertTrue(
            "Scrolled fare ($fareBounds) must sit above pinned actions ($footerButtonsTop)",
            fareBounds.bottom <= footerButtonsTop,
        )

        val startAfter = assertTextFitsWithoutOverflow("Start", 360f).boundsInRoot
        assertTrue(
            "Start button must remain pinned in place ($startBefore vs $startAfter)",
            abs(startAfter.top - startBefore.top) <= 1f,
        )
        ui.onNodeWithText("Start").performClick()
        assertTrue(startClicked)
    }

    @Test
    fun italian360dpMidFrenchLargeTextAndRtlScrollWithoutOverflowOrTrappedControls() {
        val now = EngineClock.nowS().toInt()

        // 1. Italian ("Partenza") on 360x270dp MID keeps all 5 footer controls on one single row
        showDetails(
            journey = bernToZurichJourney(now, id = "it-mid", platform = "2"),
            width = 360.dp,
            height = 270.dp,
            language = "it",
        )
        val partenza = assertTextFitsWithoutOverflow("Partenza", 360f).boundsInRoot
        val itMore = ui.onNodeWithContentDescription("Altro").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertSameRow("Partenza", partenza, "Altro", itMore)
        assertTextFitsWithoutOverflow("A piedi fino a Binario 2", 360f)
        ui.onNodeWithText("CHF 56").performScrollTo().assertIsDisplayed()

        // 2. French at 1.7x large font on 360x554dp (narrow expanded height) wraps cleanly and scrolls to ride + fare
        showDetails(
            journey = bernToZurichJourney(now, id = "fr-lg", platform = "43/44"),
            width = 360.dp,
            height = 554.dp,
            language = "fr",
            fontScale = 1.7f,
        )
        assertTextFitsWithoutOverflow("Partir dans 29 min", 360f)
        val frPlat =
            ui.onAllNodesWithContentDescription("Voie 43/44", useUnmergedTree = true)
                .onFirst()
                .fetchSemanticsNode()
                .boundsInRoot
        assertTrue(
            "Platform badge ($frPlat) must stay inside 360dp viewport",
            frPlat.left >= -1f && frPlat.right <= 361f,
        )

        ui.onNodeWithText("Aller vers Voie 43/44").performScrollTo().assertIsDisplayed()
        assertTextFitsWithoutOverflow("Aller vers Voie 43/44", 360f)
        ui.onNodeWithText("Romanshorn").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("CHF 56").apply { if (!isDisplayed()) performScrollTo() }.assertIsDisplayed()
        assertTextFitsWithoutOverflow("Départ", 360f)

        // 3. RTL at 1.5x font on compact 360x440dp keeps Start usable and scrolls to ride + fare without overlap
        showDetails(
            journey = bernToZurichJourney(now, id = "en-rtl", platform = "2"),
            width = 360.dp,
            height = 440.dp,
            language = "en",
            fontScale = 1.5f,
            layoutDirection = LayoutDirection.Rtl,
        )
        val rtlStart = assertTextFitsWithoutOverflow("Start", 360f).boundsInRoot
        assertTrue("In RTL, Start ($rtlStart) should align on the right side", rtlStart.right > 180f)
        ui.onNodeWithText("Walk to Platform 2").performScrollTo().assertIsDisplayed()
        assertTextFitsWithoutOverflow("Walk to Platform 2", 360f)
        ui.onNodeWithText("CHF 56").apply { if (!isDisplayed()) performScrollTo() }.assertIsDisplayed()
        assertTextFitsWithoutOverflow("CHF 56", 360f)
    }

    @Test
    fun expandedFareFormUnpinsWithout220dpClipTrapAndCollapsedPeekStaysWebLike() {
        val now = EngineClock.nowS().toInt()
        var confirmed = false

        // 1. 360x554dp (narrow-details-expanded): fare starts pinned; expanding a 260dp fare form moves it into
        //    the main scroll container without a 220dp clip cap or nested scroll trap
        showDetails(
            journey = bernToZurichJourney(now, id = "fare-expand", platform = "2"),
            width = 360.dp,
            height = 554.dp,
            fare = {
                var open by remember { mutableStateOf(false) }
                Column(Modifier.fillMaxWidth()) {
                    Row(
                        modifier =
                            Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button) {
                                open = !open
                            },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("CHF 56 · Fare options", fontWeight = FontWeight.Bold)
                    }
                    if (open) {
                        Spacer(Modifier.height(200.dp))
                        Row(
                            modifier =
                                Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button) {
                                    confirmed = true
                                },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text("Confirm trip", fontWeight = FontWeight.Bold)
                        }
                    }
                }
            },
        )

        val toggleBefore =
            ui.onNodeWithText("CHF 56 · Fare options").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val startOnFull = ui.onNodeWithText("Start").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Pinned fare ($toggleBefore) starts below Start ($startOnFull)",
            toggleBefore.top >= startOnFull.bottom - 1f,
        )

        ui.onNodeWithText("CHF 56 · Fare options").performClick()
        ui.waitForIdle()

        // Confirm trip (at >248dp inside the expanded form) is unclipped, reachable, and clickable above pinned Start
        ui.onNodeWithText("Confirm trip").performScrollTo().assertIsDisplayed().performClick()
        assertTrue(confirmed)
        ui.onNodeWithText("Leave in 29 min").assertIsDisplayed()
        ui.onNodeWithText("Start").assertIsDisplayed()

        // 2. Collapsed peek (including large font 1.8x): header stays unclipped, timeline & footer stay hidden
        var expanded = false
        showDetails(
            journey = bernToZurichJourney(now, id = "peek-lg", platform = "7"),
            width = 360.dp,
            height = 140.dp,
            fontScale = 1.8f,
            collapsed = true,
            onExpand = { expanded = true },
        )
        ui.onAllNodesWithContentDescription("IC 81", useUnmergedTree = true).onFirst().assertIsDisplayed()
        ui.onNodeWithText("Start").assertDoesNotExist()
        ui.onNodeWithText("CHF 56").assertDoesNotExist()
        ui.onNodeWithContentDescription("Journey details").assertIsDisplayed().performClick()
        assertTrue(expanded)
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-mdpi")
    fun tallPhoneKeepsHeaderActionsAndFarePinnedWhileTimelineScrolls() {
        val now = EngineClock.nowS().toInt()
        val longJourney = bernToZurichJourney(now, id = "tall-full", platform = "7", extraIntermediateCount = 14)
        showDetails(journey = longJourney, width = 411.dp, height = 892.dp)

        val headerBefore = ui.onNodeWithText("Leave in 29 min").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val startBefore = ui.onNodeWithText("Start").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val fareBefore = ui.onNodeWithText("CHF 56").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Pinned fare ($fareBefore) sits below Start ($startBefore)",
            fareBefore.top >= startBefore.bottom - 1f,
        )

        ui.onAllNodesWithText("15 stops", substring = true).onFirst().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Zürich HB").performScrollTo().assertIsDisplayed()

        val headerAfter = ui.onNodeWithText("Leave in 29 min").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val fareAfter = ui.onNodeWithText("CHF 56").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Header must stay pinned on tall device ($headerBefore vs $headerAfter)",
            abs(headerAfter.top - headerBefore.top) <= 1f,
        )
        assertTrue(
            "Fare must stay pinned on tall device ($fareBefore vs $fareAfter)",
            abs(fareAfter.top - fareBefore.top) <= 1f,
        )
    }
}
