package app.omniroute.santiago.map

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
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
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

/** Offline UI checks. The real card runs with prerecorded feed data and no native map or backend. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleExplorerCardTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private val state = VehicleExplorer()
    private val line = Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setOperator("BERNMOBIL")
        .setName("9").build()
    private val bern = coord(46.948, 7.44)
    private val park = coord(46.955, 7.446)
    private val now = EngineClock.nowS()
    private val arriving = Vehicle.newBuilder().setTripId("A").setServiceDate("2026-12-16").setLine(line)
        .setHeadsign("Wabern").setFrom(park).setTo(bern).setNextSeq(8).setNextStop("Bern, Bahnhof")
        .setDep(now - 120).setArr(now + 180).setBasis(Basis.BASIS_FORECAST).build()
    private val leaving = arriving.toBuilder().setTripId("B").setHeadsign("Wankdorf Bahnhof")
        .setFrom(bern).setTo(park).setNextStop("Kursaal").build()
    private val live = VehiclesResponse.newBuilder().setT(now).addVehicles(arriving).addVehicles(leaving).build()
    private var opened: VehicleKey? = null
    private var board: Place? = null

    private fun show() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val client = KanteClient()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                MaterialTheme {
                    VehicleExplorerCard(state, client, live, bern, vehicleWindow(bern), bern,
                        { trip, date -> opened = VehicleKey(trip, date) }, { board = it })
                }
            }
        }
        ui.waitForIdle()
    }

    @After fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun capture(name: String) {
        val dir = System.getProperty("santiago.uiDir")?.let(::File) ?: return
        dir.mkdirs()
        val image = ui.onRoot().captureToImage().asAndroidBitmap()
        File(dir, "$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test fun tappingVehicleThenLinePicksTheApproachingServiceAndReturnsToItsPeers() {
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

    @Test fun tripFallbackAndNextStopOpenTheCorrectDeparturesBoard() {
        val quay = Quay.newBuilder().setStationId("st:Parentch:1:sloid:7000").setStationName("Bern, Bahnhof")
            .setLabel("B").setPos(bern)
        val trip = Trip.newBuilder().setLine(line).setHeadsign("Wabern").setTripId("C")
            .setServiceDate(arriving.serviceDate).addCalls(StopCall.newBuilder().setSeq(8)
                .setQuay(quay).setArr(now + 240).setAimedArr(now + 120))
            .setPosition(Position.newBuilder().setState(PositionState.POSITION_STATE_BETWEEN)
                .setT(now).setSeq(7).setNextSeq(8).setFrom(park).setTo(bern).setDep(now - 60)
                .setArr(now + 240).setFrac(.2f).setBasis(Basis.BASIS_TIMETABLE)).build()
        state.followTrip(trip)
        show()
        ui.onNodeWithText("Timetable only").assertIsDisplayed()
        ui.runOnIdle { assertEquals(trip, state.overlay?.focus?.trip) }
        ui.onNodeWithTag("vehicle-board").performClick()
        ui.runOnIdle {
            assertEquals(quay.stationId, board?.id)
            assertFalse(state.active)
        }
    }

    @Test fun destinationSearchFiltersBeforeRequestingAndReturnsTheSelectedFleet() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val calls = AtomicInteger()
        val client = KanteClient(http = OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet()
            val frame = Buffer()
            fun write(flag: Int, body: ByteArray) {
                frame.writeByte(flag).writeInt(body.size).write(body)
            }
            write(0, live.toByteArray())
            write(128, "grpc-status: 0\r\n".toByteArray())
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_2).code(200).message("OK")
                .header("Content-Type", "application/grpc-web+proto").body(frame.readByteArray().toResponseBody()).build()
        }.build())
        val query = mutableStateOf("Kramgasse 9")
        host.get().setContent {
            MaterialTheme {
                VehicleLineResults(query.value, client, bern, vehicleWindow(bern),
                    { line, vehicles, box, t -> state.explore(line, vehicles, box, t) })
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
}
