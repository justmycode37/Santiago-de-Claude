package app.omniroute.santiago.ui

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.*
import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import com.google.protobuf.MessageLite
import java.io.File
import java.time.LocalDate
import kante.v1.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Exercises the actual Compose launcher offline. Inspection mode omits the native
 * MapLibre GL surface only. Kante replies are real protobuf frames at OkHttp's
 * boundary. These tests need neither a camera nor a running Android device.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PlannerUiTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private val requests = java.util.concurrent.CopyOnWriteArrayList<PlanRequest>()
    private val bern = station("Bern", "7000", 46.9487, 7.4392)
    private val zurich = station("Zürich HB", "3000", 47.3782, 8.5402)

    private fun station(name: String, id: String, lat: Double, lon: Double): Place =
        Place.newBuilder().setName(name).setId("st:Parentch:1:sloid:$id").setPos(coord(lat, lon))
            .setKind(PlaceKind.PLACE_KIND_STATION).addModes(Mode.MODE_RAIL).build()

    private fun offer(): PlanResponse {
        val seconds = (System.currentTimeMillis() / 1000).toInt()
        fun quay(p: Place, label: String) = Quay.newBuilder().setStationName(p.name).setStationId(p.id)
            .setId(p.id.removePrefix("st:Parent") + ":0:" + label).setPos(p.pos).setLabel(label)
        val leg = ride("test-ic", seconds + 900 - T, seconds + 4300 - T) {
            setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
            setHeadsign("St. Gallen")
            setServiceDate(LocalDate.now(swissZone).toString())
            setFrom(from.toBuilder().setQuay(quay(bern, "7")))
            setTo(to.toBuilder().setQuay(quay(zurich, "12")))
        }
        return PlanResponse.newBuilder().setFrom(bern).setTo(zurich).addJourneys(trip("trip-1", leg)).build()
    }

    private fun api() = KanteClient(http = OkHttpClient.Builder().addInterceptor { chain ->
        val req = chain.request()
        val body: MessageLite = when (val name = req.url.pathSegments.last()) {
            "Search" -> {
                val b = Buffer()
                req.body!!.writeTo(b)
                b.skip(5)
                val text = SearchRequest.parseFrom(b.readByteArray()).q
                SearchResponse.newBuilder().addResults(if (text.startsWith("Ber")) bern else zurich).build()
            }
            "Plan" -> {
                val b = Buffer()
                req.body!!.writeTo(b)
                b.skip(5)
                requests += PlanRequest.parseFrom(b.readByteArray())
                offer()
            }
            "Departures" -> DeparturesResponse.newBuilder().setStation(bern).build()
            else -> throw java.io.IOException("Offline test has no fixture for $name")
        }
        val frame = Buffer()
        fun emit(flag: Int, data: ByteArray) { frame.writeByte(flag).writeInt(data.size).write(data) }
        emit(0, body.toByteArray())
        emit(128, "grpc-status: 0\r\n".toByteArray())
        Response.Builder().request(req).protocol(Protocol.HTTP_2).code(200).message("OK")
            .header("Content-Type", "application/grpc-web+proto").body(frame.readByteArray().toResponseBody()).build()
    }.build())

    @Before fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        model = Planner(activity.application, api())
        model.ready = true
        model.settings.completeIntro()
        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(model.settings.language, model.settings.theme == "dark") {
                    Santiago(model, model.settings.theme == "dark")
                }
            }
        }
        ui.waitForIdle()
    }

    @After fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun screenshot(name: String) {
        val dest = System.getProperty("santiago.uiDir")?.let(::File) ?: return
        dest.mkdirs()
        val bitmap = ui.onRoot().captureToImage().asAndroidBitmap()
        File(dest, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun awaitPlan() {
        ui.waitUntil(12_000) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            model.plan != null || model.planError != null
        }
        ui.runOnIdle { assertNull(model.planError) }
    }

    @Test fun accessibilityChangesReplaceTheCurrentPlanEvenThroughSettings() {
        ui.runOnIdle { model.origin = bern; model.choose(zurich) }
        awaitPlan()
        assertFalse(requests.last().options.wheelchair)
        ui.runOnIdle { model.push(Panel.Menu); model.push(Panel.Settings) }
        ui.onNodeWithText("Walking and accessibility").performClick()
        ui.onNodeWithText("Wheelchair").performScrollTo().performClick()
        ui.onNodeWithText("Show journey").performClick()
        awaitPlan()
        assertTrue(requests.last().options.wheelchair)
        assertEquals(Stairs.STAIRS_NEVER, requests.last().options.stairs)
        ui.runOnIdle {
            assertEquals(listOf(Panel.Results), model.stack.toList())
            model.push(Panel.Settings)
            model.settings.reset()
            model.back()
        }
        awaitPlan()
        assertFalse(requests.last().options.wheelchair)
    }

    @Test fun shortcutsDiscardOldTimeStartAndOpenRoleEditor() {
        ui.runOnIdle {
            model.library.savePlace(zurich, "work")
            model.library.remember(zurich, bern)
            val recent = model.library.recents.single()
            model.time = 1_900_000_000
            model.arriveBy = true
            model.origin = zurich
            model.search(false, role = "home")
            model.launchShortcut("recent", recent.id)
            assertEquals(Panel.Results, model.panel)
            assertNull(model.time)
            assertFalse(model.arriveBy)
            assertTrue(model.library.places.none { it.role == "home" })
        }
        awaitPlan()
        assertEquals(bern.id, requests.last().from.id)
        assertEquals(zurich.id, requests.last().to.id)
        ui.runOnIdle {
            model.time = 1_900_000_000
            model.launchShortcut("work")
            assertNull(model.time)
            assertNull(model.origin)
            assertNull(model.onboard)
            assertEquals(zurich, model.destination)
            model.resetRoute()
            model.settings.update(model.settings.prefs.copy(searchHistory = false))
            model.push(Panel.Saved)
        }
        ui.onNodeWithText("Search history").assertDoesNotExist()
    }

    @Test fun launchAndMenu() {
        ui.onNodeWithText("Search places").assertIsDisplayed()
        ui.onNodeWithText("Your location").assertIsDisplayed()
        screenshot("home")
        ui.onNodeWithContentDescription("Menu").performClick()
        ui.onNodeWithText("Satellite").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
        screenshot("menu")
        ui.onNodeWithContentDescription("Settings").performClick()
        ui.onNodeWithText("Dark").performClick()
        ui.runOnIdle { assertEquals("dark", model.settings.theme) }
        screenshot("settings-dark")
        ui.onNodeWithText("Walking and accessibility").performClick()
        ui.onNodeWithText("Wheelchair").performScrollTo().performClick()
        ui.onNodeWithText("Done").performClick()
        ui.runOnIdle {
            assertTrue(model.settings.prefs.wheelchair)
            assertEquals(Stairs.STAIRS_NEVER, model.settings.prefs.options().stairs)
        }
    }

    @Test fun journeyFromTwoSearchesIsSavedAndRestored() {
        fun find(label: String, query: String, choice: String) {
            ui.onNodeWithText(label).performClick()
            ui.onNode(hasSetTextAction()).performTextInput(query)
            ui.waitUntil(12_000) { model.searchReply?.items?.any { it.name == choice } == true }
            ui.onAllNodesWithText(choice).onFirst().performClick()
            ui.waitForIdle()
        }
        find("Your location", "Ber", "Bern")
        ui.runOnIdle { assertEquals("Bern", model.origin?.name) }
        find("Search places", "Züri", "Zürich HB")
        ui.runOnIdle {
            assertEquals("Zürich HB", model.destination?.name)
            assertEquals(Panel.Results, model.panel)
        }
        awaitPlan()
        ui.runOnIdle { assertNull(model.planError); assertEquals("trip-1", model.active!!.id) }
        screenshot("results")
        ui.onAllNodesWithText("IC 1", substring = true, useUnmergedTree = true).onLast().performClick()
        ui.waitUntil(3000) { model.panel == Panel.Details }
        ui.onNodeWithText("Start").assertIsDisplayed()
        screenshot("details")
        ui.onNodeWithContentDescription("Save journey").performClick()
        ui.runOnIdle {
            model.library.load()
            assertEquals(1, model.library.trips.size)
            assertEquals(zurich.name, model.library.trips.single().share.to.title)
            assertTrue(model.back())
            assertEquals(Panel.Results, model.panel)
        }
    }

    @Test fun switchesAndFavoritesPersist() {
        ui.onNodeWithText("Add-ons").performClick()
        ui.onNodeWithText("3D stations").performClick()
        ui.onNodeWithText("AR camera").performClick()
        screenshot("addons")
        ui.runOnIdle {
            model.settings.load()
            assertEquals(true, model.settings.addons["station-3d"])
            assertEquals(true, model.settings.addons["ar"])
            assertTrue(model.back())
            assertTrue(model.library.savePlace(bern, "home"))
            assertTrue(model.library.savePlace(zurich, "fav", "A local nickname"))
            model.library.load()
        }
        ui.onNodeWithText("Saved").performClick()
        ui.onNodeWithText("Home").assertIsDisplayed()
        ui.onNodeWithText("A local nickname").assertIsDisplayed()
        screenshot("saved")
        ui.onNodeWithText("A local nickname").performClick()
        ui.runOnIdle { assertEquals(zurich, model.destination?.toBuilder()?.clearIcon()?.clearDetail()
            ?.clearModes()?.addModes(Mode.MODE_RAIL)?.build()) }
    }
}
