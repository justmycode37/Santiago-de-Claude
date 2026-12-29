package app.omniroute.santiago.map

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import app.omniroute.santiago.rendering.MarkerAtlas
import app.omniroute.santiago.rendering.MarkerBatch
import app.omniroute.santiago.rendering.MarkerCamera
import app.omniroute.santiago.rendering.MarkerPen
import app.omniroute.santiago.rendering.markerFrame
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The vehicle and Follow layers show what the `vehicle-*` and `follow-*` style layers showed, zoom by zoom. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MarkerSceneTest {
    private val longitude = 8.5403
    private val latitude = 47.3779
    private val atlas = MarkerAtlas(512)

    private fun place(key: String, widthDp: Float = 20f, heightDp: Float = 10f) =
        atlas.slot(key) {
            Triple(
                Bitmap.createBitmap((widthDp * 2).toInt(), (heightDp * 2).toInt(), Bitmap.Config.ARGB_8888).apply {
                    eraseColor(Color.RED)
                },
                widthDp,
                heightDp,
            )
        }

    /**
     * One tram of two coaches (the first underground when [under]), a bus without a body, a selected vehicle's ring and
     * a sector letter.
     */
    private fun vehicles(under: Boolean = false, aside: Boolean = false) =
        MarkerScene().apply {
            begin(longitude, latitude, dark = false, atlasGeneration = atlas.generation)
            val x = x(longitude)
            val y = y(latitude)
            for (car in 0 until 2) {
                car(
                    4,
                    height = 3.4f,
                    alpha = if (under && car == 0) 0.5f else 1f,
                    alphaRaised = 0.96f,
                    fill = 0xff0055aa.toInt(),
                    edge = 0xff002244.toInt(),
                    under = under && car == 0,
                )
                val west = x - 20 + car * 21
                corner(0, west, y + 1.2)
                corner(1, west + 20, y + 1.2)
                corner(2, west + 20, y - 1.2)
                corner(3, west, y - 1.2)
            }
            bellows(x, y, x + 1, y, 1f)
            disc(x + 60, y, 1f, 0xffcc0000.toInt(), 0xff660000.toInt())
            focus(x, y, 0xff0055aa.toInt())
            sector(x, y + 30, place("sector"))
            badge(
                x,
                y,
                1f,
                1f,
                icon = place("icon"),
                pill = if (aside) -1 else place("pill", 40f, 17f),
                headsign = if (aside) -1 else place("headsign", 60f, 16f),
                aside = aside,
            )
        }

    private fun paint(scene: MarkerScene, zoom: Double, pitch: Double = 0.0, sprites: Boolean = true): MarkerPen {
        val camera = MarkerCamera()
        camera.set(markerFrame(zoom, longitude, latitude, pitch = pitch, lift = if (pitch > 0) 2.0 else 0.0))
        val pen = MarkerPen(camera, MarkerBatch())
        scene.paint(pen, atlas, atlas.table.takeIf { sprites })
        return pen
    }

    private fun MarkerPen.count(mode: Float) = (0 until batch.count).count { batch.mode(it) == mode }

    private fun MarkerPen.px(vertex: Int) = (batch.x(vertex) / batch.w(vertex) * camera.width / 2).toFloat()

    private fun MarkerPen.py(vertex: Int) = (-batch.y(vertex) / batch.w(vertex) * camera.height / 2).toFloat()

    @Test
    fun belowZoom15OnlyThePictogramAndTheSelectionRingShow() {
        val pen = paint(vehicles(), zoom = 14.5)
        // The ring, then the pictogram at its middle.
        assertEquals(6, pen.count(MarkerBatch.CIRCLE))
        assertEquals(6, pen.count(MarkerBatch.SPRITE))
        assertEquals(0, pen.count(MarkerBatch.SOLID))
        val scale = MarkerRules.pictogramScale(14.5).toFloat()
        assertEquals(0.66f, scale, 1e-6f)
        val first = pen.batch.count - 6
        assertEquals(-10f * scale, pen.px(first), 1e-2f)
        assertEquals(-5f * scale, pen.py(first), 1e-2f)
    }

    @Test
    fun fromZoom15BodiesShowAndTheBadgeFloatsAboveItsVehicle() {
        val pen = paint(vehicles(), zoom = 15.5)
        // One bellows (four triangles), two coaches of four corners each.
        assertEquals(12 + 2 * 12, pen.count(MarkerBatch.SOLID))
        // The disc and the selection ring.
        assertEquals(12, pen.count(MarkerBatch.CIRCLE))
        // Between zoom 15 and 16 the badge is the pictogram, hanging 6 px above the point at 0.8 of its size.
        assertEquals(6, pen.count(MarkerBatch.SPRITE))
        val badge = pen.batch.count - 6
        assertEquals(-10f * 0.8f, pen.px(badge), 1e-2f)
        assertEquals(-(10f + 6f) * 0.8f, pen.py(badge), 1e-2f)
        assertEquals(-6f * 0.8f, pen.py(badge + 2), 1e-2f)

        // From zoom 16 it is the pill, from zoom 17 the headsign and the sector letter join it.
        val pill = paint(vehicles(), zoom = 16.5)
        assertEquals(6, pill.count(MarkerBatch.SPRITE))
        assertEquals(-20f * 0.8f, pill.px(pill.batch.count - 6), 1e-2f)
        val labels = paint(vehicles(), zoom = 17.2)
        assertEquals(18, labels.count(MarkerBatch.SPRITE))
        val headsign = labels.batch.count - 6
        // The headsign's lower edge sits 2.8 em above the point (a pixel less for the room under its letters).
        assertEquals(-2.8f * 11f + 1f, labels.py(headsign + 2), 1e-2f)
        assertEquals(-30f, labels.px(headsign), 1e-2f)
        // From zoom 18 badge and headsign are a step larger and higher.
        val close = paint(vehicles(), zoom = 18.0)
        assertEquals(-20f * 0.95f, close.px(close.batch.count - 12), 1e-2f)
        assertEquals(-3.3f * 11f + 1f, close.py(close.batch.count - 4), 1e-2f)
    }

    @Test
    fun aVehicleSetAsideKeepsItsBodyButShowsNoBadge() {
        val pen = paint(vehicles(aside = true), zoom = 17.2)
        assertEquals(12 + 2 * 12, pen.count(MarkerBatch.SOLID))
        // Only the sector letter is left of the sprites.
        assertEquals(6, pen.count(MarkerBatch.SPRITE))
        // Below zoom 15 its pictogram stays, fainter (the alpha is the scene's).
        assertEquals(6, paint(vehicles(aside = true), zoom = 14.0).count(MarkerBatch.SPRITE))
    }

    @Test
    fun tiltedCoachesStandUpAndTheBadgeRisesAboveThem() {
        val flat = paint(vehicles(), zoom = 17.2, pitch = 2.9)
        val raised = paint(vehicles(), zoom = 17.2, pitch = 3.0)
        // Flat: two fans of four triangles. Standing: a wall and a roof each (the camera looks north).
        assertEquals(12 + 2 * 12, flat.count(MarkerBatch.SOLID))
        assertEquals(12 + 2 * (6 + 12), raised.count(MarkerBatch.SOLID))
        val pill = raised.batch.count - 12
        assertEquals(-14f * 0.8f, raised.py(pill + 2), 1e-2f)
        assertEquals(-3.5f * 11f + 1f, raised.py(raised.batch.count - 4), 1e-2f)
    }

    @Test
    fun aCoachUndergroundKeepsADashedOutlineOnTheGround() {
        val flat = paint(vehicles(under = true), zoom = 16.0)
        // The first coach: dashed (a period is set), its line at full strength over a fill at half.
        val coach = 12
        assertTrue(Float.fromBits(flat.batch.data[coach * MarkerBatch.STRIDE + 10]) > 0f)
        assertEquals(255, flat.batch.data[coach * MarkerBatch.STRIDE + 7] ushr 24)
        assertEquals(128, flat.batch.color(coach) ushr 24)
        // The second, in the open, has a plain outline.
        assertEquals(0f, Float.fromBits(flat.batch.data[(coach + 12) * MarkerBatch.STRIDE + 10]), 0f)
        // Standing, the outline stays on the ground under the low box of the hidden coach.
        val raised = paint(vehicles(under = true), zoom = 16.0, pitch = 30.0)
        assertEquals(12 + 12 + 2 * (6 + 12), raised.count(MarkerBatch.SOLID))
    }

    @Test
    fun withoutItsSpritesALayerStillDrawsTheShapes() {
        val pen = paint(vehicles(), zoom = 17.2, sprites = false)
        assertEquals(0, pen.count(MarkerBatch.SPRITE))
        assertEquals(12 + 2 * 12, pen.count(MarkerBatch.SOLID))
        assertEquals(12, pen.count(MarkerBatch.CIRCLE))
    }

    private fun follow(heading: Float = 42f, accuracy: Float = 30f) =
        MarkerScene().apply {
            begin(longitude, latitude, dark = true, atlasGeneration = atlas.generation)
            gps(
                x(longitude),
                y(latitude),
                1f,
                accuracy,
                heading,
                dot = place("dot", 32f, 32f),
                cone = place("cone", 114f, 114f),
            )
        }

    @Test
    fun theGpsDotIsDrawnOverItsAccuracyRingHaloAndHeadingCone() {
        val pen = paint(follow(), zoom = 16.0)
        // The ring on the map, the halo, the cone on the map, the dot: in that order.
        assertEquals(24, pen.batch.count)
        assertEquals(MarkerBatch.CIRCLE, pen.batch.mode(0), 0f)
        assertEquals(MarkerBatch.CIRCLE, pen.batch.mode(6), 0f)
        assertEquals(MarkerBatch.SPRITE, pen.batch.mode(12), 0f)
        assertEquals(MarkerBatch.SPRITE, pen.batch.mode(18), 0f)
        // The ring is as wide as the fix is uncertain: 30 Mercator metres, in the shader's own unit.
        assertEquals(30f, Float.fromBits(pen.batch.data[9]), 0f)
        assertEquals(-16f, pen.px(18), 1e-2f)
        // Without a heading there is no cone, without an accuracy no ring.
        assertEquals(12, paint(follow(heading = Float.NaN, accuracy = 0f), zoom = 16.0).batch.count)
    }

    @Test
    fun onlyASceneThatDrawsDifferentlyHasAnotherFingerprint() {
        val print = vehicles().fingerprint()
        assertEquals(print, vehicles().fingerprint())
        assertNotEquals(print, vehicles(under = true).fingerprint())
        assertNotEquals(print, vehicles(aside = true).fingerprint())
        assertNotEquals(follow().fingerprint(), follow(heading = 43f).fingerprint())
        val moved = vehicles().apply { badge(x(longitude) + 0.5, y(latitude), 1f, 1f, 0, -1, -1, false) }
        assertNotEquals(print, moved.fingerprint())
        // The origin snaps to a grid, so a camera that moved a little keeps the scene's numbers.
        val a = MarkerScene().apply { begin(longitude, latitude, false, 0) }
        val b = MarkerScene().apply { begin(longitude + 0.0005, latitude + 0.0005, false, 0) }
        assertEquals(a.originX, b.originX, 0.0)
        assertEquals(a.fingerprint(), b.fingerprint())
        assertEquals(longitude, a.longitude(a.x(longitude)), 1e-9)
        assertEquals(latitude, a.latitude(a.y(latitude)), 1e-9)
        assertTrue(a.empty)
    }

    @Test
    fun withoutTheMapLayerTheSameSceneIsDrawnOnACanvas() {
        val dp = 2f
        val image = Bitmap.createBitmap(320, 320, Bitmap.Config.ARGB_8888)
        // Every point lands on the middle of the picture; the coaches and the bus collapse there.
        val middle: (DoubleArray, DoubleArray) -> Unit = { coords, out -> for (i in coords.indices) out[i] = 160.0 }
        MarkerCanvas().draw(Canvas(image), follow(heading = Float.NaN), atlas, 16.0, 0.0, 0.0, dp, middle)
        // The red stand-in sprite of the dot in the middle (32 dp), the blue halo round it (22 dp), then the
        // accuracy ring: 30 Mercator metres are 50 pixels at this zoom and density.
        assertEquals(Color.RED, image.getPixel(160, 160))
        val halo = image.getPixel(160 + 40, 160)
        assertTrue(Color.alpha(halo) in 30..80 && Color.blue(halo) > Color.red(halo))
        assertEquals(0, Color.alpha(image.getPixel(160 + 47, 160)))
        assertTrue(Color.alpha(image.getPixel(160 + 50, 160)) in 90..130)
        assertEquals(0, Color.alpha(image.getPixel(160 + 60, 160)))

        image.eraseColor(0)
        MarkerCanvas().draw(Canvas(image), vehicles(), atlas, 16.5, 0.0, 0.0, dp, middle)
        // The pill hangs above the point: 6 dp up at 0.8 of its size, 40 x 17 dp large.
        assertEquals(Color.RED, image.getPixel(160, 160 - 20))
        assertEquals(0, Color.alpha(image.getPixel(160, 160 - 60)))
        // Beside the pill only the faint fill of the selection ring shows.
        assertTrue(Color.alpha(image.getPixel(160 + 35, 160 - 20)) in 30..50)
    }
}
