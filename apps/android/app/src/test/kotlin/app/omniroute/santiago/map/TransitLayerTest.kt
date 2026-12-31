package app.omniroute.santiago.map

import android.content.Context
import android.graphics.PointF
import android.view.MotionEvent
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlaceRef
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What Android does with the engine's answers. Which names show and what a finger reaches is tested in Rust. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class TransitLayerTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private val said = mutableListOf<Pair<String, JSONObject>>()
    private val done = mutableListOf<String>()
    private var hit: String? = null
    private val layer =
        TransitLayer(
            ApplicationProvider.getApplicationContext<Context>(),
            CoroutineScope(Job().apply { cancel() }),
            update = { channel, json -> said += channel to JSONObject(json) },
            pick = { _, _, _ -> hit },
            translate = { if (it == "Dropped pin") "Gesetzte Stecknadel" else it },
        )
    private val bern = coord(46.948, 7.439)
    private val end = Place.newBuilder().setId("home").setName("Home").setPos(bern).build()

    private fun frame(
        top: Dp = 0.dp,
        bottom: Dp = 0.dp,
        places: List<Place> = emptyList(),
        language: String = "en",
        popup: MapPopup = MapPopup(),
        attribution: Boolean = false,
        credit: IntSize = IntSize.Zero,
        hiking: Boolean = false,
        onBaseStop: ((String, Coord) -> Unit)? = { id, _ -> done += "board $id" },
        journey: Journey? = null,
        vias: List<Via> = emptyList(),
        follow: FollowState? = null,
    ) =
        MapFrame(
            dark = false,
            satellite = false,
            origin = null,
            destination = end,
            route = RouteInput(journey, null, false, null, SignText()),
            userLocation = null,
            heading = null,
            vehicles = emptyList(),
            places = places,
            selectedPlace = null,
            platform = null,
            camera = null,
            topInset = top,
            bottomInset = bottom,
            trails = emptyList(),
            vehicleTime = null,
            rotateGestures = true,
            buildings = false,
            hiking = hiking,
            stations3d = false,
            relief = false,
            accuracy = null,
            error = "",
            onTap = {},
            onPlace = { done += "place ${it.id}" },
            onVehicle = {},
            onViewport = { _, _ -> },
            onGesture = { done += "gesture" },
            onFailure = {},
            onLongPress = {},
            onMapReady = {},
            onCameraChanged = { _, _, _, _ -> },
            onPlatform = { place, ref -> done += "platform ${place.id} $ref" },
            onPinMove = { pin, _ -> done += "moved $pin" },
            vias = vias,
            follow = follow,
            onStationCredits = {},
            explorer = null,
            overlay = null,
            popup = popup,
            language = language,
            onBaseStop = onBaseStop,
            showAttribution = attribution,
            creditSize = credit,
        )

    private fun last(channel: String) = said.last { it.first == "transit.$channel" }.second.get(channel)

    private fun mark(kind: String, station: Boolean = false, id: String = "8507000", movable: Boolean = false) =
        """{"kind":"$kind","id":"$id","at":[7.439,46.948],"name":"Bern","platform":"${if (station) "" else "7"}",""" +
            """"edge":${if (station) "null" else "3"},"station":$station,"movable":$movable}"""

    /** [near], [on]: a vehicle lies next to the finger, or right under it. */
    private fun tap(frame: MapFrame = frame(), near: Boolean = false, on: Boolean = false): String {
        done.clear()
        val handled =
            layer.tap(
                PointF(1f, 1f),
                frame,
                vehicle = { exact -> (on || near && !exact).also { if (it) done += "vehicle" } },
                sign = { false },
                zoom = { done += "zoom" },
            )
        assertEquals(handled, done.isNotEmpty())
        return done.joinToString()
    }

    @Test
    fun aStationOpensNoBoardBehindAMenuAPopupOrAnExplorer() {
        hit = mark("stop", station = true)
        assertEquals("board 8507000", tap())
        assertEquals("", tap(frame(onBaseStop = null)))
        val popup = MapPopup().apply { show(end) }
        assertEquals("", tap(frame(popup = popup)))
        // A platform's own sign and a stop of the journey open as ever.
        hit = mark("stop")
        assertTrue(tap(frame(onBaseStop = null, popup = popup)).startsWith("platform"))
        hit = mark("call")
        assertEquals("platform 8507000 7", tap(frame(onBaseStop = null)))
    }

    @Test
    fun theEngineIsToldThatStationsOpenNothing() {
        layer.stops(frame(), emptySet())
        assertFalse((last("stops") as JSONObject).getBoolean("still"))
        layer.stops(frame(), emptySet())
        assertEquals(1, said.size)
        layer.stops(frame(onBaseStop = null), emptySet())
        assertTrue((last("stops") as JSONObject).getBoolean("still"))
    }

    @Test
    fun aVehicleNearbyComesBeforeAStationButNotBeforeAPlatformOrAPin() {
        hit = mark("stop", station = true)
        assertEquals("vehicle", tap(near = true))
        hit = mark("stop")
        assertTrue(tap(near = true).startsWith("platform"))
        assertEquals("vehicle", tap(on = true))
        hit = mark("endpoint", id = "end")
        assertEquals("place home", tap(near = true))
        assertEquals("vehicle", tap(on = true))
        hit = null
        assertEquals("vehicle", tap(near = true))
        assertEquals("", tap())
    }

    @Test
    fun aPlaceLookedForComesBeforeTheVehicleOnIt() {
        val cafe = Place.newBuilder().setId("cafe").setName("Rosengarten").setPos(bern).build()
        val shown = frame(places = listOf(cafe))
        layer.bind(shown, emptySet())
        hit = mark("search", id = "cafe")
        assertEquals("place cafe", tap(shown, on = true))
        // One that is gone from the list since the last picture opens nothing.
        layer.bind(frame(), emptySet())
        assertEquals("", tap())
    }

    @Test
    fun twoMarksUnderOneFingerZoomIn() {
        hit = mark("zoom")
        assertEquals("zoom", tap(near = true))
    }

    private fun touch(action: Int, x: Float = 100f, second: Boolean = false): MotionEvent {
        if (!second) return MotionEvent.obtain(1000, 1100, action, x, 100f, 0)
        val ids = Array(2) { i -> MotionEvent.PointerProperties().apply { id = i } }
        val at =
            Array(2) { i ->
                MotionEvent.PointerCoords().apply {
                    this.x = x + 80 * i
                    y = 100f
                }
            }
        val which = action or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT)
        return MotionEvent.obtain(1000, 1100, which, 2, ids, at, 0, 0, 1f, 1f, 0, 0, 0, 0)
    }

    private val handed = mutableListOf<MotionEvent>()

    private fun send(event: MotionEvent, frame: MapFrame = frame()) =
        layer.touch(frame, event, 8, { handed += MotionEvent.obtain(it) }) { _, _ -> bern }

    @Test
    fun aSecondFingerOnAHeldPinIsAPinchOfTheMap() {
        hit = mark("endpoint", id = "end", movable = true)
        assertTrue(send(touch(MotionEvent.ACTION_DOWN)))
        assertTrue(send(touch(MotionEvent.ACTION_MOVE, x = 140f)))
        assertEquals("end", (last("drag") as JSONObject).getString("id"))
        // The pin goes back, and the map learns of the first finger before the second.
        assertFalse(send(touch(MotionEvent.ACTION_POINTER_DOWN, x = 140f, second = true)))
        assertEquals(JSONObject.NULL, last("drag"))
        assertEquals(listOf(MotionEvent.ACTION_DOWN), handed.map { it.actionMasked })
        assertEquals(140f, handed.single().x)
        assertFalse(send(touch(MotionEvent.ACTION_MOVE, x = 150f)))
        assertFalse(send(touch(MotionEvent.ACTION_UP)))
        assertEquals(listOf("gesture"), done)
        assertEquals(1, handed.size)
    }

    @Test
    fun aHeldPinMovesAndATappedOneOpens() {
        hit = mark("endpoint", id = "end", movable = true)
        send(touch(MotionEvent.ACTION_DOWN))
        send(touch(MotionEvent.ACTION_MOVE, x = 140f))
        send(touch(MotionEvent.ACTION_UP, x = 140f))
        assertEquals(listOf("gesture", "moved End"), done)
        done.clear()
        send(touch(MotionEvent.ACTION_DOWN))
        send(touch(MotionEvent.ACTION_UP, x = 103f))
        assertEquals(listOf("place home"), done)
        done.clear()
        send(touch(MotionEvent.ACTION_DOWN))
        send(touch(MotionEvent.ACTION_CANCEL))
        assertTrue(done.isEmpty() && handed.isEmpty())
    }

    @Test
    fun aJourneysViasHavePinsButWhereARideStops() {
        fun via(id: String, name: String) =
            Via.newBuilder().setPlace(PlaceRef.newBuilder().setId(id).setName(name).setPos(bern))
        fun call(id: String) = StopCall.newBuilder().setQuay(Quay.newBuilder().setStationId(id))
        val ride = RideLeg.newBuilder().setFrom(call("st:a")).setTo(call("st:b"))
        val journey =
            Journey.newBuilder()
                .addLegs(Leg.newBuilder().setRide(ride))
                .addVia(via("st:b", "Thun"))
                .addVia(via("st:c", "Spiez"))
                .build()
        val shown = frame(journey = journey)
        layer.bind(shown, emptySet())
        val pins = last("endpoints") as JSONArray
        val said = (0 until pins.length()).map { pins.getJSONObject(it) }.associate { it.getString("id") to it }
        assertEquals(setOf("end", "via1"), said.keys)
        assertEquals("Spiez", said.getValue("via1").getString("spoken"))
        assertTrue(said.getValue("via1").getBoolean("movable"))
        assertEquals("Destination: Home", said.getValue("end").getString("spoken"))
        hit = mark("endpoint", id = "via1")
        assertEquals("place st:c", tap(shown))
        // Held and moved it is that place on the way, held and let go it opens as with a tap.
        hit = mark("endpoint", id = "via1", movable = true)
        done.clear()
        send(touch(MotionEvent.ACTION_DOWN), shown)
        send(touch(MotionEvent.ACTION_MOVE, x = 140f), shown)
        send(touch(MotionEvent.ACTION_UP, x = 140f), shown)
        assertEquals(listOf("gesture", "moved Via(index=1)"), done)
        done.clear()
        send(touch(MotionEvent.ACTION_DOWN), shown)
        send(touch(MotionEvent.ACTION_UP), shown)
        assertEquals(listOf("place st:c"), done)
    }

    @Test
    fun aViaStaysWhereItWasPutWhileNoJourneyGoesThere() {
        val via = Via.newBuilder().setPlace(PlaceRef.newBuilder().setName("Dropped pin").setPos(bern)).build()
        fun movable(frame: MapFrame): Map<String, Boolean> {
            layer.bind(frame, emptySet())
            val pins = last("endpoints") as JSONArray
            return (0 until pins.length())
                .map { pins.getJSONObject(it) }
                .associate { it.getString("id") to it.getBoolean("movable") }
        }
        assertEquals(mapOf("end" to true, "via0" to true), movable(frame(vias = listOf(via))))
        assertEquals(mapOf("end" to true), movable(frame()))
        // Those of the journey count once there is one, and under way they stay where they are.
        val journey = Journey.newBuilder().addVia(via).addVia(via).build()
        val follow = FollowState(journey, 0, null, null)
        assertEquals(setOf("end", "via0", "via1"), movable(frame(journey = journey, vias = listOf(via))).keys)
        val under = movable(frame(journey = journey, follow = follow))
        assertEquals(mapOf("end" to true, "via0" to false, "via1" to false), under)
    }

    @Test
    fun aScreenReaderHearsOfStairsAndOpensWhatATapOpens() {
        layer.bind(frame(), emptySet())
        val words = last("words") as JSONObject
        assertEquals("Lift", words.getString("lift"))
        assertEquals("{way}, up to level {level}", words.getString("up"))
        done.clear()
        val station = JSONObject(mark("stop", station = true)).apply { remove("station") }
        assertTrue(layer.open(station, frame()))
        assertEquals(listOf("board 8507000"), done)
        assertFalse(layer.opens(station, frame(onBaseStop = null)))
        assertTrue(layer.opens(JSONObject(mark("stop")), frame(onBaseStop = null)))
        assertFalse(layer.opens(JSONObject(mark("change")), frame()))
        assertFalse(layer.opens(JSONObject(mark("search", id = "gone")), frame()))
    }

    @Test
    fun namesKeepClearOfSheetControlsAndCreditsAsTheyMove() {
        fun avoid(frame: MapFrame, rtl: Boolean = false): JSONObject {
            layer.avoid(frame, 800, 1600, 2f, rtl)
            return last("avoid") as JSONObject
        }
        fun numbers(o: Any) = o.toString().trim('[', ']').split(",").map { it.toDouble().toInt() }
        val low = avoid(frame(top = 60.dp, bottom = 100.dp, attribution = true))
        assertEquals(listOf(0, 60, 0, 100), numbers(low.get("edges")))
        assertEquals(listOf(10, 660, 226, 700), numbers(low.getJSONArray("boxes").get(0)))
        val before = said.size
        avoid(frame(top = 60.dp, bottom = 100.dp, attribution = true))
        assertEquals(before, said.size)
        // The sheet moves, the camera does not.
        val high = avoid(frame(top = 60.dp, bottom = 300.dp, attribution = true, credit = IntSize(300, 60)))
        assertEquals(listOf(0, 60, 0, 300), numbers(high.get("edges")))
        assertEquals(listOf(10, 470, 160, 500), numbers(high.getJSONArray("boxes").get(0)))
        val right = avoid(frame(attribution = true, hiking = true), rtl = true)
        assertEquals(listOf(174, 756, 390, 800), numbers(right.getJSONArray("boxes").get(0)))
        assertEquals(0, avoid(frame()).getJSONArray("boxes").length())
    }

    @Test
    fun theGroundUnderAnOpenLevelIsToldOnceAndGivenBack() {
        layer.cover(emptyList(), 24.0)
        assertTrue(said.isEmpty())
        val squares = listOf(bern, coord(46.949, 7.44))
        repeat(3) { layer.cover(squares, 24.0) }
        assertEquals(1, said.size)
        val cover = last("cover") as JSONObject
        assertEquals("[[7.439,46.948],[7.44,46.949]]", cover.getJSONArray("at").toString())
        assertEquals(24, cover.getInt("side"))
        layer.cover(emptyList(), 24.0)
        assertEquals(0, (last("cover") as JSONObject).getJSONArray("at").length())
    }

    @Test
    fun aPlaceSaysWhatItIsInEveryLanguageItsNameMayBeIn() {
        val wc = Place.newBuilder().setName("Toilets (Stadt Bern)").setCategory("Toilets").setPos(bern)
        val kinds = placeKinds(wc.build(), "fr")
        assertTrue(kinds.containsAll(listOf("Toilets", "Toilettes")))
        assertEquals("Toilettes", kinds.last())
        val aed = wc.setName("Defibrillator (AED)").setCategory("Defibrillator").build()
        assertTrue("Defibrillator (AED)" in placeKinds(aed, "en"))
        val station = wc.setKind(PlaceKind.PLACE_KIND_STATION).build()
        assertTrue(placeKinds(station, "en").isEmpty())
        layer.bind(frame(places = listOf(wc.setKind(PlaceKind.PLACE_KIND_POI).build()), language = "de"), emptySet())
        val pin = (last("search") as JSONArray).getJSONObject(0)
        assertTrue(pin.getJSONArray("kinds").length() > 0)
    }

    @Test
    fun aDroppedPinIsCalledSoInTheAppsLanguage() {
        val pin = Place.newBuilder().setName("Dropped pin").setKind(PlaceKind.PLACE_KIND_COORD).setPos(bern).build()
        layer.bind(frame(places = listOf(pin), language = "de"), emptySet())
        assertEquals("Gesetzte Stecknadel", (last("search") as JSONArray).getJSONObject(0).getString("name"))
    }
}
