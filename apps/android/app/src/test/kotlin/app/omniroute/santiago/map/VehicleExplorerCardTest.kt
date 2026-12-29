package app.omniroute.santiago.map

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.SantiagoTheme
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Basis
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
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
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Offline UI checks. The real card runs with prerecorded feed data and no native map or backend. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleExplorerCardTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private val state = VehicleExplorer()
    private val line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setOperator("BERNMOBIL").setName("9").build()
    private val bern = coord(46.948, 7.44)
    private val park = coord(46.955, 7.446)
    private val now = EngineClock.nowS()
    private val arriving =
        Vehicle.newBuilder()
            .setTripId("A")
            .setServiceDate("2026-12-16")
            .setLine(line)
            .setHeadsign("Wabern")
            .setFrom(park)
            .setTo(bern)
            .setNextSeq(8)
            .setNextStop("Bern, Bahnhof")
            .setDep(now - 120)
            .setArr(now + 180)
            .setBasis(Basis.BASIS_FORECAST)
            .build()
    private val leaving =
        arriving
            .toBuilder()
            .setTripId("B")
            .setHeadsign("Wankdorf Bahnhof")
            .setFrom(bern)
            .setTo(park)
            .setNextStop("Kursaal")
            .build()
    private val live = VehiclesResponse.newBuilder().setT(now).addVehicles(arriving).addVehicles(leaving).build()
    private var opened: VehicleKey? = null
    private var board: Place? = null

    private fun show() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val client = KanteClient()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                MaterialTheme {
                    VehicleExplorerCard(
                        state,
                        client,
                        live,
                        bern,
                        vehicleWindow(bern),
                        bern,
                        { trip, date -> opened = VehicleKey(trip, date) },
                        { board = it },
                    )
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun capture(name: String) {
        val dir = System.getProperty("santiago.uiDir")?.let(::File) ?: return
        dir.mkdirs()
        val image = ui.onRoot().captureToImage().asAndroidBitmap()
        File(dir, "$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test
    fun tappingVehicleThenLinePicksTheApproachingServiceAndReturnsToItsPeers() {
        state.inspect(leaving, now)
        show()
        ui.onNodeWithTag("vehicle-follow").assertIsDisplayed()
        ui.onNodeWithText("Kursaal").assertIsDisplayed()
        capture("vehicle-inspect")
        ui.onNodeWithTag("vehicle-line").performClick()
        ui.onNodeWithTag("vehicle-peer-1").assertIsDisplayed()
        capture("vehicle-line")
        ui.onNodeWithTag("vehicle-nearest").performClick()
        ui.onNodeWithTag("vehicle-end").assertIsDisplayed()
        ui.runOnIdle {
            assertEquals(arriving.key, state.overlay?.key)
            assertTrue(state.following)
        }
        capture("vehicle-follow")
        ui.onNodeWithTag("vehicle-end").performClick()
        ui.onNodeWithTag("vehicle-peer-0").performClick()
        ui.onNodeWithTag("vehicle-trip").performClick()
        ui.runOnIdle {
            assertEquals(leaving.key, opened)
            assertFalse(state.active)
        }
    }

    @Test
    fun tripFallbackAndNextStopOpenTheCorrectDeparturesBoard() {
        val planned = now / 60 * 60 + 120
        val expected = planned + 8 * 60 + 30
        val quay =
            Quay.newBuilder()
                .setStationId("st:Parentch:1:sloid:7000")
                .setStationName("Bern, Bahnhof")
                .setLabel("B")
                .setPos(bern)
        val trip =
            Trip.newBuilder()
                .setLine(line)
                .setHeadsign("Wabern")
                .setTripId("C")
                .setServiceDate(arriving.serviceDate)
                .addCalls(
                    StopCall.newBuilder().setSeq(8).setQuay(quay).setArr(expected).setAimedArr(planned),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setT(now)
                        .setSeq(7)
                        .setNextSeq(8)
                        .setFrom(park)
                        .setTo(bern)
                        .setDep(now - 60)
                        .setArr(expected)
                        .setFrac(.2f)
                        .setBasis(Basis.BASIS_TIMETABLE),
                )
                .build()
        state.followTrip(trip)
        show()
        ui.onNodeWithText("Timetable only").assertIsDisplayed()
        ui.onNodeWithText("+8").assertIsDisplayed()
        ui.runOnIdle { assertEquals(trip, state.overlay?.focus?.trip) }
        ui.onNodeWithTag("vehicle-board").performClick()
        ui.runOnIdle {
            assertEquals(quay.stationId, board?.id)
            assertFalse(state.active)
        }
    }

    @Test
    fun destinationSearchFiltersBeforeRequestingAndReturnsTheSelectedFleet() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val calls = AtomicInteger()
        val client =
            KanteClient(
                http =
                    OkHttpClient.Builder()
                        .addInterceptor { chain ->
                            calls.incrementAndGet()
                            val frame = Buffer()
                            fun write(flag: Int, body: ByteArray) {
                                frame.writeByte(flag).writeInt(body.size).write(body)
                            }
                            write(0, live.toByteArray())
                            write(128, "grpc-status: 0\r\n".toByteArray())
                            Response.Builder()
                                .request(chain.request())
                                .protocol(Protocol.HTTP_2)
                                .code(200)
                                .message("OK")
                                .header("Content-Type", "application/grpc-web+proto")
                                .body(frame.readByteArray().toResponseBody())
                                .build()
                        }
                        .build(),
            )
        val query = mutableStateOf("Kramgasse 9")
        host.get().setContent {
            MaterialTheme {
                VehicleLineResults(
                    query.value,
                    client,
                    bern,
                    vehicleWindow(bern),
                    { line, vehicles, box, t -> state.explore(line, vehicles, box, t) },
                )
            }
        }
        fun waitForRows() {
            ui.mainClock.advanceTimeBy(360L)
            ui.waitUntil(10_000L) {
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                ui.onAllNodesWithTag("vehicle-line-0").fetchSemanticsNodes().isNotEmpty()
            }
        }
        ui.mainClock.advanceTimeBy(360L)
        ui.runOnIdle {
            assertEquals(0, calls.get())
            query.value = "9"
        }
        waitForRows()
        ui.onNodeWithTag("vehicle-line-0").assertIsDisplayed()
        capture("vehicle-search")
        ui.runOnIdle {
            assertEquals(1, calls.get())
            query.value = "S1"
        }
        ui.mainClock.advanceTimeBy(360L)
        ui.waitUntil(10_000L) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            ui.onAllNodesWithText("No matching lines nearby").fetchSemanticsNodes().isNotEmpty()
        }
        ui.runOnIdle {
            assertEquals(2, calls.get())
            query.value = "Tram 9"
        }
        waitForRows()
        ui.onNodeWithTag("vehicle-line-0").performClick()
        ui.runOnIdle {
            assertEquals(2, calls.get())
            assertEquals(line, state.line?.line)
            assertEquals(listOf(leaving, arriving), state.line?.seed?.vehicles)
            assertEquals(now, state.line?.seed?.time)
            assertEquals(lineSearchBox(bern), state.queryBounds(null))
        }
    }

    @Test
    fun wakeTimersSleepUntilRealStateAndMinuteBoundariesInsteadOfEverySecond() {
        val freshFleet = TimedFleet(listOf(arriving), now, received = 10_000L)
        val selected =
            VehicleSelection(
                key = arriving.key,
                line = line,
                headsign = arriving.headsign,
                seed = TimedVehicle(arriving, now, received = 10_000L),
            )

        // Fresh vehicle sleeps until VEHICLE_DIM_MS (45_000 ms + 25 ms cushion), not 1_000 ms
        val firstWake =
            nextVehicleStateWakeMs(
                selection = selected,
                line = null,
                source = freshFleet,
                answer = null,
                elapsedMs = 10_000L,
                nowSec = now.toLong(),
            )
        assertEquals(VEHICLE_DIM_MS + 25L, firstWake)

        // Once dimmed, sleeps until VEHICLE_EXPIRE_MS
        val secondWake =
            nextVehicleStateWakeMs(
                selection = selected,
                line = null,
                source = freshFleet,
                answer = null,
                elapsedMs = 10_000L + VEHICLE_DIM_MS + 100L,
                nowSec = now.toLong() + 46L,
            )
        assertEquals(VEHICLE_EXPIRE_MS - VEHICLE_DIM_MS - 100L + 25L, secondWake)

        // Once expired with no pending hops/legs, returns null (zero idle wakeups)
        val expiredWake =
            nextVehicleStateWakeMs(
                selection = selected,
                line = null,
                source = freshFleet,
                answer = null,
                elapsedMs = 10_000L + VEHICLE_EXPIRE_MS + 500L,
                nowSec = now.toLong() + 130L,
            )
        assertNull(expiredWake)

        // Stop ETA minute boundaries: 180 s remaining -> 3 min, next change in 60 s (not 1 s)
        assertEquals(3L, computeStopEtaMinutes(stopTimeSec = 1_000L, nowSec = 820L))
        assertEquals(60_025L, nextStopEtaWakeMs(stopTimeSec = 1_000L, nowSec = 820L))
        assertEquals(0L, computeStopEtaMinutes(stopTimeSec = 1_000L, nowSec = 1_000L))
        assertEquals(1_025L, nextStopEtaWakeMs(stopTimeSec = 1_000L, nowSec = 1_000L))
        assertNull(computeStopEtaMinutes(stopTimeSec = 1_000L, nowSec = 1_001L))
        assertNull(nextStopEtaWakeMs(stopTimeSec = 1_000L, nowSec = 1_001L))
    }

    @Test
    fun darkRtl13xCardPreserves48dpTargetsAndDeduplicatesOverlayPublishesAcrossCameraMoves() {
        state.inspect(leaving, now)
        val dynamicCenter = mutableStateOf(bern)
        val dynamicBounds = mutableStateOf(vehicleWindow(bern))
        val glassEnabled = mutableStateOf(false)

        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val client = KanteClient()
        host.get().setContent {
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalLayoutDirection provides LayoutDirection.Rtl,
                LocalDensity provides Density(baseDensity.density, fontScale = 1.3f),
                LocalLiquidGlassEnabled provides glassEnabled.value,
            ) {
                MaterialTheme(colorScheme = darkColorScheme()) {
                    VehicleExplorerCard(
                        state = state,
                        client = client,
                        live = live,
                        center = dynamicCenter.value,
                        bounds = dynamicBounds.value,
                        userLocation = bern,
                        onTrip = { trip, date -> opened = VehicleKey(trip, date) },
                        onBoard = { board = it },
                    )
                }
            }
        }
        ui.waitForIdle()

        val initialOverlay = state.overlay
        assertNotNull(initialOverlay)

        // All primary controls meet >= 48dp touch targets at 360dp width, 1.3x font scale, and RTL
        for (tag in listOf("vehicle-follow", "vehicle-close", "vehicle-board", "vehicle-line", "vehicle-trip")) {
            val bounds = ui.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot
            assertTrue("$tag height >= 48dp, got ${bounds.height}", bounds.height >= 47.5f)
            assertTrue("$tag width >= 48dp, got ${bounds.width}", bounds.width >= 47.5f)
        }

        // Simulate camera panning updates while card is open: overlay is not redundantly republished
        repeat(6) { step ->
            val moved = coord(46.948 + step * 0.001, 7.44 + step * 0.001)
            ui.runOnIdle {
                dynamicCenter.value = moved
                dynamicBounds.value = vehicleWindow(moved)
            }
            ui.waitForIdle()
            assertSame(initialOverlay, state.overlay)
        }

        // Toggling Liquid Glass preserves all actions and does not republish overlay
        ui.runOnIdle { glassEnabled.value = true }
        ui.waitForIdle()
        assertSame(initialOverlay, state.overlay)
        ui.onNodeWithTag("vehicle-follow").assertIsDisplayed()
        ui.onNodeWithTag("vehicle-trip").assertIsDisplayed()
    }

    @Test
    fun effectiveTripSchedules45sDimAndOnwardMapVehicleBoundariesWithoutStaleGreen() {
        val wabern = coord(46.935, 7.450)
        val trip =
            Trip.newBuilder()
                .setLine(line)
                .setHeadsign("Wabern")
                .setTripId("T-onward")
                .setServiceDate(arriving.serviceDate)
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(7)
                        .setArr(now - 70)
                        .setDep(now - 60)
                        .setQuay(
                            Quay.newBuilder().setStationId("st:7").setStationName("Kursaal").setPos(park),
                        ),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(8)
                        .setArr(now + 20)
                        .setDep(now + 30)
                        .setQuay(
                            Quay.newBuilder().setStationId("st:8").setStationName("Bern, Bahnhof").setPos(bern),
                        ),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(9)
                        .setArr(now + 120)
                        .setDep(now + 120)
                        .setQuay(
                            Quay.newBuilder().setStationId("st:9").setStationName("Wabern").setPos(wabern),
                        ),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setT(now)
                        .setSeq(7)
                        .setNextSeq(8)
                        .setFrom(park)
                        .setTo(bern)
                        .setDep(now - 60)
                        .setArr(now + 20)
                        .setFrac(0.5f)
                        .setBasis(Basis.BASIS_OBSERVED_STOP),
                )
                .build()
        val mapped = requireNotNull(trip.mapVehicle())
        assertTrue(mapped.hasOnward())

        val timedTrip = TimedTrip(trip, received = 10_000L)
        val selectedFromTrip =
            VehicleSelection(
                key = trip.key,
                line = line,
                headsign = trip.headsign,
                trip = timedTrip,
            )

        // Wakes at the mapVehicle() onward switch boundary (30 s) before 45 s dim
        assertEquals(
            30_025L,
            nextVehicleStateWakeMs(
                selection = selectedFromTrip,
                line = null,
                source = null,
                answer = null,
                elapsedMs = 10_000L,
                nowSec = now.toLong(),
            ),
        )
        assertEquals(
            "Bern, Bahnhof",
            vehicleReport(selectedFromTrip, null, null, false, 39_000L, now.toLong() + 29L).stop?.name,
        )
        assertEquals(
            "Wabern",
            vehicleReport(selectedFromTrip, null, null, false, 40_000L, now.toLong() + 30L).stop?.name,
        )

        // After onward switch, sleeps until 45 s VEHICLE_DIM_MS (not 120 s VEHICLE_EXPIRE_MS)
        assertEquals(
            15_025L,
            nextVehicleStateWakeMs(
                selection = selectedFromTrip,
                line = null,
                source = null,
                answer = null,
                elapsedMs = 40_000L,
                nowSec = now.toLong() + 30L,
            ),
        )
        assertEquals(
            VehicleStatus.OBSERVED,
            vehicleReport(selectedFromTrip, null, null, false, 10_000L + VEHICLE_DIM_MS - 1L, now.toLong() + 44L)
                .status,
        )
        assertEquals(
            VehicleStatus.PAUSED,
            vehicleReport(selectedFromTrip, null, null, false, 10_000L + VEHICLE_DIM_MS, now.toLong() + 45L).status,
        )

        // Same 45 s dim schedule when supplied via fetched answer instead of selection.trip
        val selectedBare = VehicleSelection(key = trip.key, line = line, headsign = trip.headsign)
        assertEquals(
            15_025L,
            nextVehicleStateWakeMs(
                selection = selectedBare,
                line = null,
                source = null,
                answer = timedTrip,
                elapsedMs = 40_000L,
                nowSec = now.toLong() + 30L,
            ),
        )

        // Once dimmed, sleeps until VEHICLE_EXPIRE_MS; once expired, returns null even with onward
        assertEquals(
            VEHICLE_EXPIRE_MS - VEHICLE_DIM_MS - 100L + 25L,
            nextVehicleStateWakeMs(
                selection = selectedFromTrip,
                line = null,
                source = null,
                answer = null,
                elapsedMs = 10_000L + VEHICLE_DIM_MS + 100L,
                nowSec = now.toLong() + 46L,
            ),
        )
        assertNull(
            nextVehicleStateWakeMs(
                selection = selectedFromTrip,
                line = null,
                source = null,
                answer = null,
                elapsedMs = 10_000L + VEHICLE_EXPIRE_MS + 100L,
                nowSec = now.toLong(),
            ),
        )
    }

    @Test
    fun staleSeedCannotReviveAfterLongFreshStreamAndOverlayStripsExpiredState() {
        val initialClock = VehicleCardClock(elapsedMs = 10_000L, nowSec = now.toLong())
        val selected =
            VehicleSelection(
                key = arriving.key,
                line = line,
                headsign = arriving.headsign,
                seed = TimedVehicle(arriving, now, received = 10_000L),
            )

        // After 180 s of fresh live updates, the tracked vehicle disappears from the stream while
        // the timer-driven clock had no dim/expire transitions and remained at 10_000 ms.
        val disappearedFeed = TimedFleet(emptyList(), time = now + 180, received = 190_000L)
        val effective =
            effectiveVehicleCardClock(
                clock = initialClock,
                selection = selected,
                source = disappearedFeed,
            )
        assertEquals(190_000L, effective.elapsedMs)
        assertEquals(now.toLong() + 180L, effective.nowSec)

        val reportAfterDisappearance =
            vehicleReport(
                target = selected,
                live = disappearedFeed,
                fetched = null,
                failed = false,
                elapsedMs = effective.elapsedMs,
                now = effective.nowSec,
            )
        assertEquals(VehicleStatus.PAUSED, reportAfterDisappearance.status)
        assertNull(reportAfterDisappearance.position)

        // Dropping source to null after the high-water floor reached 190 s also cannot revive seed
        val afterSourceNull =
            effectiveVehicleCardClock(
                clock = initialClock,
                sampled = effective,
                selection = selected,
                source = null,
            )
        val reportAfterNull =
            vehicleReport(
                target = selected,
                live = null,
                fetched = null,
                failed = false,
                elapsedMs = afterSourceNull.elapsedMs,
                now = afterSourceNull.nowSec,
            )
        assertEquals(VehicleStatus.PAUSED, reportAfterNull.status)
        assertNull(reportAfterNull.position)

        // Line mode likewise cannot revive a 180 s old line seed when an empty stream arrives
        val lineSelection =
            LineSelection(
                line = line,
                seed = TimedFleet(listOf(arriving), now, received = 10_000L),
                area = vehicleWindow(bern),
            )
        assertTrue(lineReport(lineSelection, disappearedFeed, effective.elapsedMs).vehicles.isEmpty())

        // Overlay publish guard returns same instance when fresh and strips expired focus/line
        val overlay =
            VehicleOverlay(
                line = TimedFleet(listOf(arriving), now, received = 10_000L),
                focus = TimedVehicle(arriving, now, received = 10_000L),
                key = arriving.key,
                following = true,
                still = listOf(bern),
                session = 1L,
            )
        assertSame(overlay, sanitizeVehicleOverlay(overlay, elapsedMs = 20_000L))
        val sanitized = sanitizeVehicleOverlay(overlay, elapsedMs = 10_000L + VEHICLE_EXPIRE_MS)
        assertNull(sanitized.focus)
        assertTrue(sanitized.line?.vehicles.orEmpty().isEmpty())
        assertEquals(overlay.key, sanitized.key)
        assertEquals(overlay.session, sanitized.session)
        assertEquals(overlay.still, sanitized.still)
    }

    @Test
    fun retryBannerDistinguishesTripDetailsFailureWhenTrackingIsHealthyOrUnavailable() {
        assertTrue(isHealthyVehicleTrackingStatus(VehicleStatus.OBSERVED))
        assertTrue(isHealthyVehicleTrackingStatus(VehicleStatus.PREDICTED))
        assertTrue(isHealthyVehicleTrackingStatus(VehicleStatus.APPROXIMATE))
        assertTrue(isHealthyVehicleTrackingStatus(VehicleStatus.TIMETABLE))
        assertFalse(isHealthyVehicleTrackingStatus(VehicleStatus.UNAVAILABLE))
        assertFalse(isHealthyVehicleTrackingStatus(VehicleStatus.PAUSED))
        assertFalse(isHealthyVehicleTrackingStatus(VehicleStatus.MISSING))
        assertEquals("Trip could not be loaded.", vehicleRetryBannerMessageKey())

        val calls = AtomicInteger()
        val failingClient =
            KanteClient(
                http =
                    OkHttpClient.Builder()
                        .addInterceptor {
                            calls.incrementAndGet()
                            throw IOException("offline")
                        }
                        .build(),
            )
        val currentLive = mutableStateOf<VehiclesResponse?>(live)
        val localOnly = mutableStateOf(true)
        state.inspect(leaving, now)

        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides false) {
                MaterialTheme {
                    VehicleExplorerCard(
                        state = state,
                        client = failingClient,
                        live = currentLive.value,
                        center = bern,
                        bounds = vehicleWindow(bern),
                        userLocation = bern,
                        onTrip = { trip, date -> opened = VehicleKey(trip, date) },
                        onBoard = { board = it },
                        localOnly = localOnly.value,
                    )
                }
            }
        }

        fun waitForRetryBanner() {
            ui.waitUntil(10_000L) {
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                ui.onAllNodesWithTag("vehicle-retry").fetchSemanticsNodes().isNotEmpty()
            }
        }

        // An empty local cache cannot send a nearby vehicle ID to the server, even on retry.
        waitForRetryBanner()
        assertEquals(0, calls.get())
        ui.onNodeWithTag("vehicle-retry").performClick()
        ui.waitForIdle()
        assertEquals(0, calls.get())
        ui.runOnIdle { localOnly.value = false }
        ui.waitUntil(10_000L) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            calls.get() > 0
        }
        // Healthy live tracking + failed getTrip: never says "Live updates unavailable"
        waitForRetryBanner()
        ui.onNodeWithText("Estimated position").assertIsDisplayed()
        ui.onNodeWithText("Trip could not be loaded.").assertIsDisplayed()
        assertEquals(0, ui.onAllNodesWithText("Live updates unavailable").fetchSemanticsNodes().size)
        val retryBounds = ui.onNodeWithTag("vehicle-retry").fetchSemanticsNode().boundsInRoot
        assertTrue("retry height >= 48dp, got ${retryBounds.height}", retryBounds.height >= 47.5f)
        assertTrue("retry width >= 48dp, got ${retryBounds.width}", retryBounds.width >= 47.5f)

        // Unavailable live status + failed getTrip: header states unavailable once; banner states trip failure
        val callsBeforeSwitch = calls.get()
        ui.runOnIdle {
            currentLive.value = null
            state.followDeparture("missing-trip", arriving.serviceDate, 8, line, "Wabern")
        }
        ui.waitForIdle()
        ui.waitUntil(10_000L) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            ui.waitForIdle()
            calls.get() > callsBeforeSwitch &&
                ui.onAllNodesWithText("Live updates unavailable").fetchSemanticsNodes().isNotEmpty() &&
                ui.onAllNodesWithTag("vehicle-retry").fetchSemanticsNodes().isNotEmpty()
        }
        assertEquals(1, ui.onAllNodesWithText("Live updates unavailable").fetchSemanticsNodes().size)
        ui.onNodeWithText("Trip could not be loaded.").assertIsDisplayed()

        // Tapping Retry re-issues the getTrip lookup
        val callsBeforeRetry = calls.get()
        ui.onNodeWithTag("vehicle-retry").performClick()
        ui.waitUntil(10_000L) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            ui.waitForIdle()
            calls.get() > callsBeforeRetry
        }
    }

    @Test
    fun focusHeaderAt360dp13xGermanLongBadgePreservesReadableHeadsignAndActionsAcrossThemes() {
        assertTrue(
            shouldStackFocusHeaderActions(
                cardWidthDp = 336f,
                fontScale = 1.3f,
                following = false,
                badgeLabelLength = 5,
                actionLabelLength = "Mitverfolgen".length,
            ),
        )
        assertFalse(
            shouldStackFocusHeaderActions(
                cardWidthDp = 336f,
                fontScale = 1.0f,
                following = false,
                badgeLabelLength = 1,
                actionLabelLength = "Follow".length,
            ),
        )
        assertTrue(
            shouldStackFocusHeaderActions(
                cardWidthDp = 336f,
                fontScale = 1.3f,
                following = true,
                badgeLabelLength = 5,
                actionLabelLength = "Beenden".length,
            ),
        )
        assertTrue(
            shouldStackRetryBanner(cardWidthDp = 336f, fontScale = 1.3f, retryLabelLength = "Erneut versuchen".length),
        )
        assertFalse(shouldStackRetryBanner(cardWidthDp = 336f, fontScale = 1.0f, retryLabelLength = "Retry".length))

        val icLine =
            Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setOperator("SBB").setName("61").build()
        val icTrain =
            arriving
                .toBuilder()
                .setTripId("IC-61-A")
                .setLine(icLine)
                .setHeadsign("Basel SBB / Bern, Wankdorf Bahnhof")
                .setNextStop("Bern, Bahnhof")
                .build()
        val icLive = VehiclesResponse.newBuilder().setT(now).addVehicles(icTrain).build()
        state.inspect(icTrain, now)

        val dark = mutableStateOf(false)
        val glass = mutableStateOf(false)
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val client = KanteClient()
        try {
            host.get().setContent {
                SantiagoTheme(language = "de", dark = dark.value) {
                    val baseDensity = LocalDensity.current
                    CompositionLocalProvider(
                        LocalInspectionMode provides true,
                        LocalDensity provides Density(baseDensity.density, fontScale = 1.3f),
                        LocalLiquidGlassEnabled provides glass.value,
                    ) {
                        VehicleExplorerCard(
                            state = state,
                            client = client,
                            live = icLive,
                            center = bern,
                            bounds = vehicleWindow(bern),
                            userLocation = bern,
                            onTrip = { trip, date -> opened = VehicleKey(trip, date) },
                            onBoard = { board = it },
                            modifier = Modifier.padding(horizontal = 12.dp),
                        )
                    }
                }
            }
            ui.waitForIdle()

            for ((label, isDark, isGlass) in
                listOf(
                    Triple("light", false, false),
                    Triple("dark", true, false),
                    Triple("glass", true, true),
                )) {
                ui.runOnIdle {
                    dark.value = isDark
                    glass.value = isGlass
                }
                ui.waitForIdle()

                ui.onNodeWithText("Mitverfolgen").assertIsDisplayed()
                ui.onNodeWithTag("vehicle-headsign").assertIsDisplayed()
                val headsignBounds = ui.onNodeWithTag("vehicle-headsign").fetchSemanticsNode().boundsInRoot
                assertTrue(
                    "headsign width >= 140dp in $label at 360dp 1.3x DE, got ${headsignBounds.width}",
                    headsignBounds.width >= 140f,
                )
                for (tag in
                    listOf("vehicle-follow", "vehicle-close", "vehicle-board", "vehicle-line", "vehicle-trip")) {
                    ui.onNodeWithTag(tag).assertIsDisplayed()
                    val bounds = ui.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot
                    assertTrue("$tag height >= 48dp in $label, got ${bounds.height}", bounds.height >= 47.5f)
                    assertTrue("$tag width >= 48dp in $label, got ${bounds.width}", bounds.width >= 47.5f)
                }
            }

            // Entering Follow mode keeps headsign readable and End action accessible
            ui.onNodeWithTag("vehicle-follow").performClick()
            ui.waitForIdle()
            ui.onNodeWithTag("vehicle-end").assertIsDisplayed()
            val followHeadsign = ui.onNodeWithTag("vehicle-headsign").fetchSemanticsNode().boundsInRoot
            assertTrue("follow headsign width >= 180dp, got ${followHeadsign.width}", followHeadsign.width >= 180f)
            val endBounds = ui.onNodeWithTag("vehicle-end").fetchSemanticsNode().boundsInRoot
            assertTrue("vehicle-end height >= 48dp, got ${endBounds.height}", endBounds.height >= 47.5f)
        } finally {
            AppLocalization.setLanguage(host.get(), "en")
        }
    }
}
