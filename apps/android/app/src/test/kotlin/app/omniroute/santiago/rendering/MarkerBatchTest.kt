package app.omniroute.santiago.rendering

import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

private const val METRES_AROUND = 2 * Math.PI * 6_378_137.0

/**
 * A frame as MapLibre would hand it over, looking straight down on [longitude], [latitude]: one world pixel is one
 * logical pixel. [lift] moves a point up the screen by that many pixels a metre of height, as a tilted camera looking
 * north does.
 */
internal fun markerFrame(
    zoom: Double,
    longitude: Double = 0.0,
    latitude: Double = 0.0,
    width: Double = 400.0,
    height: Double = 800.0,
    pitch: Double = 0.0,
    lift: Double = 0.0,
): MapLayerFrame {
    val frame = MapLayerFrame()
    val v = frame.values
    v[0] = width
    v[1] = height
    v[2] = latitude
    v[3] = longitude
    v[4] = zoom
    v[6] = Math.toRadians(pitch)
    val cx = frame.worldX(longitude)
    val cy = frame.worldY(latitude)
    v[8 + 0] = 2 / width
    v[8 + 5] = -2 / height
    v[8 + 9] = 2 * lift / height
    v[8 + 12] = -2 * cx / width
    v[8 + 13] = 2 * cy / height
    v[8 + 15] = 1.0
    return frame
}

class MarkerBatchTest {
    private fun pen(frame: MapLayerFrame, ratio: Double = 1.0): MarkerPen {
        val camera = MarkerCamera()
        camera.set(frame)
        camera.ratio = ratio
        camera.origin(0.0, 0.0)
        return MarkerPen(camera, MarkerBatch())
    }

    /** Logical pixels right of and below the middle of the map. */
    private fun MarkerPen.px(vertex: Int) = (batch.x(vertex) / batch.w(vertex) * camera.width / 2).toFloat()

    private fun MarkerPen.py(vertex: Int) = (-batch.y(vertex) / batch.w(vertex) * camera.height / 2).toFloat()

    @Test
    fun aPointOfTheMapLandsOnThePixelMapLibrePutsItOn() {
        val frame = markerFrame(zoom = 17.0, longitude = 8.54, latitude = 47.378)
        val camera = MarkerCamera()
        camera.set(frame)
        // The origin is far from the camera on purpose: the sums are done in doubles.
        val originX = Math.toRadians(8.0) * 6_378_137.0
        val originY = 5_900_000.0
        camera.origin(originX, originY)
        val x = Math.toRadians(8.5401) * 6_378_137.0 - originX
        assertTrue(camera.project(x, 0.0, 0.0))
        val expected = frame.worldX(8.5401) - frame.worldX(8.54)
        assertEquals(expected, camera.cx / camera.cw * 200, 1e-4)
        assertEquals(1.0, camera.centreW, 1e-12)
        assertEquals(512.0 * 131072.0 / METRES_AROUND, camera.world, 1e-9)
    }

    @Test
    fun aFlatShapeIsAFanRoundItsMiddleThatReachesHalfItsLineBeyondTheEdge() {
        val pen = pen(markerFrame(zoom = 17.0))
        val world = pen.camera.world
        // A square 20 world pixels wide, clockwise as the coaches are.
        val h = (10 / world).toFloat()
        val square = floatArrayOf(-h, -h, -h, h, h, h, h, -h)
        pen.polygon(
            square,
            0,
            4,
            0.0,
            MarkerBatch.rgba(0xff112233.toInt(), 1f),
            MarkerBatch.rgba(0xff445566.toInt(), 0.5f),
            linePx = 2f,
        )
        assertEquals(12, pen.batch.count)
        for (triangle in 0 until 4) {
            val v = triangle * 3
            // The middle of the fan carries 1, the outer edge 0: the shader measures the way in from the edge.
            assertEquals(0f, pen.px(v), 1e-3f)
            assertEquals(1f, pen.batch.u(v), 0f)
            assertEquals(0f, pen.batch.u(v + 1), 0f)
            assertEquals(0f, pen.batch.u(v + 2), 0f)
            // Each corner moved out by half the line's width along both edges.
            assertEquals(11f, abs(pen.px(v + 1)), 1e-3f)
            assertEquals(11f, abs(pen.py(v + 1)), 1e-3f)
        }
        // The way along the edge grows round the shape, for the dashes: four sides of 22 pixels.
        assertEquals(0f, pen.batch.v(1), 1e-3f)
        assertEquals(22f, pen.batch.v(2), 1e-2f)
        assertEquals(88f, pen.batch.v(11), 1e-2f)
        assertEquals(0x11 or (0x22 shl 8) or (0x33 shl 16) or (0xff shl 24), pen.batch.color(0))
    }

