package app.omniroute.santiago.map

import android.view.MotionEvent
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.coord
import kante.v1.Place
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

class PinPlacementTest {
    private val none = FloatArray(8)

    private fun place(
        vararg points: Float,
        zoom: Double = 15.0,
        width: Int = 1000,
        height: Int = 1000,
        labelW: FloatArray = none,
        labelH: FloatArray = none,
        tilt: Double = 0.0,
        selectedFirst: Boolean = false,
    ) =
        PinPlacement().also {
            val px = DoubleArray(points.size) { i -> points[i].toDouble() }
            it.place(points.size / 2, px, labelW, labelH, zoom, tilt, height / 2f, width, height, 1f, selectedFirst)
        }

    @Test
    fun curvesMatchTheCommunityPinLayer() {
        assertEquals(0.65f, PinMetrics.iconScale(10.0), 1e-6f)
        assertEquals(0.65f, PinMetrics.iconScale(12.5), 1e-6f)
        assertEquals(0.8125f, PinMetrics.iconScale(17.0), 1e-6f)
        assertEquals(0.8125f, PinMetrics.iconScale(20.0), 1e-6f)
        assertEquals(16f, PinMetrics.iconPadding(12.0), 1e-6f)
        assertEquals(12f, PinMetrics.iconPadding(15.0), 1e-6f)
        assertEquals(8f, PinMetrics.iconPadding(17.0), 1e-6f)
        assertEquals(3f, PinMetrics.iconPadding(18.5), 1e-6f)
        assertEquals(1f, PinMetrics.perspective(900f, 500f, 1000, 0.0), 0f)
        assertTrue(PinMetrics.perspective(900f, 500f, 1000, 60.0) > 1f)
        assertTrue(PinMetrics.perspective(100f, 500f, 1000, 60.0) < 1f)
    }

    @Test
    fun lowerSortKeyWinsACollisionAndKeepsTheSpotAfterwards() {
        val p = place(500f, 500f, 510f, 505f, 800f, 500f)
        assertTrue(p.visible[0])
        assertFalse(p.placed[1])
        assertTrue(p.visible[2])
    }

    @Test
    fun paddingShrinksWithZoomSoNeighboursAppearAsYouZoomIn() {
        // z13: (32·0.65/2 + 16)·2 ≈ 52.8 px between centres; z18.5: (13 + 3)·2 = 32 px.
        assertFalse(place(500f, 500f, 545f, 500f, zoom = 13.0).placed[1])
        assertTrue(place(500f, 500f, 554f, 500f, zoom = 13.0).placed[1])
        assertTrue(place(500f, 500f, 545f, 500f, zoom = 18.5).placed[1])
        assertFalse(place(500f, 500f, 530f, 500f, zoom = 18.5).placed[1])
    }

    @Test
    fun labelsShowFromZoom18AndDropBeforeTheirIcon() {
        val w = floatArrayOf(80f, 80f)
        val h = floatArrayOf(14f, 14f)
        assertFalse(place(500f, 500f, zoom = 17.9, labelW = w, labelH = h).labeled[0])
        assertTrue(place(500f, 500f, zoom = 18.0, labelW = w, labelH = h).labeled[0])
        // A label placed first blocks a later icon, as in MapLibre's collision index…
        val p = place(300f, 500f, 500f, 540f, zoom = 18.5, labelW = floatArrayOf(400f, 0f), labelH = h)
        assertTrue(p.labeled[0])
        assertFalse(p.placed[1])
        // …while a later pin's label yields to an earlier icon and its own icon stays.
        val q = place(500f, 540f, 500f, 500f, zoom = 18.5, labelW = floatArrayOf(0f, 80f), labelH = h)
        assertTrue(q.placed[1])
        assertFalse(q.labeled[1])
    }

    @Test
    fun edgePinsAreDrawnHitAndStillPushNeighboursFromJustOffScreen() {
        val p = place(-5f, 500f, -20f, 800f, 20f, 800f, -400f, 200f, 20f, 200f, zoom = 15.0)
        assertTrue(p.visible[0])
        assertEquals(0, p.hit(2f, 500f, 0f))
        // Just past the edge: placed (it blocks the pin beside it) but neither drawn nor hit.
        assertTrue(p.placed[1])
        assertFalse(p.visible[1])
        assertFalse(p.placed[2])
        assertEquals(-1, p.hit(-20f, 800f, 30f))
        // Far outside the collision grid: ignored, so the pin beside it shows.
        assertFalse(p.placed[3])
        assertTrue(p.visible[4])
    }

