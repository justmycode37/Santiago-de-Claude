package app.omniroute.santiago.search

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.localClient
import app.omniroute.santiago.ui.PhoneExperienceFixtures
import app.omniroute.santiago.ui.mountPhoneExperience
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CategoryPlaceScopeTest {
    @get:Rule val sharedRules = SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun tappingMapKeepsTheTownFromTheQuery() {
        val zurich = coord(47.3769, 8.5417)
        val bern = coord(46.9480, 7.4474)
        val requests = CopyOnWriteArrayList<SearchRequest>()
        val closed = AtomicInteger(3)
        val client = localClient { method, bytes ->
            if (method != "Search") throw IOException("Unused request")
            val request = SearchRequest.parseFrom(bytes)
            requests += request
            val response = SearchResponse.newBuilder()
            if (request.tagsCount == 0 && request.q.equals("Bern", ignoreCase = true)) {
                response.addResults(Place.newBuilder().setName("Bern").setId("st:8507000").setPos(bern))
            } else if (request.tagsCount > 0) {
                val city = if (request.near == bern) "Bern" else "Zurich"
                for (i in 1..3) {
                    response.addResults(
                        Place.newBuilder()
                            .setId("poi:$city:$i")
                            .setName("Restaurant $city $i")
                            .setCategory("Restaurant")
                            .setTag("amenity:restaurant")
                            .setKind(PlaceKind.PLACE_KIND_POI)
                            .setInfo(
                                PoiInfo.newBuilder().setOpeningHours(if (i == closed.get()) "Mo-Su,PH off" else "24/7"),
                            )
                            .setPos(request.near),
                    )
                }
            }
            response.build()
        }
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val model = Planner(host.get().application, client)
        model.ready = true
        model.settings.completeIntro()
        model.center = zurich
        mountPhoneExperience(host.get(), ui, model)
        ui.runOnIdle { model.search(start = false) }
        ui.onNode(hasSetTextAction()).performTextInput("restaurants in Bern open now")
        fun settle() {
            ui.waitUntil(12_000) {
                shadowOf(Looper.getMainLooper()).idle()
                model.searchReply?.items?.size == 2 && !model.searchWaiting
            }
            ui.waitForIdle()
        }
        settle()
        assertEquals(bern, model.searchReply?.around?.pos)
        requests.clear()
        ui.onNodeWithText("See 2 places on the map").assertIsDisplayed().performClick()
        ui.waitForIdle()
        settle()
        assertEquals("Restaurants", model.category?.label)
        assertEquals(bern, model.searchReply?.around?.pos)
        assertEquals(setOf("poi:Bern:1", "poi:Bern:2"), model.pins.map { it.id }.toSet())
        assertEquals(true, model.searchReply?.openNow)
        assertTrue("Opening the map should reuse the answer", requests.isEmpty())

        // Leaving for a station and coming back needs a fresh answer, including which places are open.
        ui.runOnIdle { model.show(PhoneExperienceFixtures.bern) }
        ui.waitForIdle()
        closed.set(1)
        ui.runOnIdle { host.get().onBackPressedDispatcher.onBackPressed() }
        ui.waitUntil(12_000) {
            shadowOf(Looper.getMainLooper()).idle()
            requests.any { it.tagsCount > 0 } && !model.searchWaiting && !model.searchBusy
        }
        assertEquals(setOf("poi:Bern:2", "poi:Bern:3"), model.pins.map { it.id }.toSet())
        assertFalse(requests.any { it.tagsCount > 0 && it.near == zurich })
    }
}