    @Test
    fun aSpriteKeepsItsSizeInLogicalPixelsAndHangsByItsAnchor() {
        val pen = pen(markerFrame(zoom = 16.0))
        val sprite =
            MarkerSprite().apply {
                u0 = 0.1f
                v0 = 0.2f
                u1 = 0.3f
                v1 = 0.4f
                width = 40f
                height = 20f
            }
        // Anchored at its lower edge and lifted 6 pixels, at 0.8 of its size: as a vehicle's badge.
        pen.sprite(0.0, 0.0, 0.0, sprite, 0.8, 0.5, 1.0, 0.0, -6.0, 0.5f)
        assertEquals(6, pen.batch.count)
        assertEquals(-16f, pen.px(0), 1e-3f)
        assertEquals(-(20 + 6) * 0.8f, pen.py(0), 1e-3f)
        assertEquals(16f, pen.px(2), 1e-3f)
        assertEquals(-6 * 0.8f, pen.py(2), 1e-3f)
        assertEquals(0.1f, pen.batch.u(0), 0f)
        assertEquals(0.4f, pen.batch.v(2), 0f)
        assertEquals(MarkerBatch.SPRITE, pen.batch.mode(0), 0f)
        assertEquals(128, pen.batch.color(0) ushr 24)
        // An invisible sprite costs no triangle.
        pen.sprite(0.0, 0.0, 0.0, sprite, 1.0, 0.5, 0.5, 0.0, 0.0, 0f)
        assertEquals(6, pen.batch.count)
    }

    @Test
    fun aSpriteOnTheMapTurnsWithItsHeading() {
        val pen = pen(markerFrame(zoom = 16.0))
        val sprite =
            MarkerSprite().apply {
                u1 = 1f
                v1 = 1f
                width = 100f
                height = 100f
            }
        pen.groundSprite(0.0, 0.0, sprite, 0.0, 1f)
        // Heading north, the image's upper left corner is north-west of the point.
        assertEquals(-50f, pen.px(0), 1e-2f)
        assertEquals(-50f, pen.py(0), 1e-2f)
        pen.batch.clear()
        pen.groundSprite(0.0, 0.0, sprite, 90.0, 1f)
        // Heading east, that corner has turned to the north-east.
        assertEquals(50f, pen.px(0), 1e-2f)
        assertEquals(-50f, pen.py(0), 1e-2f)
    }

    @Test
    fun aCircleCarriesItsRadiusAndItsRingInFramebufferPixels() {
        val pen = pen(markerFrame(zoom = 16.0), ratio = 3.0)
        pen.circle(0.0, 0.0, 22.0, 2.5, MarkerBatch.rgba(0xff0a84ff.toInt(), 0.21f), 0)
        assertEquals(6, pen.batch.count)
        // The quad leaves room for the ring and a pixel of smoothing.
        assertEquals(-25.5f, pen.px(0), 1e-3f)
        assertEquals(-25.5f, pen.batch.u(0), 1e-3f)
        assertEquals(MarkerBatch.CIRCLE, pen.batch.mode(0), 0f)
        assertEquals(22f, Float.fromBits(pen.batch.data[9]), 0f)
        assertEquals(7.5f, Float.fromBits(pen.batch.data[10]), 0f)
    }

    @Test
    fun aStandingCoachShowsOnlyTheWallsThatFaceTheEye() {
        // Tilted, looking north: height moves a point up the screen.
        val pen = pen(markerFrame(zoom = 18.0, pitch = 45.0, lift = 2.0))
        val square = floatArrayOf(-5f, -2f, -5f, 2f, 5f, 2f, 5f, -2f)
        assertTrue(pen.prism(square, 0, 4, 3.0, 0xffcc0000.toInt(), 0.96f))
        // The south wall (two triangles) and the roof's fan: the north wall is hidden, the other two are seen edge-on.
        assertEquals(6 + 12, pen.batch.count)
        // The wall is the one along the south edge, darker at the ground than at the roof.
        val southY = pen.py(0)
        assertTrue(southY > 0f)
        assertEquals(southY, pen.py(1), 1e-3f)
        val low = pen.batch.color(0) and 0xff
        val high = pen.batch.color(2) and 0xff
        assertTrue("ground $low roof edge $high", low < high && high < 0xcc)
        // The roof wears the full colour, and only its edges without a wall below are outer edges.
        val roof = 6
        assertEquals(0xcc, pen.batch.color(roof) and 0xff)
        val outer = (0 until 4).count { pen.batch.u(roof + 3 * it + 1) == 0f }
        assertEquals(3, outer)
        // Reversed, the same outline draws the same faces.
        val other = pen(markerFrame(zoom = 18.0, pitch = 45.0, lift = 2.0))
        assertTrue(other.prism(floatArrayOf(5f, -2f, 5f, 2f, -5f, 2f, -5f, -2f), 0, 4, 3.0, 0xffcc0000.toInt(), 0.96f))
        assertEquals(18, other.batch.count)
    }

