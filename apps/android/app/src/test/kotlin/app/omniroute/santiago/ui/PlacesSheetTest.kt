package app.omniroute.santiago.ui

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isHeading
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import com.google.protobuf.MessageLite
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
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
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class PlacesSheetTest {
    @get:Rule val ui = createEmptyComposeRule()

    private var host: ActivityController<ComponentActivity>? = null
    private var model: Planner? = null

    private val bernCoord = coord(46.9487, 7.4392)
    private val lakeGenevaCoord = coord(46.45, 6.64)

    private class ControllableLifecycleOwner : LifecycleOwner {
        val registry: LifecycleRegistry = LifecycleRegistry.createUnsafe(this)
        override val lifecycle: Lifecycle
            get() = registry
    }

    @After
    fun tearDown() {
        model?.home()
        model = null
        host?.pause()?.stop()?.destroy()
        host = null
    }

    private fun grpcResponse(req: okhttp3.Request, body: MessageLite): Response {
        val frame = Buffer()
        fun emit(flag: Int, data: ByteArray) {
            frame.writeByte(flag).writeInt(data.size).write(data)
        }
        emit(0, body.toByteArray())
        emit(128, "grpc-status: 0\r\n".toByteArray())
        return Response.Builder()
            .request(req)
            .protocol(Protocol.HTTP_2)
            .code(200)
            .message("OK")
            .header("Content-Type", "application/grpc-web+proto")
            .body(frame.readByteArray().toResponseBody())
            .build()
    }

    private fun fakeClient(
        failVehicles: AtomicBoolean = AtomicBoolean(false),
        vehicleCalls: AtomicInteger = AtomicInteger(0),
        vehicles: () -> List<Vehicle> = { emptyList() },
    ): KanteClient =
        KanteClient(
            http =
                OkHttpClient.Builder()
                    .addInterceptor { chain ->
                        val req = chain.request()
                        when (val name = req.url.pathSegments.last()) {
                            "Vehicles" -> {
                                vehicleCalls.incrementAndGet()
                                if (failVehicles.get()) throw IOException("offline")
                                val body =
                                    VehiclesResponse.newBuilder()
                                        .setT((System.currentTimeMillis() / 1000L).toInt())
                                        .addAllVehicles(vehicles())
                                        .build()
                                grpcResponse(req, body)
                            }
                            else -> throw IOException("No fixture for $name")
                        }
                    }
                    .build(),
        )

    private fun launch(
        client: KanteClient = fakeClient(),
        direction: LayoutDirection = LayoutDirection.Ltr,
        fontScale: Float = 1f,
        lifecycleOwner: LifecycleOwner? = null,
        content: @androidx.compose.runtime.Composable (Planner) -> Unit,
    ): Planner {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        val planner =
            Planner(activity.application, client).apply {
                ready = true
                center = bernCoord
                settings.completeIntro()
            }
        model = planner
        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    val baseDensity = LocalDensity.current
                    val density = if (fontScale == 1f) baseDensity else Density(baseDensity.density, fontScale)
                    val body: @androidx.compose.runtime.Composable () -> Unit = {
                        CompositionLocalProvider(
                            LocalLayoutDirection provides direction,
                            LocalDensity provides density,
                        ) {
                            content(planner)
                        }
                    }
                    if (lifecycleOwner != null) {
                        CompositionLocalProvider(LocalLifecycleOwner provides lifecycleOwner) { body() }
                    } else {
                        body()
                    }
                }
            }
        }
        ui.waitForIdle()
        return planner
    }

    private fun awaitCondition(timeoutMs: Long = 8_000L, predicate: () -> Boolean) {
        ui.waitUntil(timeoutMs) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            predicate()
        }
        ui.waitForIdle()
    }

    private fun nodeSummary(node: SemanticsNode): String {
        val text = node.config.getOrNull(SemanticsProperties.Text)?.joinToString(" | ") { it.text }.orEmpty()
        val desc = node.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" | ").orEmpty()
        return listOf(text, desc).filter { it.isNotEmpty() }.joinToString(" / ")
    }

    private fun assertNoNestedClickables() {
        val clickableNodes =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        assertTrue("Expected at least one clickable node", clickableNodes.isNotEmpty())
        val clickableIds = clickableNodes.map { it.id }.toSet()
        for (node in clickableNodes) {
            var ancestor = node.parent
            while (ancestor != null) {
                assertFalse(
                    "Clickable node ${node.id} (${nodeSummary(node)}) is nested inside clickable ancestor ${ancestor.id} (${nodeSummary(ancestor)})",
                    ancestor.id in clickableIds,
                )
                ancestor = ancestor.parent
            }
        }
    }

    @Test
    fun generalPlaceSheetAvoidsDuplicateSaveAnnouncementAndEnforces48dpTargets() {
        val cafe =
            Place.newBuilder()
                .setId("poi:cafe-aare")
                .setName("Café an der Aare")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setCategory("Café")
                .setDetail("Café · Bahnhofplatz 1")
                .setPos(bernCoord)
                .setInfo(
                    PoiInfo.newBuilder()
                        .setOpeningHours("Mo-Fr 08:00-17:00")
                        .setPhone("+41 31 000 00 00")
                        .setWebsite("https://example.org/cafe")
                        .setWheelchair("yes"),
                )
                .build()

        val planner = launch { PlaceSheet(it, cafe, Modifier.fillMaxSize()) }

        // Title is an accessibility heading.
        ui.onNode(hasText("Café an der Aare") and isHeading()).assertIsDisplayed()

        // Close button and action strip buttons meet 48dp one-hand touch targets (mdpi: 1dp == 1px).
        val closeBounds = ui.onNodeWithContentDescription("Close").fetchSemanticsNode().boundsInRoot
        assertTrue("Close button width must be >= 48dp (was ${closeBounds.width})", closeBounds.width >= 47.5f)
        assertTrue("Close button height must be >= 48dp (was ${closeBounds.height})", closeBounds.height >= 47.5f)

        val directionsBounds = ui.onNodeWithText("Directions").fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Directions pill height must be >= 48dp (was ${directionsBounds.height})",
            directionsBounds.height >= 47.5f,
        )

        // Save button announces "Save place" ONCE (no duplicate "Save" text in merged semantics).
        val saveNode = ui.onNodeWithContentDescription("Save place").assertIsDisplayed().fetchSemanticsNode()
        assertEquals(listOf("Save place"), saveNode.config.getOrNull(SemanticsProperties.ContentDescription))
        assertNull(
            "Save button must not duplicate 'Save' in merged Text",
            saveNode.config.getOrNull(SemanticsProperties.Text),
        )
        assertTrue("Save pill height must be >= 48dp", saveNode.boundsInRoot.height >= 47.5f)

        // Clicking toggles favorite and announces "Saved" ONCE (no "Saved, Saved").
        ui.onNodeWithContentDescription("Save place").performClick()
        ui.waitForIdle()
        assertTrue(planner.library.places.any { it.place.id == cafe.id })
        val savedNode = ui.onNodeWithContentDescription("Saved").assertIsDisplayed().fetchSemanticsNode()
        assertEquals(listOf("Saved"), savedNode.config.getOrNull(SemanticsProperties.ContentDescription))
        assertNull(
            "Saved button must not duplicate 'Saved' in merged Text",
            savedNode.config.getOrNull(SemanticsProperties.Text),
        )

        // Nearby stops section heading & flat clickable rows once loaded.
        awaitCondition { ui.onAllNodesWithText("Nearby stops").fetchSemanticsNodes().isNotEmpty() }
        ui.onNode(hasText("Nearby stops") and isHeading()).assertExists()
        assertNoNestedClickables()
    }

    @Test
    fun nearbySheetHasHeadingFlatMergedRowsPredictableActionAndEmptyState() {
        val planner = launch { NearbySheet(it, Modifier.fillMaxSize()) }

        ui.onNode(hasText("Nearby departures") and isHeading()).assertIsDisplayed()
        awaitCondition { ui.onAllNodesWithText("Bern", substring = true).fetchSemanticsNodes().isNotEmpty() }
        assertNoNestedClickables()

        // No redundant per-row Departures button nested inside or next to the station row.
        ui.onAllNodesWithContentDescription("Departures").assertCountEquals(0)

        // Tapping the merged station row opens its departure board directly.
        ui.onAllNodesWithText("Bern", substring = true).onFirst().performClick()
        ui.waitForIdle()
        assertTrue("Tapping a nearby stop must open Panel.Board", planner.panel is Panel.Board)

        // Moving the center far from any stop transitions cleanly to the empty state.
        ui.runOnIdle {
            planner.back()
            planner.center = lakeGenevaCoord
        }
        awaitCondition { ui.onAllNodesWithText("No stops found").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("No stops found").assertIsDisplayed()
        ui.onNodeWithText("Search stops").assertIsDisplayed().performClick()
        ui.waitForIdle()
        assertEquals(Panel.Search(false), planner.panel)
    }

    @Test
    fun onboardSheetPausesWhenStoppedUsesContextualTripDetailsAndHandlesErrorsAndFilter() {
        val failVehicles = AtomicBoolean(false)
        val vehicleCalls = AtomicInteger(0)
        val ic1 =
            Vehicle.newBuilder()
                .setTripId("trip-ic1")
                .setServiceDate("2026-12-21")
                .setNextSeq(3)
                .setHeadsign("Zürich HB")
                .setNextStop("Olten")
                .setPoint(coord(46.9488, 7.4392))
                .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("1").setOperator("SBB"))
                .build()
        val tram9 =
            Vehicle.newBuilder()
                .setTripId("trip-t9")
                .setServiceDate("2026-12-21")
                .setNextSeq(7)
                .setHeadsign("Wabern")
                .setNextStop("Bärenplatz")
                .setPoint(coord(46.9491, 7.4398))
                .setLine(
                    Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL"),
                )
                .build()

        val owner = ControllableLifecycleOwner()
        owner.registry.currentState = Lifecycle.State.RESUMED
        val planner =
            launch(
                client = fakeClient(failVehicles, vehicleCalls) { listOf(ic1, tram9) },
                lifecycleOwner = owner,
            ) {
                OnboardSheet(it, Modifier.fillMaxSize())
            }

        ui.onNode(hasText("Already on board?") and isHeading()).assertIsDisplayed()
        awaitCondition { ui.onAllNodesWithText("Zürich HB").fetchSemanticsNodes().isNotEmpty() }

        ui.onNode(hasText("Vehicles near the map centre") and isHeading()).assertIsDisplayed()
        assertNoNestedClickables()

        // No ambiguous "Details" action; contextual "Trip details: <ride>" is >= 48dp and opens TripInfo.
        ui.onAllNodesWithContentDescription("Details").assertCountEquals(0)
        val detailsNode =
            ui.onNodeWithContentDescription("Trip details: IC 1 · Zürich HB").assertIsDisplayed().fetchSemanticsNode()
        assertTrue(
            "Trip details button must be >= 48dp",
            detailsNode.boundsInRoot.width >= 47.5f && detailsNode.boundsInRoot.height >= 47.5f,
        )
        ui.onNodeWithContentDescription("Trip details: IC 1 · Zürich HB").performClick()
        ui.waitForIdle()
        assertTrue("Trip details button must open Panel.TripInfo", planner.panel is Panel.TripInfo)
        assertNull("Trip details must not select the vehicle as onboard start", planner.onboard)

        // Primary row selects the ride as onboard start without nested clicks.
        ui.runOnIdle { planner.back() }
        ui.onNodeWithText("Wabern").performClick()
        ui.waitForIdle()
        assertNotNull(planner.onboard)
        assertEquals("trip-t9", planner.onboard?.tripId)

        // Filter non-match shows "No results found" + one-tap "Clear" recovery.
        ui.onNode(hasSetTextAction()).performTextInput("zzzz-no-line")
        ui.waitForIdle()
        ui.onNodeWithText("No results found").assertIsDisplayed()
        ui.onNodeWithText("Clear").assertIsDisplayed().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Zürich HB").assertIsDisplayed()

        // Pausing the lifecycle prevents any further live polling.
        val callsBeforeStop = vehicleCalls.get()
        ui.runOnIdle { owner.registry.currentState = Lifecycle.State.CREATED }
        ui.waitForIdle()
        assertEquals(callsBeforeStop, vehicleCalls.get())
    }

    @Test
    fun onboardSheetErrorStateNeverShowsContradictoryEmptyNoticeAndRecoversOnRetry() {
        val failVehicles = AtomicBoolean(true)
        val vehicleCalls = AtomicInteger(0)
        val s3 =
            Vehicle.newBuilder()
                .setTripId("trip-s3")
                .setServiceDate("2026-12-21")
                .setNextSeq(2)
                .setHeadsign("Belp")
                .setNextStop("Bern")
                .setPoint(bernCoord)
                .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("S").setName("3").setOperator("BLS"))
                .build()

        val owner = ControllableLifecycleOwner()
        owner.registry.currentState = Lifecycle.State.RESUMED
        launch(
            client = fakeClient(failVehicles, vehicleCalls) { listOf(s3) },
            lifecycleOwner = owner,
        ) {
            OnboardSheet(it, Modifier.fillMaxSize())
        }

        awaitCondition { ui.onAllNodesWithText("Could not load live vehicles.").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("Could not load live vehicles.").assertIsDisplayed()
        ui.onAllNodesWithText("No vehicles found nearby", substring = true).assertCountEquals(0)

        // Flip backend healthy and tap Retry.
        failVehicles.set(false)
        ui.onNodeWithText("Retry").performClick()
        awaitCondition { ui.onAllNodesWithText("Belp").fetchSemanticsNodes().isNotEmpty() }
        ui.onNodeWithText("Belp").assertIsDisplayed()
        ui.onAllNodesWithText("Could not load live vehicles.").assertCountEquals(0)
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun modelListSupportsCompactRtlFlatRowsAndContextualDepartures() {
        val planner = launch(direction = LayoutDirection.Rtl) { ModelList(it, Modifier.fillMaxSize()) }

        ui.onNode(hasText("3D stations") and isHeading()).assertIsDisplayed()
        awaitCondition { ui.onAllNodesWithText("Bern").fetchSemanticsNodes().isNotEmpty() }
        assertNoNestedClickables()

        // Trailing departures button names the station and has a >= 48dp touch target.
        val depButton = ui.onNode(hasContentDescription("Departures: Bern")).assertIsDisplayed().fetchSemanticsNode()
        assertTrue(
            "Departures button must be >= 48dp",
            depButton.boundsInRoot.width >= 47.5f && depButton.boundsInRoot.height >= 47.5f,
        )
        ui.onNode(hasContentDescription("Departures: Bern")).performClick()
        ui.waitForIdle()
        assertTrue("Departures button must open Panel.Board", planner.panel is Panel.Board)

        // Primary row opens the 3D station view.
        ui.runOnIdle { planner.back() }
        ui.onNodeWithText("Bern").performClick()
        ui.waitForIdle()
        assertTrue("Primary row must open Panel.Station", planner.panel is Panel.Station)

        // Non-matching search shows "No results found" and "Clear" resets it.
        ui.runOnIdle { planner.back() }
        ui.onNode(hasSetTextAction()).performTextInput("not-a-station-xyz")
        ui.waitForIdle()
        ui.onNodeWithText("No results found").assertIsDisplayed()
        ui.onNodeWithText("Clear").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Bern").assertIsDisplayed()
    }

    private fun assertActionBoundsClean(actions: List<Pair<String, Rect>>, viewportWidthPx: Float) {
        for ((name, rect) in actions) {
            assertTrue("$name left must stay within viewport ($rect)", rect.left >= -0.5f)
            assertTrue("$name right must not clip past $viewportWidthPx ($rect)", rect.right <= viewportWidthPx + 0.5f)
            assertTrue("$name height must be >= 48dp ($rect)", rect.height >= 47.5f)
        }
        for (i in actions.indices) {
            for (j in i + 1 until actions.size) {
                val (aName, a) = actions[i]
                val (bName, b) = actions[j]
                val overlaps =
                    a.right > b.left + 0.5f &&
                        b.right > a.left + 0.5f &&
                        a.bottom > b.top + 0.5f &&
                        b.bottom > a.top + 0.5f
                assertFalse("$aName ($a) must not overlap $bName ($b)", overlaps)
            }
        }
    }

    @Test
    fun generalPlaceSheetWrapsAllActionsWithinViewportWithoutClippingOnStandardPhone() {
        val cafe =
            Place.newBuilder()
                .setId("poi:cafe-aare")
                .setName("Café an der Aare")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setCategory("Café")
                .setDetail("Café · Bahnhofplatz 1")
                .setPos(bernCoord)
                .setInfo(
                    PoiInfo.newBuilder()
                        .setOpeningHours("Mo-Fr 08:00-17:00")
                        .setPhone("+41 31 000 00 00")
                        .setWebsite("https://example.org/cafe"),
                )
                .build()

        val planner = launch { PlaceSheet(it, cafe, Modifier.fillMaxSize()) }

        val directions = ui.onNodeWithText("Directions").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val startHere = ui.onNodeWithText("Start here").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val save = ui.onNodeWithContentDescription("Save place").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val share = ui.onNodeWithText("Share").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val call = ui.onNodeWithText("Call").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val website = ui.onNodeWithText("Website").assertIsDisplayed().fetchSemanticsNode().boundsInRoot

        assertActionBoundsClean(
            listOf(
                "Directions" to directions,
                "Start here" to startHere,
                "Save place" to save,
                "Share" to share,
                "Call" to call,
                "Website" to website,
            ),
            viewportWidthPx = 412f,
        )
        assertTrue("Primary Directions must sit at or above Share", directions.top <= share.top + 0.5f)
        val address = ui.onNodeWithText("Bahnhofplatz 1").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Place details must follow the action rows cleanly", address.top >= share.bottom - 1f)

        ui.onNodeWithText("Share").performClick()
        ui.waitForIdle()
        val shared = runBlocking { withTimeout(2_000L) { planner.effects.first() } }
        assertTrue("Share button must emit Effect.Share", shared is Effect.Share && shared.url.isNotBlank())

        ui.onNodeWithText("Directions").performClick()
        ui.waitForIdle()
        assertEquals(cafe.id, planner.destination?.id)
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun generalPlaceSheetSmallPhoneAndLargeTextKeepCoreActionsVisibleAndTappable() {
        val cafe =
            Place.newBuilder()
                .setId("poi:cafe-compact")
                .setName("Café an der Aare")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setCategory("Café")
                .setDetail("Café · Bahnhofplatz 1")
                .setPos(bernCoord)
                .setInfo(
                    PoiInfo.newBuilder()
                        .setOpeningHours("Mo-Fr 08:00-17:00")
                        .setPhone("+41 31 000 00 00")
                        .setWebsite("https://example.org/cafe"),
                )
                .build()

        val planner = launch(fontScale = 1.6f) { PlaceSheet(it, cafe, Modifier.fillMaxSize()) }

        val directions = ui.onNodeWithText("Directions").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val startHere = ui.onNodeWithText("Start here").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val save = ui.onNodeWithContentDescription("Save place").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val share = ui.onNodeWithText("Share").assertIsDisplayed().fetchSemanticsNode().boundsInRoot

        assertActionBoundsClean(
            listOf(
                "Directions" to directions,
                "Start here" to startHere,
                "Save place" to save,
                "Share" to share,
            ),
            viewportWidthPx = 320f,
        )
        assertTrue("Primary Directions must remain first", directions.top <= share.top + 0.5f)
        assertNoNestedClickables()

        // Existing callbacks and single TalkBack announcement remain intact on compact + large text.
        ui.onNodeWithContentDescription("Save place").performClick()
        ui.waitForIdle()
        assertTrue(planner.library.places.any { it.place.id == cafe.id })
        val savedNode = ui.onNodeWithContentDescription("Saved").assertIsDisplayed().fetchSemanticsNode()
        assertEquals(listOf("Saved"), savedNode.config.getOrNull(SemanticsProperties.ContentDescription))
        assertNull(savedNode.config.getOrNull(SemanticsProperties.Text))

        ui.onNodeWithText("Share").performClick()
        ui.waitForIdle()
        val shared = runBlocking { withTimeout(2_000L) { planner.effects.first() } }
        assertTrue("Share button must emit Effect.Share", shared is Effect.Share && shared.url.isNotBlank())

        ui.onNodeWithText("Start here").performClick()
        ui.waitForIdle()
        assertEquals(cafe.id, planner.origin?.id)
    }
}
