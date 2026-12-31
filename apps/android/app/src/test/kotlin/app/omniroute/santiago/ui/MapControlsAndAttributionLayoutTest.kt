package app.omniroute.santiago.ui

import android.os.Bundle
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.BOTTOM_ATTRIBUTION_TAG
import app.omniroute.santiago.MapAttributionPlacement
import app.omniroute.santiago.MapControlsPlacement
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.RELOCATED_ATTRIBUTION_TAG
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.PlanSession
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.localClient
import app.omniroute.santiago.map.HIKING_CREDIT
import app.omniroute.santiago.map.LevelName
import app.omniroute.santiago.map.LevelPickerFloor
import app.omniroute.santiago.map.LevelPickerState
import app.omniroute.santiago.map.MapAttribution
import app.omniroute.santiago.map.RELIEF_CREDIT
import app.omniroute.santiago.map.SantiagoMapState
import app.omniroute.santiago.map.mapAttributionLabel
import app.omniroute.santiago.mapAttributionHeightDp
import app.omniroute.santiago.resolveMapAttributionPlacement
import app.omniroute.santiago.resolveMapControlsTop
import app.omniroute.santiago.resolveRelocatedAttributionTop
import app.omniroute.santiago.topicsPopoverOverlapsStartEdge
import java.io.IOException
import java.time.LocalDate
import java.time.ZoneId
import kante.v1.Departure
import kante.v1.DeparturesResponse
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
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
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapControlsAndAttributionLayoutTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val swissZone = ZoneId.of("Europe/Zurich")
    private val baseTime = (System.currentTimeMillis() / 1000L).toInt()
    private val tramLine: Line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()

    private val bern: Place =
        Place.newBuilder()
            .setName("Bern")
            .setId("st:Parentch:1:sloid:7000")
            .setPos(coord(46.9487, 7.4392))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .addModes(Mode.MODE_TRAM)
            .build()

    private val wabern: Place =
        Place.newBuilder()
            .setName("Wabern")
            .setId("st:Parentch:1:sloid:7051")
            .setPos(coord(46.9289, 7.4488))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_TRAM)
            .build()

    private fun boardQuay(stop: Place, label: String): Quay =
        Quay.newBuilder()
            .setStationName(stop.name)
            .setStationId(stop.id)
            .setLabel(label)
            .setId(stop.id.removePrefix("st:Parent") + ":0:" + label)
            .setPos(stop.pos)
            .setAccess(QuayAccess.QUAY_ACCESS_AUTONOMOUS)
            .build()

    private fun departuresReply(): DeparturesResponse =
        DeparturesResponse.newBuilder()
            .setStation(bern)
            .apply {
                val quay = boardQuay(bern, "A")
                addQuays(quay)
                val dep = baseTime + 300
                addDepartures(
                    Departure.newBuilder()
                        .setTripId("tram-A")
                        .setSeq(1)
                        .setServiceDate(LocalDate.now(swissZone).toString())
                        .setHeadsign("Wabern")
                        .setQuayId(quay.id)
                        .setDep(dep)
                        .setAimedDep(dep - 120)
                        .setLine(tramLine)
                        .setLive(true),
                )
            }
            .build()

    private fun tramTrip(): Trip =
        Trip.newBuilder()
            .setTripId("tram-A")
            .setServiceDate(LocalDate.now(swissZone).toString())
            .setLine(tramLine)
            .setHeadsign("Wabern")
            .addCalls(
                StopCall.newBuilder()
                    .setSeq(1)
                    .setDep(baseTime + 300)
                    .setAimedDep(baseTime + 180)
                    .setLive(true)
                    .setQuay(boardQuay(bern, "A")),
            )
            .addCalls(
                StopCall.newBuilder().setSeq(2).setArr(baseTime + 900).setQuay(boardQuay(wabern, "D")),
            )
            .build()

    // Only the test controls the warning: no success or error is published between layout assertions.
    private val session =
        PlanSession(LocalEngine.Answer.None).apply {
            pending = setOf("Vehicles")
        }

    private fun offlineApi(): KanteClient =
        localClient(session) { method, bytes ->
            when (val name = method) {
                "Departures" -> departuresReply()
                "GetTrip" -> {
                    if (TripRequest.parseFrom(bytes).id == "tram-A") tramTrip()
                    else throw IOException("Trip unavailable")
                }
                else -> throw IOException("Offline test has no fixture for $name")
            }
        }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model = Planner(host.get().application, offlineApi())
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun assertNoOverlap(aName: String, a: Rect, bName: String, b: Rect) {
        val overlaps =
            a.left < b.right - 0.5f && a.right > b.left + 0.5f && a.top < b.bottom - 0.5f && a.bottom > b.top + 0.5f
        assertFalse("$aName ($a) must not overlap $bName ($b)", overlaps)
    }

    private fun openTramFollowCard() {
        ui.runOnIdle { model.show(bern) }
        ui.waitUntil(8_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            ui.onAllNodesWithText("Wabern", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        ui.onNodeWithText("Wabern", useUnmergedTree = true).performClick()
        ui.waitUntil(8_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            model.trip?.tripId == "tram-A"
        }
        ui.onNodeWithText("Follow vehicle").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("vehicle-card").assertIsDisplayed()
    }

    @Test
    fun pureMapControlsAndAttributionPlacementRulesCoverWarningsSeparateColumnsShortAndSheetGeometry() {
        // 1. Controls below full-width VehicleExplorerCard without and with warning.
        assertEquals(
            MapControlsPlacement(top = 226.dp, warningSharesBand = false),
            resolveMapControlsTop(
                topBarVisible = true,
                separateColumn = false,
                sharesHorizontalSpan = true,
                barHeight = 204.dp,
                gap = 10.dp,
                warningVisible = false,
                usableHeight = 840.dp,
            ),
        )
        assertEquals(
            MapControlsPlacement(top = 283.dp, warningSharesBand = false),
            resolveMapControlsTop(
                topBarVisible = true,
                separateColumn = false,
                sharesHorizontalSpan = true,
                barHeight = 204.dp,
                gap = 10.dp,
                warningVisible = true,
                warningTop = 227.dp,
                warningHeight = 46.dp,
                usableHeight = 840.dp,
            ),
        )

        // Tight viewport where pushing below warning would hide controls (<44dp left) falls back beside warning.
        assertEquals(
            MapControlsPlacement(top = 218.dp, warningSharesBand = true),
            resolveMapControlsTop(
                topBarVisible = true,
                separateColumn = false,
                sharesHorizontalSpan = true,
                barHeight = 196.dp,
                gap = 10.dp,
                warningVisible = true,
                warningTop = 219.dp,
                warningHeight = 44.dp,
                usableHeight = 310.dp,
            ),
        )

        // JourneyProgressPill (54dp) preserves 76dp; alt-settings collapsed pill (46dp) preserves 66dp and scales at
        // 1.3x.
        assertEquals(
            MapControlsPlacement(top = 76.dp, warningSharesBand = false),
            resolveMapControlsTop(
                topBarVisible = true,
                separateColumn = false,
                sharesHorizontalSpan = true,
                barHeight = 54.dp,
                gap = 10.dp,
            ),
        )
        assertEquals(
            MapControlsPlacement(top = 66.dp, warningSharesBand = false),
            resolveMapControlsTop(
                topBarVisible = true,
                separateColumn = false,
                sharesHorizontalSpan = true,
                barHeight = 46.dp,
                gap = 8.dp,
            ),
        )
        assertEquals(
            MapControlsPlacement(top = 76.dp, warningSharesBand = false),
            resolveMapControlsTop(
                topBarVisible = true,
                separateColumn = false,
                sharesHorizontalSpan = true,
                barHeight = 56.dp,
                gap = 8.dp,
            ),
        )

        // Separate column, side-by-side planner, and boarding/no-bar keep 12dp top inset.
        for (placement in
            listOf(
                resolveMapControlsTop(
                    topBarVisible = true,
                    separateColumn = true,
                    sharesHorizontalSpan = true,
                    barHeight = 204.dp,
                ),
                resolveMapControlsTop(
                    topBarVisible = true,
                    separateColumn = false,
                    sharesHorizontalSpan = false,
                    barHeight = 148.dp,
                ),
                resolveMapControlsTop(
                    topBarVisible = false,
                    separateColumn = false,
                    sharesHorizontalSpan = true,
                    barHeight = 204.dp,
                ),
            )) {
            assertEquals(MapControlsPlacement(top = 12.dp, warningSharesBand = false), placement)
        }

        // 2. Attribution geometry on wide landscape, short screens, and high sheets.
        assertTrue(topicsPopoverOverlapsStartEdge(mapSafeWidth = 412.dp, fontScale = 1f))
        assertFalse(topicsPopoverOverlapsStartEdge(mapSafeWidth = 823.dp, fontScale = 1f))
        assertTrue(topicsPopoverOverlapsStartEdge(mapSafeWidth = 823.dp, fontScale = 1.3f))

        // Wide short landscape keeps BottomStart when centered popover does not overlap the start corner.
        assertEquals(
            MapAttributionPlacement.BottomStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 314.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 160.dp,
                hiking = false,
                fontScale = 1f,
                topicsPopoverOverlapsStart = false,
                topicsOverlayHeight = 240.dp,
            ),
        )

        // Short portrait phone where popover reaches up into expanded planner hides rather than clipping behind
        // popover.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 420.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 166.dp,
                hiking = false,
                fontScale = 1f,
                topicsPopoverOverlapsStart = true,
                topicsOverlayHeight = 250.dp,
            ),
        )

        // Sheet covering most of map (32dp visible strip above sheet) retains attribution in both closed & layers-open
        // states.
        assertEquals(
            MapAttributionPlacement.BottomStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 710.dp,
                topChromeHeight = 0.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
        assertEquals(
            MapAttributionPlacement.TopStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 742.dp,
                sheetHeight = 710.dp,
                topChromeHeight = 0.dp,
                hiking = false,
                fontScale = 1f,
                topicsPopoverOverlapsStart = true,
                topicsOverlayHeight = 280.dp,
            ),
        )
        // Clamped top offset keeps relocated badge strictly inside the 32dp visible strip above the sheet.
        assertEquals(
            6.dp,
            resolveRelocatedAttributionTop(
                visibleTopChrome = 0.dp,
                topSlotFloor = 32.dp,
                attributionHeight = mapAttributionHeightDp(hiking = false, fontScale = 1f),
            ),
        )
    }

    @Test
    fun phoneVehicleExplorerCardClearsMoreAndLocateControlsAcrossWarningLargeFontAndRtl() {
        var fontScale by mutableFloatStateOf(1.0f)
        var layoutDirection by mutableStateOf(LayoutDirection.Ltr)
        host.get().setContent {
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalDensity provides Density(baseDensity.density, fontScale),
                LocalLayoutDirection provides layoutDirection,
            ) {
                SantiagoTheme("en", dark = false) {
                    Santiago(model, dark = false)
                }
            }
        }
        ui.waitForIdle()

        openTramFollowCard()
        ui.waitForIdle()

        fun assertControlsClearCard(label: String, expectWarning: Boolean) {
            val cardBounds = ui.onNodeWithTag("vehicle-card").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            val tripDetailsBounds =
                ui.onNodeWithText("Trip details").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            val moreBounds =
                ui.onNodeWithContentDescription("More").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            val locateBounds =
                ui.onNodeWithContentDescription("Show my location")
                    .assertIsDisplayed()
                    .fetchSemanticsNode()
                    .boundsInRoot

            assertTrue(
                "$label: More (${moreBounds.top}) must sit below VehicleExplorerCard (${cardBounds.bottom}) + gap",
                moreBounds.top >= cardBounds.bottom + 8f,
            )
            assertTrue(
                "$label: Locate (${locateBounds.top}) must sit below More (${moreBounds.bottom})",
                locateBounds.top >= moreBounds.bottom,
            )
            assertNoOverlap("$label More", moreBounds, "$label VehicleExplorerCard", cardBounds)
            assertNoOverlap("$label Locate", locateBounds, "$label VehicleExplorerCard", cardBounds)
            assertNoOverlap("$label More", moreBounds, "$label Trip details", tripDetailsBounds)
            assertNoOverlap("$label Locate", locateBounds, "$label Trip details", tripDetailsBounds)
            if (expectWarning) {
                val warningBounds =
                    ui.onNodeWithText("Live vehicles are unavailable")
                        .assertIsDisplayed()
                        .fetchSemanticsNode()
                        .boundsInRoot
                assertTrue(
                    "$label: More (${moreBounds.top}) must clear warning (${warningBounds.bottom})",
                    moreBounds.top >= warningBounds.bottom + 4f,
                )
                assertNoOverlap("$label More", moreBounds, "$label Warning", warningBounds)
            }
        }

        // 1. Default 1.0x LTR with offline warning ("Live vehicles are unavailable") active.
        ui.runOnIdle { model.liveError = true }
        ui.waitForIdle()
        assertControlsClearCard("412dp 1.0x LTR with warning", expectWarning = true)

        // 2. Clearing the warning moves More & Locate up right below the measured VehicleExplorerCard.
        ui.runOnIdle { model.liveError = false }
        ui.waitForIdle()
        assertControlsClearCard("412dp 1.0x LTR no warning", expectWarning = false)
        val cardBottomNoWarning = ui.onNodeWithTag("vehicle-card").fetchSemanticsNode().boundsInRoot.bottom
        val moreTopNoWarning = ui.onNodeWithContentDescription("More").fetchSemanticsNode().boundsInRoot.top
        assertTrue(
            "More ($moreTopNoWarning) should rest closely below card ($cardBottomNoWarning) once warning clears",
            moreTopNoWarning in (cardBottomNoWarning + 8f)..(cardBottomNoWarning + 16f),
        )

        // 3. 1.3x font scale grows VehicleExplorerCard; controls stay strictly below the taller card.
        ui.runOnIdle {
            model.liveError = true
            fontScale = 1.3f
        }
        ui.waitForIdle()
        assertControlsClearCard("412dp 1.3x LTR", expectWarning = true)

        // 4. RTL at 1.3x preserves clearance and keeps Trip details clickable without collision.
        ui.runOnIdle { layoutDirection = LayoutDirection.Rtl }
        ui.waitForIdle()
        assertControlsClearCard("412dp 1.3x RTL", expectWarning = true)
        ui.onNodeWithText("Trip details").performClick()
        ui.waitForIdle()
        ui.runOnIdle {
            assertFalse("Trip details click should dismiss VehicleExplorerCard", model.explorer.active)
            assertTrue("Trip details click should open TripInfo", model.panel is Panel.TripInfo)
        }
    }

    @Test
    @Config(qualifiers = "w840dp-h412dp-land-mdpi")
    fun wideLandscapeVehicleExplorerPreservesSeparateControlsColumn() {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(LocalReducedMotion provides true) {
                        Santiago(model, dark = false)
                    }
                }
            }
        }
        ui.waitForIdle()

        openTramFollowCard()
        val cardBounds = ui.onNodeWithTag("vehicle-card").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val moreBounds = ui.onNodeWithContentDescription("More").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val locateBounds =
            ui.onNodeWithContentDescription("Show my location").assertIsDisplayed().fetchSemanticsNode().boundsInRoot

        assertTrue("Wide card should stay constrained to start column (<=430dp)", cardBounds.width <= 430f)
        assertTrue(
            "Separate column More (${moreBounds.top}) should stay near top (<=24dp), not pushed below card",
            moreBounds.top <= 24f,
        )
        assertTrue(
            "Separate column More (${moreBounds.left}) must clear card right edge (${cardBounds.right})",
            moreBounds.left >= cardBounds.right + 8f,
        )
        assertNoOverlap("Wide More", moreBounds, "Wide VehicleExplorerCard", cardBounds)
        assertNoOverlap("Wide Locate", locateBounds, "Wide VehicleExplorerCard", cardBounds)
    }

    /** A station one can look into, by whose survey. */
    private fun station(vararg sources: String) =
        LevelPickerState(
            "bern",
            "Bern",
            sources.toList(),
            listOf(LevelPickerFloor(0.0, "0", LevelName("level", "0"))),
            selectedId = null,
            hereId = null,
            byHand = false,
            expanded = false,
        )

    @Test
    fun relocatedAttributionReusesMapAttributionAndRetainsStationCredits() {
        val mapState =
            SantiagoMapState(Bundle()).apply {
                levels = station("© SBB CFF FFS · Bern 3D", "© Stadt Bern")
            }
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = true) {
                    CompositionLocalProvider(LocalReducedMotion provides true) {
                        Santiago(model, dark = true, mapState = mapState)
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()

        val attrNode = ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true).assertIsDisplayed()
        val attrBounds = attrNode.fetchSemanticsNode().boundsInRoot
        val popoverBounds =
            ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        assertTrue("Relocated attribution must preserve 40dp touch target height", attrBounds.height >= 39.5f)
        assertTrue(
            "Relocated attribution (${attrBounds.bottom}) must stay above popover (${popoverBounds.top})",
            attrBounds.bottom <= popoverBounds.top + 1f,
        )
        assertEquals(
            "Exactly one attribution label must exist for TalkBack",
            1,
            ui.onAllNodesWithText(mapAttributionLabel(hiking = false)).fetchSemanticsNodes().size,
        )
        ui.onNodeWithText(mapAttributionLabel(hiking = false)).assertIsDisplayed()

        // Tapping the relocated credit opens the shared dialog with standard, relief, and station credits.
        attrNode.performClick()
        ui.waitForIdle()
        ui.onNodeWithText("© swisstopo").assertIsDisplayed()
        ui.onNodeWithText("© OpenStreetMap contributors").assertIsDisplayed()
        ui.onNodeWithText("opentransportdata.swiss").assertIsDisplayed()
        ui.onNodeWithText(RELIEF_CREDIT).assertIsDisplayed()
        ui.onNodeWithText("© SBB CFF FFS · Bern 3D").assertIsDisplayed()
        ui.onNodeWithText("© Stadt Bern").assertIsDisplayed()
        ui.onNodeWithText("Close").performClick()
        ui.waitForIdle()

        // Outside tap over underlying map controls still dismisses Map layers without activating them.
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        ui.onNodeWithText("Search places").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Map layers").assertDoesNotExist()
        ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true).assertDoesNotExist()
        ui.runOnIdle { assertEquals(null, model.panel) }

        // Shared MapAttribution with hiking enabled shows the two-line hiking label and hiking + station credits.
        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.fillMaxSize()) {
                    MapAttribution(
                        modifier = Modifier.align(Alignment.BottomStart).testTag("shared-hiking-attr"),
                        dark = false,
                        hiking = true,
                        stationCredits = listOf("© SBB CFF FFS · Zürich HB"),
                    )
                }
            }
        }
        ui.waitForIdle()
        ui.onNodeWithText(mapAttributionLabel(hiking = true)).assertIsDisplayed()
        ui.onNodeWithTag("shared-hiking-attr").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("$HIKING_CREDIT · Wanderland").assertIsDisplayed()
        ui.onNodeWithText("© SBB CFF FFS · Zürich HB").assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun shortPhoneMapLayersKeepsRelocatedAttributionClearOfSearchAndPopover() {
        val mapState =
            SantiagoMapState(Bundle()).apply {
                levels = station("© SBB CFF FFS · Short screen")
            }
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(LocalReducedMotion provides true) {
                        Santiago(model, dark = false, mapState = mapState)
                    }
                }
            }
        }
        ui.waitForIdle()

        val searchBounds = ui.onNodeWithText("Search places").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()

        val attrNode = ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true).assertIsDisplayed()
        val attrBounds = attrNode.fetchSemanticsNode().boundsInRoot
        val popoverBounds =
            ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        assertTrue(
            "Short phone relocated attribution (${attrBounds.top}) must sit below search pill (${searchBounds.bottom})",
            attrBounds.top >= searchBounds.bottom - 1f,
        )
        assertTrue(
            "Short phone relocated attribution (${attrBounds.bottom}) must stay above popover (${popoverBounds.top})",
            attrBounds.bottom <= popoverBounds.top + 1f,
        )
        attrNode.performClick()
        ui.waitForIdle()
        ui.onNodeWithText("© SBB CFF FFS · Short screen").assertIsDisplayed()
        ui.onNodeWithText("Close").performClick()
        ui.waitForIdle()

        // Outside tap dismisses Map layers without opening search.
        ui.onNodeWithText("Search places").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Map layers").assertDoesNotExist()
        ui.runOnIdle { assertEquals(null, model.panel) }
    }

    @Test
    @Config(qualifiers = "w840dp-h412dp-land-mdpi")
    fun wideLandscapeMapLayersKeepsBottomAttributionClickableAboveDismissScrim() {
        val mapState =
            SantiagoMapState(Bundle()).apply {
                levels = station("© SBB CFF FFS · Wide 3D")
            }
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(LocalReducedMotion provides true) {
                        Santiago(model, dark = false, mapState = mapState)
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()

        ui.onNodeWithText("Map layers").assertIsDisplayed()
        ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true).assertDoesNotExist()
        val bottomAttrNode = ui.onNodeWithTag(BOTTOM_ATTRIBUTION_TAG, useUnmergedTree = true).assertIsDisplayed()
        val bottomAttrBounds = bottomAttrNode.fetchSemanticsNode().boundsInRoot
        val popoverBounds =
            ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        assertNoOverlap("Wide bottom attribution", bottomAttrBounds, "Map layers popover", popoverBounds)
        assertEquals(
            "Exactly one bottom attribution label must exist for TalkBack",
            1,
            ui.onAllNodesWithText(mapAttributionLabel(hiking = false)).fetchSemanticsNodes().size,
        )

        // Tapping the visible wide bottom attribution opens credits directly (with station credit).
        bottomAttrNode.performClick()
        ui.waitForIdle()
        ui.onNodeWithText("© swisstopo").assertIsDisplayed()
        ui.onNodeWithText(RELIEF_CREDIT).assertIsDisplayed()
        ui.onNodeWithText("© SBB CFF FFS · Wide 3D").assertIsDisplayed()
        ui.onNodeWithText("Close").performClick()
        ui.waitForIdle()

        // Tapping outside both popover and attribution still dismisses Map layers without activating underlying chrome.
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        ui.onNodeWithText("Search places").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Map layers").assertDoesNotExist()
        ui.onNodeWithTag(BOTTOM_ATTRIBUTION_TAG, useUnmergedTree = true).assertDoesNotExist()
        ui.runOnIdle { assertEquals(null, model.panel) }
    }

    @Test
    fun mapAttributionPlacementAvoidsLayerPopoverAndStatusBarWhilePreservingCredit() {
        assertTrue(
            mapAttributionHeightDp(hiking = true, fontScale = 1f) >
                mapAttributionHeightDp(hiking = false, fontScale = 1f),
        )

        // Open home map: bottom-start when popover closed, top-start while popover visible (never stripped).
        assertEquals(
            MapAttributionPlacement.BottomStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 64.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
        assertEquals(
            MapAttributionPlacement.TopStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 742.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 64.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Portrait sheet at mid keeps credit visible; opening layers relocates credit cleanly above sheet/popover.
        assertEquals(
            MapAttributionPlacement.BottomStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 371.dp,
                topChromeHeight = 160.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
        assertEquals(
            MapAttributionPlacement.TopStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 742.dp,
                sheetHeight = 371.dp,
                topChromeHeight = 160.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Full-height portrait sheet (only 12dp sliver below status bar) hides attribution instead of colliding with
        // status bar.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 730.dp,
                topChromeHeight = 0.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Full-height FollowRide sheet behind JourneyProgressPill leaves no room and avoids pill collision.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 668.dp,
                topChromeHeight = 72.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Opaque full-screen page (Settings) hides attribution; transparent Search dropdown keeps BottomStart.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = true,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 0.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
    }
}
