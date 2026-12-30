package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import java.io.File
import java.util.zip.GZIPInputStream
import kante.v1.BBox
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.tan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class StationMeshTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val bern = StationFrame(7.4391, 46.9488)
    private val corners =
        listOf(
            StationPoint(0.0, 0.0, 4.0),
            StationPoint(12.0, 0.0, 4.0),
            StationPoint(12.0, 8.0, 4.0),
            StationPoint(0.0, 8.0, 4.0),
        )

    private fun square(x: Double, y: Double, s: Double, z: Double = 0.0) =
        listOf(
            StationPoint(x, y, z),
            StationPoint(x + s, y, z),
            StationPoint(x + s, y + s, z),
            StationPoint(x, y + s, z),
        )

    private fun projection(pitch: Double = 0.0, bearing: Double = 0.0) =
        MapProjection3d(
            1000,
            1600,
            2.0,
            bern.longitude,
            bern.latitude,
            17.0,
            bearing,
            pitch,
            36.86989764584402,
            423.0,
            625.0,
        )

    @Test
    fun offsetsRespectTheModelFrameAndProjectToThePaddedTarget() {
        val east = 65.0
        val north = 20.0
        val vertex = floatArrayOf(0f, 0f, 0f, bern.x(east).toFloat(), bern.y(north).toFloat(), 0f)
        val xy = FloatArray(4)
        assertTrue(projection().project(bern, vertex, xy, IntArray(2)))
        assertEquals(423f, xy[0], 0.001f)
        assertEquals(625f, xy[1], 0.001f)
        val pixelsAround = 512.0 * 131072 * 2
        fun mercY(lat: Double) = ln(tan(PI / 4 + Math.toRadians(lat) / 2)) / (2 * PI)
        val y = mercY(bern.latitude + north / 110540) - mercY(bern.latitude)
        val x = east / (111320 * cos(Math.toRadians(bern.latitude))) / 360
        assertEquals(423 + x * pixelsAround, xy[2].toDouble(), 0.001)
        assertEquals(625 - y * pixelsAround, xy[3].toDouble(), 0.001)
        projection(bearing = 90.0).project(bern, vertex, xy, IntArray(2))
        assertEquals(423 - y * pixelsAround, xy[2].toDouble(), 0.001)
        assertEquals(625 - x * pixelsAround, xy[3].toDouble(), 0.001)
    }

    @Test
    fun pitchPlacesFloorsBelowAndRoofsAboveTheMapAndClipsBehindTheCamera() {
        val xyz = floatArrayOf(0f, 0f, -5f, 0f, 0f, 5f, 0f, -2000f, 0f)
        val xy = FloatArray(6)
        val clip = IntArray(3)
        val view = projection(pitch = 45.0)
        assertTrue(view.project(bern, xyz, xy, clip))
        assertTrue(xy[1] > 625 && xy[3] < 625)
        assertEquals(BEHIND_EYE, clip.last())
        assertFalse(view.project(bern, floatArrayOf(0f, -2000f, 0f), FloatArray(2), IntArray(1)))
        assertFalse(view.project(bern, floatArrayOf(3000f, 0f, 0f), FloatArray(2), IntArray(1)))
    }

    @Test
    fun aDoubleSidedRoofKeepsItsBorderWithoutShowingTheTriangulation() {
        val builder = StationMeshBuilder("roof", bern)
        builder.exterior(
            corners + StationPoint(0.01, 0.0, 4.0),
            intArrayOf(0, 1, 2, 2, 1, 4, 4, 2, 3, 3, 2, 0),
        )
        val mesh = builder.finish(emptyList())!!
        assertEquals(4 * 3, mesh.vertices.size)
        assertEquals(2 * 3, mesh.triangles.size)
        assertEquals(4 * 2, mesh.outlines.size)
        assertEquals(0, mesh.creases.size)
        assertEquals(1, mesh.roofSamples.size)
        assertTrue(mesh.shades.all { it in 256..511 })
    }

    @Test
    fun aGableKeepsTheRidgeAndCorruptIndicesAreRejected() {
        val builder = StationMeshBuilder("gable", bern)
        val peak = corners + StationPoint(6.0, 0.0, 9.0) + StationPoint(6.0, 8.0, 9.0)
        builder.exterior(peak, intArrayOf(0, 4, 5, 5, 3, 0, 4, 1, 2, 2, 5, 4))
        val mesh = builder.finish(emptyList())!!
        assertEquals(2, mesh.creases.size)
        assertEquals(12, mesh.outlines.size)
        assertThrows(IllegalArgumentException::class.java) { builder.exterior(peak, intArrayOf(0, 1, 6)) }
        val empty = StationMeshBuilder("empty", bern)
        empty.exterior(peak, intArrayOf(0, 0, 1))
        assertNull(empty.finish(emptyList()))
    }

    @Test
    fun thinCanopiesDoNotDrawDuplicateEdges() {
        val builder = StationMeshBuilder("canopy", bern)
        val faces = intArrayOf(0, 1, 2, 2, 3, 0)
        builder.exterior(corners, faces)
        builder.exterior(corners.map { it.copy(z = it.z - 0.25) }, faces)
        assertEquals(8, builder.finish(emptyList())!!.outlines.size)
    }

    @Test
    fun coplanarTJunctionSeamsAcrossSplitRoofAreDropped() {
        val builder = StationMeshBuilder("split", bern)
        // One large triangle (0, 2, 3) meets two smaller triangles (0, 1, 4) and (1, 2, 4) along diagonal (0, 2).
        val pts =
            listOf(
                StationPoint(0.0, 0.0, 10.0),
                StationPoint(20.0, 0.0, 10.0),
                StationPoint(20.0, 20.0, 10.0),
                StationPoint(0.0, 20.0, 10.0),
                StationPoint(10.0, 10.0, 10.0),
            )
        builder.exterior(pts, intArrayOf(0, 2, 3, 0, 1, 4, 1, 2, 4))
        val mesh = builder.finish(emptyList())!!
        assertEquals(8, mesh.outlines.size)
        assertEquals(0, mesh.creases.size)
    }

    @Test
    fun subdividedParallelSlabUndersideDoesNotDoubleEdges() {
        val builder = StationMeshBuilder("subdivided-slab", bern)
        // Top slab: 20x10 at z=6.0. Underside at z=5.75 split along its 20 m edge into two 10 m pieces.
        val pts =
            listOf(
                // Top (0..3)
                StationPoint(0.0, 0.0, 6.0),
                StationPoint(20.0, 0.0, 6.0),
                StationPoint(20.0, 10.0, 6.0),
                StationPoint(0.0, 10.0, 6.0),
                // Underside (4..9) with midpoints along y=0 and y=10
                StationPoint(0.0, 0.0, 5.75),
                StationPoint(10.0, 0.0, 5.75),
                StationPoint(20.0, 0.0, 5.75),
                StationPoint(20.0, 10.0, 5.75),
                StationPoint(10.0, 10.0, 5.75),
                StationPoint(0.0, 10.0, 5.75),
            )
        builder.exterior(
            pts,
            intArrayOf(
                0,
                1,
                2,
                0,
                2,
                3,
                4,
                5,
                8,
                4,
                8,
                9,
                5,
                6,
                7,
                5,
                7,
                8,
            ),
        )
        val mesh = builder.finish(emptyList())!!
        assertEquals(8, mesh.outlines.size)
        assertEquals(0, mesh.creases.size)
    }

    @Test
    fun overlappingExteriorMeshIsSkipped() {
        val builder = StationMeshBuilder("overlap", bern)
        val outer = square(0.0, 0.0, 30.0, z = 8.0)
        val inner = square(6.0, 6.0, 12.0, z = 12.0)
        val faces = intArrayOf(0, 1, 2, 0, 2, 3)
        builder.exterior(outer, faces)
        builder.exterior(inner, faces)
        val mesh = builder.finish(emptyList())!!
        assertEquals(2 * 3, mesh.triangles.size)
        assertEquals(8, mesh.outlines.size)
    }

    @Test
    fun floorShapesMergeAdjacentSlabsAndDropScraps() {
        val shapes =
            floorShapes(
                listOf(
                    square(0.0, 0.0, 20.0),
                    square(21.0, 0.0, 20.0),
                    square(70.0, 0.0, 20.0),
                    square(120.0, 0.0, 4.0),
                ),
            )
        val outers = shapes.filter { !it.hole }
        assertEquals(2, outers.size)
        assertTrue(floorShapes(listOf(square(0.0, 0.0, 4.0))).isEmpty())
    }

    @Test
    fun undergroundGeometryPartitionsBeforeAboveGroundAndGeneratesVeil() {
        val builder = StationMeshBuilder("layered", bern)
        builder.mergedLevel(-5.0, listOf(square(0.0, 0.0, 30.0, z = -5.0)))
        builder.exterior(square(0.0, 0.0, 20.0, z = 8.0), intArrayOf(0, 1, 2, 0, 2, 3))
        builder.path(listOf(StationPoint(5.0, 5.0, -5.0), StationPoint(10.0, 5.0, 0.0)), connector = true)
        builder.path(listOf(StationPoint(5.0, 15.0, 1.0), StationPoint(10.0, 15.0, 6.0)), connector = true)
        builder.column(StationPoint(4.0, 4.0, -5.0), StationPoint(4.0, 4.0, 0.0))
        builder.column(StationPoint(14.0, 4.0, 0.0), StationPoint(14.0, 4.0, 6.0))
        val mesh = builder.finish(emptyList())!!
        assertTrue(mesh.hasUnder)
        assertEquals(3, mesh.veil.size)
        assertTrue(mesh.veil.all { it.isNotEmpty() })
        assertEquals(0, mesh.underTriangles)
        assertEquals(0, mesh.underOutlines)
        assertEquals(2, mesh.underLinks)
        assertEquals(4, mesh.links.size)
        assertEquals(2, mesh.underColumns)
        assertEquals(4, mesh.columns.size)
        // Outlines of the 20x20 roof are chained into a continuous loop (end of edge i == start of edge i+1).
        for (i in 0 until mesh.outlines.size - 2 step 2) {
            assertEquals(mesh.outlines[i + 1], mesh.outlines[i + 2])
        }
    }

    @Test
    fun fallbackVolumesPreserveMeasuredBuildingsOnlyWhereUncovered() {
        val builder = StationMeshBuilder("fallback", bern)
        builder.stationFloors(listOf(square(0.0, 0.0, 100.0)))
        // Real roof covers (0..30, 0..30)
        builder.exterior(square(0.0, 0.0, 30.0, z = 10.0), intArrayOf(0, 1, 2, 0, 2, 3))
        // Fallback building under the real roof must be skipped
        assertFalse(builder.volume(square(5.0, 5.0, 20.0), base = 0.0, top = 10.0, canopy = false))
        // Fallback building outside the station's floors must be skipped
        assertFalse(builder.volume(square(150.0, 0.0, 20.0), base = 0.0, top = 10.0, canopy = false))
        // Uncovered station building and canopy over the station's floors are kept
        assertTrue(builder.volume(square(40.0, 10.0, 20.0), base = 0.0, top = 12.0, canopy = false))
        assertTrue(builder.volume(square(40.0, 50.0, 20.0), base = 5.0, top = 5.0, canopy = true))
        val mesh = builder.finish(emptyList())!!
        assertEquals(4 * 2, mesh.creases.size) // 4 vertical corners on the uncovered building, none on the canopy
        assertTrue(mesh.roofSamples.size >= 3)
        assertTrue(mesh.footprints.size >= 3)
    }

    @Test
    fun largeRoofEmitsSpatiallyDistributedRoofSamplesAndFootprints() {
        val builder = StationMeshBuilder("large-hall", bern)
        val cols = 6
        val rows = 4
        val step = 30.0
        val pts = ArrayList<StationPoint>()
        for (j in 0..rows) for (i in 0..cols) pts.add(StationPoint(i * step, j * step, 9.0))
        val idx = ArrayList<Int>()
        for (j in 0 until rows) for (i in 0 until cols) {
            val a = j * (cols + 1) + i
            val b = a + 1
            val c = a + (cols + 1) + 1
            val d = a + (cols + 1)
            idx.add(a)
            idx.add(b)
            idx.add(c)
            idx.add(a)
            idx.add(c)
            idx.add(d)
        }
        builder.exterior(pts, idx.toIntArray())
        val mesh = builder.finish(emptyList())!!
        assertTrue(
            "Expected multi-cell roofSamples for 180x120 m roof, got ${mesh.roofSamples.size}",
            mesh.roofSamples.size >= 4,
        )
        val spanX = mesh.roofSamples.maxOf { it.x } - mesh.roofSamples.minOf { it.x }
        val spanY = mesh.roofSamples.maxOf { it.y } - mesh.roofSamples.minOf { it.y }
        assertTrue("Expected samples spread across roof X ($spanX m)", spanX >= 90.0)
        assertTrue("Expected samples spread across roof Y ($spanY m)", spanY >= 60.0)
        assertTrue(mesh.footprints.isNotEmpty())
        assertEquals(2 * (cols + rows) * 2, mesh.outlines.size) // Internal grid seams dropped; only perimeter remains
    }

    @Test
    fun fadesAndLookPreserveWebMaterialAlphaHierarchyAndSmoothTilt() {
        val fades = StationFades()
        // Flat or zoomed out: invisible
        fades.update(zoom = 14.0, pitch = 45.0, hasRoute = false)
        assertEquals(0f, fades.shell, 1e-6f)
        fades.update(zoom = 17.0, pitch = 5.0, hasRoute = false)
        assertEquals(0f, fades.shell, 1e-6f)

        // Tilt 15° at zoom 15.0: shell leads with thinned strokes, interior details hidden
        fades.update(zoom = 15.0, pitch = 15.0, hasRoute = false)
        assertTrue(fades.shell > 0.3f)
        assertTrue(fades.floor < 0.05f)
        assertEquals(0f, fades.link, 1e-6f)
        assertEquals(0f, fades.room, 1e-6f)
        assertEquals(0f, fades.column, 1e-6f)
        assertTrue(fades.thin < 0.6f)

        // Deep tilt at close zoom: full hierarchy, route dims cleanly
        fades.update(zoom = 17.0, pitch = 45.0, hasRoute = false)
        val fullShell = fades.shell
        assertEquals(1f, fullShell, 1e-5f)
        assertEquals(1f, fades.floor, 1e-5f)
        assertEquals(1f, fades.link, 1e-5f)
        assertEquals(1f, fades.room, 1e-5f)
        assertEquals(1f, fades.column, 1e-5f)
        assertEquals(1f, fades.thin, 1e-5f)
        fades.update(zoom = 17.0, pitch = 45.0, hasRoute = true)
        assertEquals(0.62f, fades.shell, 1e-5f)

        // Material alpha hierarchy (both themes): shell > ridge > floor > room, glass stays single-pane translucent
        for (dark in listOf(true, false)) {
            val above = StationLook.palette(dark, under = false)
            assertTrue(above.shellAlpha > above.ridgeAlpha)
            assertTrue(above.ridgeAlpha > above.floorAlpha)
            assertTrue(above.floorAlpha > above.roomAlpha)
            assertTrue(above.maxGlassAlpha <= 0.25f)
            val wallAlpha = (above.shades[128] ushr 24) and 0xff
            val roofAlpha = (above.shades[256 + 128] ushr 24) and 0xff
            assertTrue("Roof glass should read stronger than wall at equal lighting", roofAlpha > wallAlpha)
        }

        // Smooth arrival fade-in
        assertEquals(0f, arrivalFade(0L, animate = true), 1e-6f)
        val mid = arrivalFade(130L, animate = true)
        assertTrue(mid in 0.45f..0.55f)
        assertEquals(1f, arrivalFade(260L, animate = true), 1e-6f)
        assertEquals(1f, arrivalFade(0L, animate = false), 1e-6f)
    }

    @Test
    fun actualStationAssetsSupplyRealRoofsAndOnlyExplicitUndergroundLevels() {
        val dir =
            listOf("build/santiagoAssets/public", "../../web/dist", "../web/dist").map(::File).firstOrNull {
                File(it, "stations3d/exterior/index.json").isFile
            }
        assumeTrue("Generate the web assets for this integration check", dir != null)
        val entries = dir!!.listFiles()!!
        val pack = entries.single { it.name.startsWith("platforms-") && it.extension == "bin" }
        val platforms = GZIPInputStream(pack.inputStream()).use { Platforms.decode(it.readBytes()) }
        val assets =
            StationAssets(
                platforms,
                File(dir, "stations3d").list()!!.first { it.startsWith("layouts-") },
                "station-ghosts",
            ) { name ->
                File(dir, name).readText()
            }
        val box = BBox.newBuilder().setSouthWest(coord(46.947, 7.436)).setNorthEast(coord(46.951, 7.442)).build()
        assertEquals("bern", assets.nearest(coord(46.9488, 7.4391), box).first())
        val station = assets.load("bern")!!
        assertTrue(station.profile!!.serves("8507000"))
        assertTrue(station.triangles.size > 1_000)
        assertTrue(station.plates.any { it.z < 0 } && station.plates.any { it.z > 0 })
        assertTrue(station.links.isNotEmpty())
        assertTrue(station.walls.isNotEmpty())
        assertTrue(station.columns.isNotEmpty())
        assertTrue(station.hasUnder && station.veil.size == 3)
        assertTrue(
            "Bern multi-tile roofs need distributed samples, got ${station.roofSamples.size}",
            station.roofSamples.size >= 12,
        )
        assertTrue(station.footprints.isNotEmpty())
        // Samples should cover the central Bern roof near the station origin as well as outer halls
        assertTrue(station.roofSamples.take(24).any { hypot(it.x - 20.0, it.y - 45.0) < 40.0 })
        assertTrue(station.credits.any { it.contains("Bern") })
        val hb = assets.load("zurich")!!
        assertTrue(hb.plates.map { it.z }.distinct().size >= 3)
        assertTrue(hb.roofSamples.isNotEmpty())
        assertTrue(hb.walls.isNotEmpty())
        assertTrue(hb.veil.isNotEmpty())
        val layout = assets.load("rail-8501110")!!
        assertNull(layout.profile)
        assertTrue(layout.triangles.isNotEmpty())
        assertTrue(layout.plates.isEmpty())
        assertTrue(layout.links.isEmpty())
        assertTrue(layout.veil.isEmpty())
        for (mesh in listOf(station, hb, layout)) {
            assertEquals(mesh.triangles.size, 3 * mesh.shades.size)
            assertTrue(mesh.vertices.all { it.isFinite() })
            assertTrue(mesh.triangles.all { it in 0 until mesh.vertices.size / 3 })
            assertTrue(mesh.underTriangles % 3 == 0 && mesh.underTriangles <= mesh.triangles.size)
            assertTrue(mesh.underOutlines % 2 == 0 && mesh.underOutlines <= mesh.outlines.size)
            assertTrue(mesh.underCreases % 2 == 0 && mesh.underCreases <= mesh.creases.size)
            assertTrue(mesh.underWalls % 2 == 0 && mesh.underWalls <= mesh.walls.size)
            assertTrue(mesh.underLinks % 2 == 0 && mesh.underLinks <= mesh.links.size)
            assertTrue(mesh.underColumns % 2 == 0 && mesh.underColumns <= mesh.columns.size)
            assertTrue(abs(mesh.frame.latitude) > 40.0)
        }
        assertNull(assets.load("../index"))
        assertNull(assets.load("missing"))
        assertNotNull(platforms.railCenter("8507000"))
    }
}