    @Test
    fun hitIsTheRoundIconNearestCentreOnTopAndHonoursPadding() {
        val p = place(500f, 500f, 600f, 500f, zoom = 17.0) // radius 13 px
        assertEquals(0, p.hit(512f, 500f, 0f))
        assertEquals(-1, p.hit(509.5f, 509.5f, 0f)) // inside the square, outside the circle
        assertEquals(-1, p.hit(515f, 500f, 0f))
        assertEquals(0, p.hit(515f, 500f, 4f))
        assertEquals(1, p.hit(560f, 500f, 40f))
        assertEquals(0, p.hit(549f, 500f, 40f))
        assertEquals(-1, p.hit(550f, 600f, 10f))
    }

    @Test
    fun aTieUnderTheFingerGoesToThePinOnTopWhichIsTheSelectedOne() {
        // z18.5: icons 13 px in radius, 32 px boxes, so pins 60 px apart both show.
        assertEquals(1, place(470f, 500f, 530f, 500f, zoom = 18.5).hit(500f, 500f, 20f))
        val p = place(470f, 500f, 530f, 500f, zoom = 18.5, selectedFirst = true)
        assertEquals(0, p.hit(500f, 500f, 20f))
        assertEquals(1, p.hit(525f, 500f, 20f))
        // The selected pin still keeps a neighbour it covers off the map.
        assertFalse(place(500f, 500f, 520f, 500f, zoom = 18.5, selectedFirst = true).placed[1])
    }

    @Test
    fun hitCoversTheShownLabel() {
        val p = place(500f, 500f, zoom = 18.5, labelW = floatArrayOf(90f), labelH = floatArrayOf(28f))
        assertEquals(0, p.hit(540f, 530f, 0f)) // under the icon, in the label
        assertEquals(-1, p.hit(550f, 530f, 0f))
    }

