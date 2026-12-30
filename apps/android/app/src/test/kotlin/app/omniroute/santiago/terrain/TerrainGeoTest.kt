package app.omniroute.santiago.terrain

import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class TerrainGeoTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun distancesRoundInsteadOfDroppingNearlyAKilometre() {
        assertEquals("15 km", TerrainScale.distanceLabel(14999.9))
        assertEquals("14 km", TerrainScale.distanceLabel(14490.0))
        assertEquals("7.5 km", TerrainScale.distanceLabel(7499.0))
        assertEquals("512 m", TerrainScale.distanceLabel(511.8))
    }

    @Test
    fun compassUsesTheLocalWordForEastAndWestAndWraps() {
        assertEquals("N", terrainDirection(360, "en"))
        assertEquals("N", terrainDirection(22, "de"))
        assertEquals("NO", terrainDirection(23, "de-CH"))
        assertEquals("O", terrainDirection(90, "de"))
        assertEquals("E", terrainDirection(90, "it"))
        assertEquals("O", terrainDirection(-90, "it"))
        assertEquals("SO", terrainDirection(225, "fr"))
        assertEquals("NW", terrainDirection(-45, "en"))
    }

    private val frame = WorldFrame(46.5, 8.0)

    private fun terrarium(metres: Double): Int {
        val v = ((metres + 32_768.0) * 256).toLong()
        return (0xFF shl 24) or
            (((v shr 16) and 255).toInt() shl 16) or
            (((v shr 8) and 255).toInt() shl 8) or
            (v and 255).toInt()
    }

    @Test
    fun mercatorRoundTripsAndOriginIsZero() {
        assertEquals(0.0, frame.x(8.0), 1e-6)
        assertEquals(0.0, frame.y(46.5), 1e-6)
        for ((lat, lon) in listOf(46.0 to 7.0, 47.8 to 10.4, -33.4 to -70.6)) {
            assertEquals(lat, frame.lat(frame.y(lat)), 1e-9)
            assertEquals(lon, frame.lon(frame.x(lon)), 1e-9)
        }
        // North is +y, east is +x.
        assertTrue(frame.y(46.6) > 0)
        assertTrue(frame.x(8.1) > 0)
    }

    @Test
    fun heightsAreStretchedLikeMercatorLengths() {
        val y = frame.y(46.5)
        assertEquals(1000.0 / kotlin.math.cos(Math.toRadians(46.5)), frame.z(1000.0, y), 1e-6)
        assertEquals(1000.0, frame.height(frame.z(1000.0, y), y), 1e-9)
    }

    @Test
    fun tilesContainTheirPointsAndParentsNest() {
        val t = TileMath.tile(Mercator.x01(8.0), Mercator.y01(46.5), 13)
        val b = TileMath.bounds(t, frame)
        assertTrue(b[0] <= 0.0 && 0.0 < b[2])
        assertTrue(b[3] < 0.0 && 0.0 <= b[1])
        assertEquals(TileMath.size(13), b[2] - b[0], 1e-6)
        val p = t.parent(11)
        assertEquals(t.x shr 2, p.x)
        assertEquals(t.y shr 2, p.y)
        assertEquals(TileXY(0, 0, 0), TileMath.tile(1.5, -3.0, 0))
    }

    @Test
    fun visibleSquareIsNearestFirstAndClipped() {
        val tiles = TileMath.around(frame, 0.0, 0.0, 12, 3, 0.0, 0.0)
        assertEquals(49, tiles.size)
        assertEquals(TileMath.tile(frame.ox, frame.oy, 12), tiles.first())
        val edge = TileMath.around(WorldFrame(84.9, -179.9), 0.0, 0.0, 3, 2, 0.0, 0.0)
        assertTrue(edge.all { it.valid })
        assertTrue(edge.size < 25)
    }

    @Test
    fun terrariumDecodesKnownHeights() {
        fun height(pixel: Int) = Terrarium.decode(TileXY(0, 0, 0), IntArray(4) { pixel }, 2, 2, 2).heights[0].toDouble()

        assertEquals(0.0, height(terrarium(0.0)), 1e-9)
        assertEquals(1000.0, height(0xFF83E800.toInt()), 1e-9)
        assertEquals(4634.5, height(terrarium(4634.5)), 1 / 256.0)
        assertEquals(-12.25, height(terrarium(-12.25)), 1 / 256.0)
    }

    @Test
    fun decodeAveragesWhenShrinkingAndKeepsRowOrder() {
        val px = IntArray(16) { i -> terrarium(if (i < 8) 100.0 else 300.0) } // top two rows 100 m, bottom 300 m
        px[0] = terrarium(140.0)
        val dem = Terrarium.decode(TileXY(1, 0, 0), px, 4, 4, 2)
        assertEquals(2, dem.size)
        assertEquals(110.0, dem.heights[0].toDouble(), 1e-3)
        assertEquals(300.0, dem.heights[2].toDouble(), 1e-3)
    }

    @Test
    fun decodeRefusesMissingOrImpossibleHeights() {
        val px = IntArray(4) { terrarium(500.0) }
        px[3] = 0x00000000
        try {
            Terrarium.decode(TileXY(0, 0, 0), px, 2, 2, 2)
            fail()
        } catch (_: IllegalArgumentException) {}
        val bad = IntArray(4) { terrarium(500.0) }
        bad[1] = 0xFFFFFFFF.toInt() // 32767 m
        try {
            Terrarium.decode(TileXY(0, 0, 0), bad, 2, 2, 2)
            fail()
        } catch (_: IllegalArgumentException) {}
        try {
            Terrarium.decode(TileXY(0, 0, 0), IntArray(6), 3, 2, 2)
            fail()
        } catch (_: IllegalArgumentException) {}
    }

    @Test
    fun bilinearSamplingUsesPixelCentres() {
        val dem = DemTile(TileXY(0, 0, 0), 2, floatArrayOf(0f, 100f, 200f, 300f))
        assertEquals(0.0, dem.sample(0.0, 0.0), 1e-9) // clamped to the first centre
        assertEquals(0.0, dem.sample(0.25, 0.25), 1e-9)
        assertEquals(150.0, dem.sample(0.5, 0.5), 1e-9)
        assertEquals(300.0, dem.sample(1.0, 1.0), 1e-9)
    }

    @Test
    fun heightFieldFallsBackToCoarserTilesAndNeverInvents() {
        val coarse = TileMath.tile(frame.ox, frame.oy, 9)
        val dem = DemTile(coarse, 2, floatArrayOf(800f, 800f, 800f, 800f))
        val field = HeightField(frame) { if (it == coarse) dem else null }
        assertEquals(800.0, field.metres(0.0, 0.0, 12)!!, 1e-9)
        assertNull(field.metres(0.0, 0.0, 12, fallback = 2))
        assertNull(HeightField(frame) { null }.metres(0.0, 0.0, 12))
    }

    @Test
    fun targetProjectsToScreenCentreAndGroundCastInverts() {
        for (pitch in listOf(0.0, 45.0, 70.0)) for (bearing in listOf(0.0, 90.0, 233.0)) {
            val cam = TerrainCamera(1200.0, -800.0, 500.0, 13.0, pitch, bearing)
            val proj = Projector(cam.viewProjection(1080, 2200, 2.75f), 1080, 2200)
            val c = proj.project(cam.targetX, cam.targetY, cam.targetZ)!!
            assertEquals(540.0, c[0], 1e-6)
            assertEquals(1100.0, c[1], 1e-6)
            val g = proj.ground(300.0, 1500.0, cam.targetZ)!!
            val back = proj.project(g[0], g[1], g[2])!!
            assertEquals(300.0, back[0], 1e-4)
            assertEquals(1500.0, back[1], 1e-4)
        }
    }

    @Test
    fun bearingPutsHeadingAtScreenTop() {
        val cam = TerrainCamera(0.0, 0.0, 0.0, 14.0, 0.0, 90.0)
        val proj = Projector(cam.viewProjection(1000, 1000, 1f), 1000, 1000)
        val east = proj.project(100.0, 0.0, 0.0)!!
        assertEquals(500.0, east[0], 1e-6)
        assertTrue(east[1] < 500.0)
    }

    @Test
    fun pointsBehindTheCameraAreNotProjected() {
        val cam = TerrainCamera(0.0, 0.0, 0.0, 14.0, 70.0, 0.0)
        val proj = Projector(cam.viewProjection(1000, 1000, 1f), 1000, 1000)
        assertNull(proj.project(0.0, -1e6, 0.0))
        // 70° + half the 36.87° field of view stays below the horizon; 72° does not.
        assertNotNull(proj.ground(500.0, 0.0, 0.0))
        val steep = TerrainCamera(0.0, 0.0, 0.0, 14.0, 72.0, 0.0)
        assertNull(Projector(steep.viewProjection(1000, 1000, 1f), 1000, 1000).ground(500.0, 0.0, 0.0))
    }

    @Test
    fun zoomMatchesMapLibreScaleAtTheTarget() {
        val cam = TerrainCamera(0.0, 0.0, 0.0, 12.0, 0.0, 0.0)
        val proj = Projector(cam.viewProjection(800, 800, 1f), 800, 800)
        val a = proj.project(0.0, 0.0, 0.0)!!
        val b = proj.project(cam.unitsPerDp * 100, 0.0, 0.0)!!
        assertEquals(100.0, b[0] - a[0], 1e-6)
    }

    @Test
    fun panFollowsTheFinger() {
        val north = TerrainCamera(0.0, 0.0, 0.0, 14.0, 0.0, 0.0)
        val moved = north.panBy(10.0, 0.0) // finger right: the land moves right, the target left (west)
        assertTrue(moved.targetX < 0 && abs(moved.targetY) < 1e-9)
        val east = north.copy(bearingDeg = 90.0).panBy(0.0, 10.0) // finger down while facing east: target moves east
        assertTrue(east.targetX > 0 && abs(east.targetY) < 1e-6)
    }

    @Test
    fun limitsAreKept() {
        val cam = TerrainCamera(0.0, 0.0, 0.0, 12.0, 60.0, 350.0)
        assertEquals(MAX_PITCH, cam.tiltBy(90.0).pitchDeg, 0.0)
        assertEquals(MIN_PITCH, cam.tiltBy(-90.0).pitchDeg, 0.0)
        assertEquals(MAX_ZOOM, cam.zoomBy(40.0).zoom, 0.0)
        assertEquals(10.0, cam.rotateBy(20.0).bearingDeg, 1e-9)
        assertEquals(340.0, cam.rotateBy(-10.0).bearingDeg, 1e-9)
    }

    @Test
    fun cameraBacksOffATiltIntoAMountain() {
        val cam = TerrainCamera(0.0, 0.0, 0.0, 14.0, 72.0, 0.0)
        val wall = cam.clearOfGround(800.0) { _, y -> if (y < 0) 2500.0 else 0.0 }
        assertTrue(wall.pitchDeg < 72.0)
        val eye = wall.eye(800.0)
        assertTrue(eye[2] >= 2500.0 || wall.pitchDeg == 0.0)
        assertEquals(72.0, cam.clearOfGround(800.0) { _, _ -> null }.pitchDeg, 0.0)
    }

    @Test
    fun matrixInverseIsAnInverse() {
        val m = TerrainCamera(10.0, 20.0, 30.0, 11.0, 40.0, 70.0).viewProjection(640, 480, 1.5f)
        val id = Mat4.multiply(m, Mat4.invert(m)!!)
        for (i in 0..15) assertEquals(if (i % 5 == 0) 1.0 else 0.0, id[i], 1e-6)
        assertNull(Mat4.invert(DoubleArray(16)))
    }

    @Test
    fun scaleBarPicksRoundDistances() {
        val bar = TerrainScale.bar(7.3)!! // 7.3 m per dp, at most 96 dp
        assertEquals(500.0, bar.metres, 1e-9)
        assertEquals("500 m", bar.label)
        assertEquals("2 km", TerrainScale.bar(25.0)!!.label)
        assertEquals("1.5 km", TerrainScale.distanceLabel(1500.0))
        assertEquals("12 km", TerrainScale.distanceLabel(12_345.0))
        assertNull(TerrainScale.bar(0.0))
        assertNull(TerrainScale.bar(Double.NaN))
    }

    @Test
    fun zoomLevelsForTilesAreBounded() {
        assertEquals(14, TerrainScale.imageryZoom(13.0, 18))
        assertEquals(18, TerrainScale.imageryZoom(17.5, 18))
        assertEquals(16, TerrainScale.imageryZoom(17.5, 16))
        assertEquals(12, TerrainScale.demZoom(14))
        assertEquals(13, TerrainScale.demZoom(18))
        assertEquals(0, TerrainScale.demZoom(1))
    }

    @Test
    fun fitZoomShowsTheWholeExtent() {
        val z = TerrainScale.fitZoom(20_000.0, 5_000.0, 400.0, 800.0, 0.0)
        val perDp = EARTH_CIRCUMFERENCE / (WORLD_TILE_DP * Math.pow(2.0, z))
        assertTrue(20_000.0 / perDp <= 400.0)
        assertTrue(TerrainScale.fitZoom(1e9, 1e9, 400.0, 800.0, 0.0) >= MIN_ZOOM)
        assertEquals(15.0, TerrainScale.fitZoom(0.0, 0.0, 400.0, 800.0, 0.0), 0.0)
        assertNotNull(TerrainScale.fitZoom(10.0, 10.0, 400.0, 800.0, 60.0))
    }
}
