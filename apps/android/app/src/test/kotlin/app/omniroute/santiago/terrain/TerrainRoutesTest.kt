package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.MapTrail
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkPoint
import kotlin.math.abs
import kotlin.math.hypot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TerrainRoutesTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private val frame = WorldFrame(46.5, 8.0)

    /** Google polyline encoding at precision 7, latitude first, as Kante sends it. */
    private fun encode(points: List<Coord>) = buildString {
        var lastLat = 0L
        var lastLon = 0L
        fun put(delta: Long) {
            var v = if (delta < 0) (delta shl 1).inv() else delta shl 1
            while (v >= 0x20) {
                append(((0x20 or (v and 0x1f).toInt()) + 63).toChar())
                v = v shr 5
            }
            append((v.toInt() + 63).toChar())
        }
        for (p in points) {
            put(p.latE7 - lastLat)
            put(p.lonE7 - lastLon)
            lastLat = p.latE7.toLong()
            lastLon = p.lonE7.toLong()
        }
    }

    private fun call(lat: Double, lon: Double, skipped: Boolean = false) =
        StopCall.newBuilder().setQuay(Quay.newBuilder().setPos(coord(lat, lon))).setSkipped(skipped).build()

    @Test
    fun colorsParse() {
        assertEquals(0xFFA1B2C3.toInt(), TerrainRoutes.parseColor("#a1b2c3"))
        assertEquals(0xFFA1B2C3.toInt(), TerrainRoutes.parseColor("A1B2C3"))
        assertEquals(0xFFAABBCC.toInt(), TerrainRoutes.parseColor("#abc"))
        assertEquals(0x80A1B2C3.toInt(), TerrainRoutes.parseColor("#80a1b2c3"))
        assertNull(TerrainRoutes.parseColor("red"))
        assertNull(TerrainRoutes.parseColor("#12345"))
        assertNull(TerrainRoutes.parseColor(null))
    }

    @Test
    fun pathsDropUnusableAndRepeatedPoints() {
        val points = listOf(coord(46.0, 7.0), coord(46.0, 7.0), Coord.getDefaultInstance(), coord(46.1, 7.1))
        val p = TerrainRoutes.path(points, 0, false, 4f, TerrainPath.Kind.TRAIL)!!
        assertEquals(2, p.size)
        assertNull(TerrainRoutes.path(listOf(coord(46.0, 7.0)), 0, false, 4f, TerrainPath.Kind.TRAIL))
    }

    @Test
    fun longPathsAreThinnedButKeepTheirEnds() {
        val points = (0 until 20_000).map { coord(46.0 + it * 1e-5, 7.0) }
        val p = TerrainRoutes.path(points, 0, false, 4f, TerrainPath.Kind.TRAIL)!!
        assertTrue(p.size <= MAX_PATH_POINTS + 1)
        assertEquals(46.0, p.lats.first(), 1e-7)
        assertEquals(46.0 + 19_999 * 1e-5, p.lats.last(), 1e-7)
    }

    @Test
    fun trailsKeepColourAndDash() {
        val t =
            TerrainRoutes.trails(
                listOf(MapTrail(listOf(coord(46.0, 7.0), coord(46.01, 7.0)), "#00ff00", dashed = true)),
            )
        assertEquals(0xFF00FF00.toInt(), t.single().color)
        assertTrue(t.single().dashed)
        // An unreadable colour still draws, in the fallback colour.
        assertEquals(
            1,
            TerrainRoutes.trails(listOf(MapTrail(listOf(coord(46.0, 7.0), coord(46.01, 7.0)), "nope"))).size,
        )
    }

    @Test
    fun journeyUsesRecordedPathOrStopsAndWalkGeometry() {
        val track = listOf(coord(46.0, 7.0), coord(46.05, 7.02), coord(46.1, 7.1))
        val ride =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setName("S1"))
                .setFrom(call(46.0, 7.0))
                .setTo(call(46.1, 7.1))
                .setPath(encode(track))
                .build()
        val straight =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setName("B"))
                .setFrom(call(46.1, 7.1))
                .addIntermediate(call(46.15, 7.15, skipped = true))
                .addIntermediate(call(46.2, 7.15))
                .setTo(call(46.3, 7.2))
                .build()
        val walk =
            Walk.newBuilder()
                .setFrom(WalkPoint.newBuilder().setPos(coord(46.3, 7.2)))
                .setTo(WalkPoint.newBuilder().setPos(coord(46.31, 7.21)))
                .build()
        val journey =
            Journey.newBuilder()
                .addLegs(Leg.newBuilder().setRide(ride))
                .addLegs(Leg.newBuilder().setRide(straight))
                .addLegs(Leg.newBuilder().setWalk(walk))
                .build()
        val paths = TerrainRoutes.journey(journey)
        assertEquals(3, paths.size)
        assertEquals(3, paths[0].size)
        assertFalse(paths[0].dashed)
        assertEquals(46.05, paths[0].lats[1], 1e-7)
        assertEquals(3, paths[1].size) // the skipped stop is left out
        assertTrue(paths[1].dashed) // no track: a straight guess
        assertEquals(TerrainPath.Kind.WALK, paths[2].kind)
        assertTrue(paths[2].dashed)
        assertTrue(TerrainRoutes.journey(null).isEmpty())
    }

    @Test
    fun haversineMatchesAKnownDistance() {
        // One degree of latitude is about 111.2 km.
        assertEquals(111_195.0, TerrainRoutes.haversine(46.0, 7.0, 47.0, 7.0), 50.0)
    }

    @Test
    fun densifyBoundsSegmentLengthAndPointCount() {
        val path =
            TerrainRoutes.path(listOf(coord(46.5, 8.0), coord(46.5, 8.1)), 0, false, 4f, TerrainPath.Kind.TRAIL)!!
        val w = Drape.densify(frame, path, 100.0, 10_000)
        for (i in 1 until w.xs.size) assertTrue(hypot(w.xs[i] - w.xs[i - 1], w.ys[i] - w.ys[i - 1]) <= 100.0 + 1e-6)
        assertEquals(frame.x(8.1), w.xs.last(), 1e-6)
        assertEquals(w.distances.last(), frame.x(8.1), 1e-6)
        val tight = Drape.densify(frame, path, 1.0, 200)
        assertTrue(tight.xs.size <= 200)
    }

    @Test
    fun ribbonSkipsRunsWithoutHeights() {
        val path =
            TerrainRoutes.path((0..9).map { coord(46.5, 8.0 + it * 0.001) }, 0, false, 4f, TerrainPath.Kind.TRAIL)!!
        val w = Drape.densify(frame, path, 1e9, 100)
        val (data, strips) = Drape.ribbon(w) { x, _ -> if (x > frame.x(8.0035) && x < frame.x(8.0055)) null else 500.0 }
        assertEquals(2, strips.size)
        assertEquals(data.size / RIBBON_STRIDE, strips.sumOf { it[1] })
        for (s in strips) assertTrue(s[1] % 2 == 0 && s[1] >= 4)
        // Sides alternate and directions are unit length.
        assertEquals(-1f, data[5])
        assertEquals(1f, data[RIBBON_STRIDE + 5])
        assertEquals(1.0, hypot(data[3].toDouble(), data[4].toDouble()), 1e-5)
        val (none, noStrips) = Drape.ribbon(w) { _, _ -> null }
        assertEquals(0, none.size)
        assertTrue(noStrips.isEmpty())
    }

    @Test
    fun statsUseHysteresisAndOnlyClaimCompleteFigures() {
        val path =
            TerrainRoutes.path(listOf(coord(46.5, 8.0), coord(46.5, 8.02)), 0, false, 4f, TerrainPath.Kind.TRAIL)!!
        // Up 100 m with 1 m noise, then down 40.
        val s =
            RouteFigures.stats(
                listOf(path),
                { _, lon ->
                    val t = (lon - 8.0) / 0.02
                    val base = if (t < 0.5) 1000 + 200 * t else 1100 - 80 * (t - 0.5)
                    base + if ((t * 1000).toInt() % 2 == 0) 1.0 else -1.0
                },
            )!!
        assertTrue(abs(s.ascentM!! - 100) < 8)
        assertTrue(abs(s.descentM!! - 40) < 8)
        assertEquals(999.0, s.minM!!, 2.0)
        assertTrue(s.metres in 1500.0..1560.0)
        val partial = RouteFigures.stats(listOf(path), { _, lon -> if (lon < 8.01) 500.0 else null })!!
        // Half the route unknown: no figure claims to describe all of it.
        assertNull(partial.ascentM)
        assertNull(partial.maxM)
        assertNull(RouteFigures.stats(emptyList(), { _, _ -> 0.0 }))
    }

    @Test
    fun ridesGiveLengthButNoHeights() {
        // A ride through a tunnel under a 2000 m ridge: the surface above it is not its height.
        val ride =
            TerrainRoutes.path(listOf(coord(46.5, 8.0), coord(46.5, 8.05)), 0, false, 6f, TerrainPath.Kind.RIDE)!!
        val walk =
            TerrainRoutes.path(listOf(coord(46.5, 8.05), coord(46.5, 8.051)), 0, false, 4f, TerrainPath.Kind.WALK)!!
        val ridge = { _: Double, lon: Double ->
            HeightSample(if (lon < 8.05) 500 + 1500 * kotlin.math.sin((lon - 8.0) / 0.05 * Math.PI) else 500.0, 13)
        }
        val onlyRide = RouteFigures.measure(listOf(ride), ridge)!!
        assertTrue(onlyRide.metres > 3000)
        assertNull(onlyRide.ascentM)
        assertNull(onlyRide.maxM)
        val both = RouteFigures.measure(listOf(ride, walk), ridge)!!
        assertEquals(500.0, both.maxM!!, 1e-6)
        assertEquals(0.0, both.ascentM!!, 1e-6)
        assertTrue(!both.approximate)
    }

    @Test
    fun coarseElevationClaimsNoClimbAndGuessesAreMarked() {
        val walk = TerrainRoutes.path(listOf(coord(46.5, 8.0), coord(46.5, 8.02)), 0, true, 4f, TerrainPath.Kind.WALK)!!
        val slope = { z: Int -> { _: Double, lon: Double -> HeightSample(1000 + (lon - 8.0) * 5000, z) } }
        val fine = RouteFigures.measure(listOf(walk), slope(12))!!
        assertEquals(100.0, fine.ascentM!!, 4.0)
        assertTrue(fine.approximate)
        assertEquals(12, fine.demZoom)
        val mid = RouteFigures.measure(listOf(walk), slope(10))!!
        assertNull(mid.ascentM)
        assertEquals(1000.0, mid.minM!!, 1.0)
        val coarse = RouteFigures.measure(listOf(walk), slope(7))!!
        assertNull(coarse.minM)
        assertNull(coarse.ascentM)
        // A dashed trail is a style, not a guess.
        val trail =
            TerrainRoutes.path(listOf(coord(46.5, 8.0), coord(46.5, 8.02)), 0, true, 5f, TerrainPath.Kind.TRAIL)!!
        assertTrue(!RouteFigures.measure(listOf(trail), slope(12))!!.approximate)
    }

    @Test
    fun extentsCoverPathsAndExtras() {
        val path =
            TerrainRoutes.path(listOf(coord(46.5, 8.0), coord(46.6, 8.2)), 0, false, 4f, TerrainPath.Kind.TRAIL)!!
        val e = TerrainRoutes.extents(frame, listOf(path), listOf(46.4 to 7.9))!!
        assertEquals(frame.x(7.9), e[0], 1e-6)
        assertEquals(frame.y(46.6), e[3], 1e-6)
        assertNull(TerrainRoutes.extents(frame, emptyList()))
    }
}