    @Test
    fun tiltGrowsNearPinsAndHidesPinsPastTheHorizon() {
        val p = place(500f, 950f, 500f, 50f, zoom = 17.0, tilt = 60.0)
        assertTrue(p.scale[0] > 1f && p.scale[1] < 1f)
        assertTrue(p.hit(500f + 13f * p.scale[0] - 0.5f, 950f, 0f) == 0)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PlaceMarkersViewTest {
    private class Queue : CoroutineDispatcher() {
        val tasks = ArrayDeque<Runnable>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            tasks.add(block)
        }

        fun drain() {
            while (tasks.isNotEmpty()) tasks.removeFirst().run()
        }
    }

    private val queue = Queue()
    private val view =
        PlaceMarkers(ApplicationProvider.getApplicationContext(), CoroutineScope(Dispatchers.Unconfined), queue).apply {
            setViewportSize(1000, 1000)
        }
    private val dp =
        ApplicationProvider.getApplicationContext<android.content.Context>().resources.displayMetrics.density

    // 1e-4° → 10 px, around 46.95 / 7.44, north up.
    private fun at(x: Float, y: Float) = coord(46.95 - y / 1e5, 7.44 + x / 1e5)

    private val flat: (DoubleArray, DoubleArray) -> Unit = { c, out ->
        for (i in 0 until c.size / 2) {
            out[i * 2] = (c[i * 2 + 1] - 7.44) * 1e5
            out[i * 2 + 1] = (46.95 - c[i * 2]) * 1e5
        }
    }

    private fun event(id: String, x: Float, y: Float, name: String = "Meal $id", icon: String = "food") =
        Place.newBuilder().setId("ev:$id").setName(name).setIcon(icon).setPos(at(x, y)).build()

    private fun load(places: List<Place>, selected: Place? = null, zoom: Double = 17.0) {
        view.setPlaces(places, selected)
        queue.drain()
        view.onCamera(zoom, 0.0, 500f, flat)
    }

    @Test
    fun pressHighlightsOnContactAndClearsForTapPanPinchCancelAndListChange() {
        val pin = event("a", 200f, 200f)
        load(listOf(pin))
        fun send(action: Int, x: Float = 200f) {
            val event = MotionEvent.obtain(0, 1, action, x, 200f, 0)
            try {
                view.onTouchFeedback(event)
            } finally {
                event.recycle()
            }
        }
        for (action in listOf(MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_DOWN)) {
            send(MotionEvent.ACTION_DOWN)
            assertSame(pin, view.pressedPlace)
            val halo = JSONObject(view.currentPressGeoJson).getJSONArray("features")
            assertEquals(1, halo.length())
            send(action)
            assertNull(view.pressedPlace)
            assertEquals(0, JSONObject(view.currentPressGeoJson).getJSONArray("features").length())
            assertSame(pin, view.hit(200f, 200f))
        }
        send(MotionEvent.ACTION_DOWN)
        send(MotionEvent.ACTION_MOVE, 450f)
        send(MotionEvent.ACTION_MOVE)
        assertNull(view.pressedPlace)
        send(MotionEvent.ACTION_DOWN)
        load(emptyList())
        assertNull(view.pressedPlace)
    }

    @Test
    fun hitReturnsTheActualPlaceAndIgnoresOtherPlaces() {
        val a = event("a", 200f, 200f)
        val b = event("b", 600f, 600f)
        val station = Place.newBuilder().setId("8507000").setName("Bern").setPos(at(400f, 400f)).build()
        load(listOf(a, station, b))
        assertEquals(2, view.pinCount)
        assertSame(a, view.hit(200f, 200f))
        assertSame(b, view.hit(600f + 5 * dp, 600f))
        assertNull(view.hit(400f, 400f))
        assertNull(view.hit(200f, 200f + 40 * dp))
    }

    @Test
    fun overlappingPinsKeepTheFirstByIndexAndTheSelectedHasItsOwnIndex() {
        val first = event("1", 500f, 500f)
        val second = event("2", 500f + 4 * dp, 500f)
        load(listOf(first, second))
        assertEquals(1, view.visibleCount)
        assertSame(first, view.hit(500f + 4 * dp, 500f))
        // An unlisted selection is emitted with index −1 and goes first, like placeShapes.
        val chosen = event("3", 500f + 2 * dp, 500f)
        load(listOf(first, second), selected = chosen)
        assertSame(chosen, view.hit(500f, 500f))
    }

    @Test
    fun aListedSelectionIsAlwaysShownAndHidesTheEarlierPinItCovers() {
        val first = event("1", 500f, 500f)
        val second = event("2", 500f + 4 * dp, 500f)
        load(listOf(first, second), selected = second)
        assertEquals(1, view.visibleCount)
        assertSame(second, view.hit(500f, 500f))
        assertSame(second, view.hit(500f + 4 * dp, 500f))
    }

    @Test
    fun cullsOutsideTheViewportAndReplacesOnCameraMove() {
        load(listOf(event("in", 500f, 500f), event("out", 3000f, 500f)))
        assertEquals(1, view.visibleCount)
        view.onCamera(17.0, 0.0, 500f) { c, out ->
            flat(c, out)
            for (i in 0 until out.size / 2) out[i * 2] -= 2500.0
        }
        assertEquals(1, view.visibleCount)
        assertEquals("ev:out", view.hit(500f, 500f)?.id)
    }

    @Test
    fun keepsThePreviousPinsUntilTheNewSetIsReady() {
        val old = event("old", 500f, 500f)
        load(listOf(old))
        view.setPlaces(listOf(event("new", 700f, 700f)))
        assertSame(old, view.hit(500f, 500f))
        queue.drain()
        assertNull(view.hit(500f, 500f))
        assertEquals("ev:new", view.hit(700f, 700f)?.id)
    }

    @Test
    fun selectsAtTheRenderedCentreAndDoesNotLeakIntoSearch() {
        val old = event("old", 500f, 500f)
        load(listOf(old))
        var clicks = 0
        assertTrue(
            view.select(
                506f,
                501f,
                10f,
                show = { place, x, y ->
                    assertSame(old, place)
                    assertEquals(500f, x, 0.2f)
                    assertEquals(500f, y, 0.2f)
                    clicks++
                },
            ),
        )
        assertEquals(1, clicks)
        view.setPlaces(listOf(event("new", 600f, 600f)))
        view.setPlaces(emptyList())
        assertNull(view.hit(500f, 500f))
        queue.drain()
        assertNull(view.hit(600f, 600f))
        assertEquals(0, view.visibleCount)
    }

    @Test
    fun emitsGeoJsonInBothThemesWithRtlLabelsAndReleases() {
        val rtl = event("1", 300f, 300f, "מטבח קהילתי ליד התחנה")
        val cafe = event("2", 700f, 700f, "Language café", "language")
        load(listOf(rtl, cafe), selected = cafe, zoom = 18.5)
        val features = JSONObject(view.currentGeoJson).getJSONArray("features")
        assertEquals(2, features.length())
        // The selected pin comes first, as its own layer is placed before the others.
        val first = features.getJSONObject(0).getJSONObject("properties")
        val second = features.getJSONObject(1).getJSONObject("properties")
        assertEquals("Language café", first.getString("label"))
        assertTrue(first.getBoolean("selected"))
        assertEquals("מטבח קהילתי ליד התחנה", second.getString("label"))
        assertFalse(second.getBoolean("selected"))
        assertTrue(second.getString("icon").startsWith("cpin-"))
        view.dark = true
        view.onLowMemory()
        assertEquals(2, view.visibleCount)
        view.release()
        assertEquals(0, view.pinCount)
        assertEquals(EMPTY_FEATURES, view.currentGeoJson)
        assertNull(view.hit(300f, 300f))
    }
}
