package app.omniroute.santiago.map

import app.omniroute.santiago.map.glass.GLASS_LAYER
import app.omniroute.santiago.rendering.MapReplay
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The engine's pictures in MapLibre's frame: what lies over what, and which picture goes into which frame. */
class EnginePicturesTest {
    // ---- the order ----

    /** A style's layers after all that MapSurface adds to it, from the lowest. */
    private fun order(theme: BaseMap): List<String> {
        val sample = File("../../../shared/map-overlays.json").readText()
        val layers = JSONObject(MapStyles.prepare(sample, theme)).getJSONArray("layers")
        val types =
            List(layers.length()) { layers.getJSONObject(it) }.associate { it.getString("id") to it.getString("type") }
        val ids = types.keys.toMutableList()
        ids.add(0, EnginePictures.GROUND)
        assertTrue(EnginePictures.GROUND_TOP in ids)
        ids.add(ids.indexOf(EnginePictures.GROUND_TOP) + 1, EnginePictures.ROUTE)
        val city = CityLayerPlace.of(ids.map { id -> CityLayerPlace.Entry(id, types[id] == "symbol") { true } })
        ids.add(ids.indexOf(checkNotNull(city.above)) + 1, CITY)
        return ids + MapReplay.LAYER + EnginePictures.SIGNS + GLASS_LAYER
    }

    /** The hills' shading; an aerial picture has its own shadows and gets none. */
    private fun relief(theme: BaseMap) = if (theme == BaseMap.AERIAL) emptyList() else listOf(RELIEF)

    @Test
    fun nothingThatStandsOrLiesOnTheMapHidesItsSigns() {
        for (theme in BaseMap.entries) {
            val order = order(theme)
            assertEquals(EnginePictures.GROUND, order.first())
            val signs = order.indexOf(EnginePictures.SIGNS)
            for (id in
                relief(theme) +
                    listOf(BUILDINGS, HIKING, "trail-line", "road-portal", EnginePictures.ROUTE, CITY)) assertTrue(
                "$id in $theme",
                order.indexOf(id) in 1 until signs,
            )
            // The copy for a still map has no signs in it, and the glass has all of it under it.
            assertEquals(listOf(MapReplay.LAYER, EnginePictures.SIGNS, GLASS_LAYER), order.takeLast(3))
        }
    }

    @Test
    fun theJourneyLiesOverWhatIsFlatAndUnderTheBuildingsThatLetItBeSeen() {
        for (theme in BaseMap.entries) {
            val order = order(theme)
            val route = order.indexOf(EnginePictures.ROUTE)
            for (id in relief(theme) + listOf(BUILDINGS, HIKING, "level-plan-floor", "trail-dashed")) assertTrue(
                "$id in $theme",
                order.indexOf(id) in 1 until route,
            )
            assertEquals(route + 1, order.indexOf(CITY))
        }
    }

    // ---- the pictures' turn ----

    @Test
    fun aPictureWithAnotherGroundWaitsForAFrameThatBeginsAfterIt() {
        val turn = PictureTurn()
        assertFalse(turn.takeWhole())
        // It comes in the middle of a frame that has the old ground and the old camera.
        turn.offer(ground = true)
        assertFalse(turn.takeSigns())
        assertTrue(turn.takeWhole())
        assertFalse("each once", turn.takeWhole())
    }

    @Test
    fun otherSignsGoIntoAnyFrameOnce() {
        val turn = PictureTurn()
        turn.offer(ground = false)
        assertFalse(turn.takeWhole())
        assertTrue(turn.takeSigns())
        assertFalse(turn.takeSigns())
        turn.offer(ground = true)
        turn.forget()
        assertFalse(turn.takeWhole() || turn.takeSigns())
    }

    // ---- the journey's band ----

    private val points = 900.0

    @Test
    fun aLineIsCutToWhatCanBeSeenAndThinnedToWhatCanBeTold() {
        // Across the country, a corner every metre or so.
        val n = 200_000
        val line = DoubleArray(n * 2) { i -> if (i % 2 == 0) 6.0 + 4.0 * (i / 2) / n else 47.0 }
        val near = RouteCut.at(8.0, 47.0, 16.0, points)
        val segments = near.segments(listOf(line))
        assertTrue("${segments.size / 4}", segments.size / 4 in 100..16_383)
        // No gap: each begins where the one before ended.
        for (i in 4 until segments.size step 4) assertEquals(segments[i - 2], segments[i], 0f)
        val far = RouteCut.at(8.0, 47.0, 8.0, points)
        assertTrue(far.segments(listOf(line)).size / 4 <= 16_383)
    }

    @Test
    fun aCutServesUntilTheCameraIsFarFromIt() {
        val cut = RouteCut.at(8.0, 47.0, 16.0, points)
        assertTrue(cut.serves(8.0, 47.0, 16.0, points))
        assertTrue(cut.serves(8.005, 47.0, 16.4, points))
        assertFalse(cut.serves(8.2, 47.0, 16.0, points))
        assertFalse("farther out more is in sight", cut.serves(8.0, 47.0, 15.0, points))
        assertFalse("nearer the corners show", cut.serves(8.0, 47.0, 17.5, points))
    }

    private companion object {
        const val CITY = "santiago-city"
    }
}
