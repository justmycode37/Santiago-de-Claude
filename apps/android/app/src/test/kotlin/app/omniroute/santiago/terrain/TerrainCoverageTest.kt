package app.omniroute.santiago.terrain

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TerrainCoverageTest {
    // Bern as origin; a Pixel-like 1080×2400 screen at 2.625 px per dp (411 × 914 dp).
    private val frame = WorldFrame(46.9489, 7.4391)
    private val w = 1080
    private val h = 2400
    private val density = 2.625f

    private fun camera(zoom: Double, pitch: Double, bearing: Double = 0.0) =
        TerrainCamera(0.0, 0.0, 800.0, zoom, pitch, bearing)

    private fun inside(x: Double, y: Double, fp: Footprint): Boolean {
        val n = fp.xs.size
        for (i in 0 until n) {
            val ex = fp.xs[(i + 1) % n] - fp.xs[i]
            val ey = fp.ys[(i + 1) % n] - fp.ys[i]
            if (ex * (y - fp.ys[i]) - ey * (x - fp.xs[i]) < 0) return false
        }
        return true
    }

    private fun tileOf(x: Double, y: Double, z: Int) = TileMath.tile(frame.x01(x), frame.y01(y), z)

    /** Every visible ground point nearer than the end of the haze lies on a drawn tile: the edge is always hidden. */
    private fun assertCovered(cam: TerrainCamera, budget: Int) {
        val zi = TerrainScale.imageryZoom(cam.zoom, 18)
        val c = ViewCoverage.tiles(frame, cam, w, h, density, zi, budget)
        val fp = ViewCoverage.footprint(cam, w, h, density)
        val what =
            "pitch ${cam.pitchDeg} bearing ${cam.bearingDeg} zoom ${cam.zoom}: ${c.tiles.size} tiles, haze ${c.hazeStart}..${c.hazeEnd}"
        assertTrue(what, c.tiles.size <= budget)
        assertTrue(what, c.hazeStart < c.hazeEnd && c.hazeEnd.isFinite())
        val set = c.tiles.toHashSet()
        val minX = fp.xs.min()
        val maxX = fp.xs.max()
        val minY = fp.ys.min()
        val maxY = fp.ys.max()
        var checked = 0
        for (i in 0..120) for (j in 0..120) {
            val x = minX + (maxX - minX) * i / 120.0
            val y = minY + (maxY - minY) * j / 120.0
            if (!inside(x, y, fp)) continue
            if (hypot(x - c.centerX, y - c.centerY) >= c.hazeEnd * 0.999) continue
            checked++
            assertTrue("uncovered ground at $x, $y (pitch ${cam.pitchDeg})", tileOf(x, y, zi) in set)
        }
        assertTrue("$what, $checked checked", checked > 50)
    }

    @Test
    fun footprintCornersAreTheScreenCorners() {
        val cam = camera(10.0, 55.0, 30.0)
        val fp = ViewCoverage.footprint(cam, w, h, density)
        assertFalse(fp.capped)
        assertTrue(fp.xs.size in 4..8)
        val proj = Projector(cam.viewProjection(w, h, density), w, h)
        val eye = cam.eye(h / density.toDouble())
        val (below, above) = ViewCoverage.reliefEnvelope(eye[2] - cam.targetZ)
        val lowPlane = cam.targetZ - below
        val highPlane = cam.targetZ + above
        for (i in fp.xs.indices) {
            val atLow = proj.project(fp.xs[i], fp.ys[i], lowPlane)
            val atHigh = proj.project(fp.xs[i], fp.ys[i], highPlane)
            fun isCorner(p: DoubleArray?) =
                p != null && (p[0] < 1.0 || p[0] > w - 1.0) && (p[1] < 1.0 || p[1] > h - 1.0)
            assertTrue(
                "vertex $i should project to a screen corner on the low or high slab plane",
                isCorner(atLow) || isCorner(atHigh),
            )
        }
        // Flat ground at all four corner pixel centres must sit inside the footprint (never cut off at the bottom
        // edge).
        for (sx in listOf(0.5, w - 0.5)) for (sy in listOf(0.5, h - 0.5)) {
            val hit = proj.ground(sx, sy, cam.targetZ)!!
            assertTrue("screen corner ($sx, $sy) on target plane must lie inside footprint", inside(hit[0], hit[1], fp))
        }
        // Tilted: the far edge is wider than the near one and lies ahead of the target.
        assertEquals(eye[0], fp.eyeX, 1e-6)
        assertTrue(
            fp.xs.indices.any {
                hypot(fp.xs[it] - eye[0], fp.ys[it] - eye[1]) > cam.distance(h / density.toDouble()) * 1.5
            },
        )
    }

    @Test
    fun viewIsCoveredUpToTheHazeAtEveryTilt() {
        for (pitch in listOf(0.0, 30.0, 55.0, 65.0, 72.0)) for (bearing in listOf(0.0, 40.0)) {
            assertCovered(camera(8.6, pitch, bearing), 49)
            assertCovered(camera(12.3, pitch, bearing), 25)
        }
    }

    @Test
    fun steepViewsReachTheHorizonAndFadeThere() {
        val cam = camera(11.0, 72.0)
        val fp = ViewCoverage.footprint(cam, w, h, density)
        assertTrue(fp.capped)
        val c = ViewCoverage.tiles(frame, cam, w, h, density, TerrainScale.imageryZoom(cam.zoom, 18), 49)
        assertTrue(c.hazeEnd <= cam.distance(h / density.toDouble()) * ViewCoverage.FAR + 1e-6)
    }

    @Test
    fun topDownViewStaysClear() {
        val cam = camera(12.0, 0.0)
        val c = ViewCoverage.tiles(frame, cam, w, h, density, TerrainScale.imageryZoom(cam.zoom, 18), 49)
        val fp = ViewCoverage.footprint(cam, w, h, density)
        val farthest = fp.xs.indices.maxOf { hypot(fp.xs[it] - c.centerX, fp.ys[it] - c.centerY) }
        assertTrue("no haze on screen looking straight down", c.hazeStart > farthest)
        assertEquals(tileOf(0.0, 0.0, TerrainScale.imageryZoom(cam.zoom, 18)), c.tiles.first())
    }

    @Test
    fun defaultTiltSeesClearLandToTheTopOfTheScreen() {
        // The reported case: a route-wide view at 55°. With the full budget the drawn land reaches the
        // top edge; on a low-memory budget it still reaches well past the target.
        for (zoom in listOf(8.0, 8.4, 8.6, 9.0, 9.5)) {
            val cam = camera(zoom, 55.0)
            val zi = TerrainScale.imageryZoom(cam.zoom, 18)
            val fp = ViewCoverage.footprint(cam, w, h, density)
            val farthest = fp.xs.indices.maxOf { hypot(fp.xs[it] - fp.eyeX, fp.ys[it] - fp.eyeY) }
            val full = ViewCoverage.tiles(frame, cam, w, h, density, zi, 49)
            assertTrue("zoom $zoom", full.hazeEnd >= farthest)
            val low = ViewCoverage.tiles(frame, cam, w, h, density, zi, 25)
            assertTrue(low.hazeEnd > hypot(cam.targetX - low.centerX, cam.targetY - low.centerY) * 1.3)
        }
    }

    @Test
    fun targetStaysOutOfTheHazeWhenCoverageAllows() {
        val cam = camera(8.6, 55.0)
        val c = ViewCoverage.tiles(frame, cam, w, h, density, TerrainScale.imageryZoom(cam.zoom, 18), 49)
        assertTrue(hypot(cam.targetX - c.centerX, cam.targetY - c.centerY) <= c.hazeStart)
    }

    @Test
    fun hazeRangeRules() {
        val (s, e) = ViewCoverage.haze(1000.0, 3000.0, capped = false, targetDistance = 400.0, pitchDeg = 55.0)
        assertEquals(1000.0, e, 0.0)
        assertTrue(s in 550.0..880.0)
        val (_, cappedEnd) =
            ViewCoverage.haze(Double.POSITIVE_INFINITY, 3000.0, capped = true, targetDistance = 400.0, pitchDeg = 72.0)
        assertEquals(3000.0, cappedEnd, 0.0)
        val (openStart, _) =
            ViewCoverage.haze(Double.POSITIVE_INFINITY, 3000.0, capped = false, targetDistance = 400.0, pitchDeg = 55.0)
        assertTrue(openStart < 3000.0) // a light distance haze on the far ground
    }

    @Test
    fun rectPolygonOverlap() {
        val (xs, ys) =
            ViewCoverage.hull(doubleArrayOf(0.0, 10.0, 10.0, 0.0, 5.0), doubleArrayOf(0.0, 0.0, 10.0, 10.0, 5.0))
        assertEquals(4, xs.size)
        assertTrue(ViewCoverage.rectHitsPolygon(9.0, 9.0, 12.0, 12.0, xs, ys))
        assertTrue(ViewCoverage.rectHitsPolygon(-5.0, -5.0, 15.0, 15.0, xs, ys))
        assertFalse(ViewCoverage.rectHitsPolygon(11.0, 0.0, 12.0, 1.0, xs, ys))
        // A triangle: the box next to its slanted side does not touch it.
        val (tx, ty) = ViewCoverage.hull(doubleArrayOf(0.0, 10.0, 0.0), doubleArrayOf(0.0, 0.0, 10.0))
        assertFalse(ViewCoverage.rectHitsPolygon(6.0, 6.0, 9.0, 9.0, tx, ty))
        assertTrue(ViewCoverage.rectHitsPolygon(4.0, 4.0, 9.0, 9.0, tx, ty))
    }

    @Test
    fun hazeColourFollowsTheCameraGeometry() {
        // The shader's k at a pixel row is the tangent of that ray's angle above the horizon.
        for (pitch in listOf(20.0, 55.0, 72.0)) {
            val cam = camera(10.0, pitch)
            val hDp = h / density.toDouble()
            val proj = Projector(cam.viewProjection(w, h, density), w, h)
            val eye = cam.eye(hDp)
            val view = TerrainShaders.view(pitch, h)
            for (ahead in listOf(0.6, 1.0, 2.0)) {
                val dist = cam.distance(hDp) * ahead
                val b = cam.bearingDeg * PI / 180
                val x = cam.targetX + sin(b) * (dist - cam.distance(hDp) * sin(pitch * PI / 180))
                val y = cam.targetY + cos(b) * (dist - cam.distance(hDp) * sin(pitch * PI / 180))
                val p = proj.project(x, y, cam.targetZ) ?: continue
                if (p[1] !in 0.0..h.toDouble()) continue
                val expected = (cam.targetZ - eye[2]) / hypot(x - eye[0], y - eye[1])
                assertEquals("pitch $pitch, ${ahead}d", expected, TerrainShaders.elevationTan(view, h - p[1]), 1e-3)
            }
        }
        // Above the horizon at the top of a 72° view, below it at the bottom.
        val v = TerrainShaders.view(72.0, h)
        assertTrue(TerrainShaders.elevationTan(v, h.toDouble()) > 0)
        assertTrue(TerrainShaders.elevationTan(v, 0.0) < 0)
    }

    private fun safe() = SafeInsets(left = 32.0, top = 24.0 + 88.0, right = 80.0, bottom = 48.0 + 20.0 + 182.0)

    /** Bern to Zürich, about 95 km as the crow flies, bending north-east like the line. */
    private fun bernZurich(): Pair<DoubleArray, DoubleArray> {
        val lats = doubleArrayOf(46.9489, 47.0502, 47.2088, 47.3911, 47.3779)
        val lons = doubleArrayOf(7.4391, 7.6240, 7.8122, 8.0444, 8.5402)
        return DoubleArray(lons.size) { frame.x(lons[it]) } to DoubleArray(lats.size) { frame.y(lats[it]) }
    }

    @Test
    fun fitPutsTheWholeRouteClearOfTheControls() {
        val (xs, ys) = bernZurich()
        val start = TerrainCamera(0.0, 0.0, 0.0, 10.0, 55.0, 0.0)
        assertFalse(CameraFit.fits(start, xs, ys, w, h, density, safe()))
        val cam = CameraFit.fit(start, xs, ys, w, h, density, safe())!!
        assertEquals(55.0, cam.pitchDeg, 0.0)
        assertEquals(0.0, cam.bearingDeg, 0.0)
        assertTrue(CameraFit.fits(cam, xs, ys, w, h, density, safe()))
        // And it is not needlessly small: the route fills most of the safe area one way.
        val rect = CameraFit.safeRect(w, h, density, safe())
        val proj = Projector(cam.viewProjection(w, h, density), w, h)
        val pts = xs.indices.map { proj.project(xs[it], ys[it], cam.targetZ)!! }
        val fillX = (pts.maxOf { it[0] } - pts.minOf { it[0] }) / (rect[2] - rect[0])
        val fillY = (pts.maxOf { it[1] } - pts.minOf { it[1] }) / (rect[3] - rect[1])
        assertTrue("fill $fillX × $fillY", maxOf(fillX, fillY) > 0.8)
        // The right-hand button column (x > 925 px in the report) stays clear.
        assertTrue(pts.all { it[0] < w - 80 * density })
    }

    @Test
    fun fitWorksAtAnyHeadingAndForAPoint() {
        val (xs, ys) = bernZurich()
        for (bearing in listOf(0.0, 90.0, 200.0)) for (pitch in listOf(0.0, 45.0, 72.0)) {
            val cam = CameraFit.fit(TerrainCamera(0.0, 0.0, 0.0, 12.0, pitch, bearing), xs, ys, w, h, density, safe())
            assertNotNull(cam)
            assertTrue("bearing $bearing pitch $pitch", CameraFit.fits(cam!!, xs, ys, w, h, density, safe()))
        }
        val one =
            CameraFit.fit(
                TerrainCamera(5.0, 5.0, 0.0, 9.0, 55.0, 0.0),
                doubleArrayOf(100.0),
                doubleArrayOf(200.0),
                w,
                h,
                density,
                safe(),
            )!!
        assertTrue(one.zoom <= 16.0)
        assertTrue(CameraFit.fits(one, doubleArrayOf(100.0), doubleArrayOf(200.0), w, h, density, safe()))
    }

    @Test
    fun tightInsetsFallBackToTheScreen() {
        val r = CameraFit.safeRect(w, h, density, SafeInsets(300.0, 0.0, 300.0, 0.0))
        assertEquals(8.0 * density, r[0], 1e-9)
        assertEquals(w - 8.0 * density, r[2], 1e-9)
    }

    @Test
    fun samplingKeepsEnds() {
        val xs = DoubleArray(5000) { it.toDouble() }
        val (sx, _) = CameraFit.sample(xs, xs)
        assertEquals(400, sx.size)
        assertEquals(0.0, sx.first(), 0.0)
        assertEquals(4999.0, sx.last(), 0.0)
    }

    /** Every visible ground point nearer than the haze lies on exactly one mixed-level tile, with zero overlap. */
    private fun assertLodCovered(cam: TerrainCamera, tier: TerrainTier, sw: Int = w, sh: Int = h, sd: Float = density) {
        val c = ViewCoverage.lod(frame, cam, sw, sh, sd, tier.tileBudget, tier.splitPx(sd), tier.imageryMaxZoom)
        val fp = ViewCoverage.footprint(cam, sw, sh, sd)
        val what =
            "$tier pitch ${cam.pitchDeg} bearing ${cam.bearingDeg} zoom ${cam.zoom}: ${c.tiles.size} tiles, haze ${c.hazeStart}..${c.hazeEnd}"
        assertTrue(what, c.tiles.isNotEmpty() && c.tiles.size <= tier.tileBudget)
        assertTrue(what, c.tiles.all { it.valid && it.z <= tier.imageryMaxZoom })
        assertTrue(what, c.hazeStart < c.hazeEnd && c.hazeEnd.isFinite())
        for (i in c.tiles.indices) for (j in i + 1 until c.tiles.size) {
            assertFalse(
                "overlapping tiles ${c.tiles[i]} and ${c.tiles[j]}",
                TileFallback.isAncestorOrSelf(c.tiles[i], c.tiles[j]) ||
                    TileFallback.isAncestorOrSelf(c.tiles[j], c.tiles[i]),
            )
        }
        val minX = fp.xs.min()
        val maxX = fp.xs.max()
        val minY = fp.ys.min()
        val maxY = fp.ys.max()
        var checked = 0
        for (i in 0..100) for (j in 0..100) {
            val x = minX + (maxX - minX) * i / 100.0
            val y = minY + (maxY - minY) * j / 100.0
            if (!inside(x, y, fp)) continue
            if (hypot(x - c.centerX, y - c.centerY) >= c.hazeEnd * 0.999) continue
            checked++
            assertEquals("ground point ($x, $y) in $what", 1, c.tiles.count { tileOf(x, y, it.z) == it })
        }
        assertTrue("$what, $checked checked", checked > 50)
    }

    @Test
    fun lodCoversViewWithoutOverlapAcrossTiersAndTilts() {
        for (tier in TerrainTier.entries) {
            for (pitch in listOf(0.0, 30.0, 55.0, 72.0)) for (bearing in listOf(0.0, 40.0)) {
                assertLodCovered(camera(8.6, pitch, bearing), tier)
                assertLodCovered(camera(12.3, pitch, bearing), tier)
            }
            assertLodCovered(camera(15.2, 60.0, 25.0), tier)
        }
    }

    @Test
    fun lodStraightDownMatchesLegacyZoomOnLowAndSharpensOnHigh() {
        val cam = camera(12.0, 0.0)
        val low =
            ViewCoverage.lod(
                frame,
                cam,
                w,
                h,
                density,
                TerrainTier.LOW.tileBudget,
                TerrainTier.LOW.splitPx(density),
                TerrainTier.LOW.imageryMaxZoom,
            )
        val lowCenter = low.tiles.single { tileOf(0.0, 0.0, it.z) == it }
        assertEquals(TerrainScale.imageryZoom(12.0, TerrainTier.LOW.imageryMaxZoom), lowCenter.z)
        assertEquals(TerrainTier.LOW.targetImageryZoom(12.0, density), lowCenter.z)

        val hiDensity = 3.5f
        val high =
            ViewCoverage.lod(
                frame,
                cam,
                1440,
                3120,
                hiDensity,
                TerrainTier.HIGH.tileBudget,
                TerrainTier.HIGH.splitPx(hiDensity),
                TerrainTier.HIGH.imageryMaxZoom,
            )
        val highCenter = high.tiles.single { tileOf(0.0, 0.0, it.z) == it }
        assertTrue("HIGH should sharpen beyond legacy (${highCenter.z} vs ${lowCenter.z})", highCenter.z > lowCenter.z)
        assertEquals(TerrainTier.HIGH.targetImageryZoom(12.0, hiDensity), highCenter.z)
    }

    @Test
    fun lodRefinesNearEyeAndReachesFurtherThanFixedZoom() {
        val cam = camera(12.0, 68.0)
        for (tier in listOf(TerrainTier.NORMAL, TerrainTier.HIGH)) {
            val mixed =
                ViewCoverage.lod(frame, cam, w, h, density, tier.tileBudget, tier.splitPx(density), tier.imageryMaxZoom)
            assertTrue(
                "nearest tile finer than farthest (${mixed.tiles.first().z} vs ${mixed.tiles.last().z})",
                mixed.tiles.first().z > mixed.tiles.last().z,
            )
            val legacy =
                ViewCoverage.tiles(
                    frame,
                    cam,
                    w,
                    h,
                    density,
                    TerrainScale.imageryZoom(cam.zoom, tier.imageryMaxZoom),
                    tier.tileBudget,
                )
            assertTrue(
                "lod hazeEnd ${mixed.hazeEnd} >= legacy ${legacy.hazeEnd}",
                mixed.hazeEnd >= legacy.hazeEnd - 1e-3,
            )
        }
    }

    @Test
    fun bernCloseUpCoversBottomEdgeAndForegroundSlopesWithoutSkyWedge() {
        val bern = WorldFrame(46.94879, 7.43910)
        val targetZ = bern.z(540.0, 0.0)
        for (zoom in listOf(15.4, 16.2)) {
            val cam = TerrainCamera(0.0, 0.0, targetZ, zoom, 55.0, 0.0)
            val proj = Projector(cam.viewProjection(w, h, density), w, h)
            val fp = ViewCoverage.footprint(cam, w, h, density)
            for (tier in TerrainTier.entries) {
                val cov =
                    ViewCoverage.lod(
                        bern,
                        cam,
                        w,
                        h,
                        density,
                        tier.tileBudget,
                        tier.splitPx(density),
                        tier.imageryMaxZoom,
                    )
                assertTrue("$tier z=$zoom within budget", cov.tiles.size <= tier.tileBudget)
                // Flat Bahnhof (0 m), Kleine Schanze rise (+15 m), steep foreground slope (+60 m), Aare gorge (-40 m).
                for (deltaMetres in listOf(-40.0, 0.0, 15.0, 60.0)) {
                    val planeZ = bern.z(540.0 + deltaMetres, 0.0)
                    for (sx in listOf(0.5, w * 0.5, w - 0.5)) {
                        val hit = proj.ground(sx, h - 0.5, planeZ)!!
                        assertTrue("$tier z=$zoom dz=${deltaMetres}m sx=$sx in footprint", inside(hit[0], hit[1], fp))
                        val covering = cov.tiles.count { TileMath.tile(bern.x01(hit[0]), bern.y01(hit[1]), it.z) == it }
                        assertEquals("$tier z=$zoom dz=${deltaMetres}m sx=$sx covered once", 1, covering)
                    }
                }
            }
            // NORMAL reaches z=18 in the foreground even at z=15.4 and refines road detail at z=16.2 within budget.
            val normal =
                ViewCoverage.lod(
                    bern,
                    cam,
                    w,
                    h,
                    density,
                    TerrainTier.NORMAL.tileBudget,
                    TerrainTier.NORMAL.splitPx(density),
                    TerrainTier.NORMAL.imageryMaxZoom,
                )
            assertTrue("NORMAL z=$zoom should include z=18 foreground tiles", normal.tiles.any { it.z == 18 })
        }
    }

    @Test
    fun steepTiltCoversSideEdgesUpToHorizonFarClip() {
        val cam = camera(12.0, 72.0, 25.0)
        val fp = ViewCoverage.footprint(cam, w, h, density)
        assertTrue(fp.capped)
        val proj = Projector(cam.viewProjection(w, h, density), w, h)
        val far = cam.distance(h / density.toDouble()) * ViewCoverage.FAR
        for (sx in listOf(0.5, w - 0.5)) {
            for (sy in listOf(h * 0.25, h * 0.5, h * 0.75, h - 0.5)) {
                val hit = proj.ground(sx, sy, cam.targetZ) ?: continue
                if (hypot(hit[0] - fp.eyeX, hit[1] - fp.eyeY) > far * 0.999) continue
                assertTrue("side ray ($sx, $sy) within far must lie inside footprint", inside(hit[0], hit[1], fp))
            }
        }
    }
}