    @Test
    fun picturesChangeHandsWithoutTheReaderSeeingAHalfWrittenOne() {
        class Picture : MarkerPicture {
            var value = 0
            override val atlasGeneration = 0
            override val empty
                get() = value == 0

            override fun paint(pen: MarkerPen, atlas: MarkerAtlas, table: MarkerAtlas.Table?) = Unit
        }
        val pictures = MarkerPictures { Picture() }
        val first = pictures.latest()
        assertTrue(first.empty)
        pictures.next().value = 1
        // Until it is published the reader keeps what it had.
        assertSame(first, pictures.latest())
        pictures.publish()
        val second = pictures.latest()
        assertEquals(1, second.value)
        assertSame(second, pictures.latest())
        // The writer never gets the picture the reader holds.
        repeat(4) {
            val writing = pictures.next()
            assertNotSame(second, writing)
            writing.value = 10 + it
            pictures.publish()
        }
        assertEquals(1, second.value)
        assertEquals(13, pictures.latest().value)
        assertFalse(pictures.latest().empty)
    }

    @Test
    fun aBatchKnowsWhichPartsOfTheScreenItReaches() {
        val pen = pen(markerFrame(zoom = 16.0))
        val batch = pen.batch
        assertFalse(batch.touches(-1f, -1f, 1f, 1f))
        val sprite =
            MarkerSprite().apply {
                u1 = 1f
                v1 = 1f
                width = 40f
                height = 20f
            }
        pen.sprite(0.0, 0.0, 0.0, sprite, 1.0, 0.5, 0.5, 0.0, 0.0, 1f)
        val x = (20 / (pen.camera.width / 2)).toFloat()
        val y = (10 / (pen.camera.height / 2)).toFloat()
        assertTrue(batch.touches(-1f, -1f, 1f, 1f))
        assertTrue("inside it", batch.touches(-0.1f * x, -0.1f * y, 0.1f * x, 0.1f * y))
        // Beside it on every side, then just into it.
        for ((dx, dy) in listOf(1f to 0f, -1f to 0f, 0f to 1f, 0f to -1f)) {
            fun box(gap: Float) =
                batch.touches(
                    (dx * (2f + gap) - 1f) * x,
                    (dy * (2f + gap) - 1f) * y,
                    (dx * (2f + gap) + 1f) * x,
                    (dy * (2f + gap) + 1f) * y,
                )
            assertFalse("$dx $dy", box(0.05f))
            assertTrue("$dx $dy", box(-0.05f))
        }
        // The second shape counts as well.
        pen.sprite(100 / pen.camera.world, 0.0, 0.0, sprite, 1.0, 0.5, 0.5, 0.0, 0.0, 1f)
        assertTrue(batch.touches(4.5f * x, -y, 5.5f * x, y))
        batch.clear()
        assertFalse(batch.touches(-1f, -1f, 1f, 1f))
        // Behind the eye: no place to compare, so it may be anywhere.
        repeat(3) { batch.vertex(0.0, 0.0, -1.0, 0f, 0f, 0, 0, MarkerBatch.SOLID, 0f, 0f, 0f) }
        assertTrue(batch.touches(0.9f, 0.9f, 1f, 1f))
    }

    @Test
    fun theReaderCountsThePicturesItTakesOver() {
        val pictures = MarkerPictures {
            object : MarkerPicture {
                override val atlasGeneration = 0
                override val empty = false

                override fun paint(pen: MarkerPen, atlas: MarkerAtlas, table: MarkerAtlas.Table?) = Unit
            }
        }
        pictures.latest()
        assertEquals(0, pictures.taken)
        pictures.publish()
        assertEquals("not before the reader looks", 0, pictures.taken)
        repeat(3) { pictures.latest() }
        assertEquals(1, pictures.taken)
        repeat(2) { pictures.publish() }
        pictures.latest()
        assertEquals(2, pictures.taken)
    }

    @Test
    fun theWriterCanReadWhatItLastPublished() {
        class Picture : MarkerPicture {
            var value = 0
            override val atlasGeneration = 0
            override val empty
                get() = value == 0

            override fun paint(pen: MarkerPen, atlas: MarkerAtlas, table: MarkerAtlas.Table?) = Unit
        }
        val pictures = MarkerPictures { Picture() }
        assertNull(pictures.published())
        // Whether the reader takes a picture or misses it, the last one sent stays as it was until the next is sent.
        for ((i, taken) in listOf(false, true, true, false, false, true).withIndex()) {
            pictures.next().value = i + 1
            pictures.publish()
            if (taken) assertEquals(i + 1, pictures.latest().value)
            assertEquals(i + 1, pictures.published()!!.value)
            assertNotSame(pictures.published(), pictures.next())
        }
    }
}
