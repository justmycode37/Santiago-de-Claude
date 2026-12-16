package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import kante.v1.BBox
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.zip.GZIPInputStream
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.tan

class StationMeshTest {
    private val bern = StationFrame(7.4391, 46.9488)
    private val corners = listOf(
        StationPoint(0.0, 0.0, 4.0), StationPoint(12.0, 0.0, 4.0),
        StationPoint(12.0, 8.0, 4.0), StationPoint(0.0, 8.0, 4.0),
    )
    private fun projection(pitch: Double = 0.0, bearing: Double = 0.0) = MapProjection3d(
        1000, 1600, 2.0, bern.longitude, bern.latitude, 17.0,
        bearing, pitch, 36.86989764584402, 423.0, 625.0,
    )

    @Test fun offsetsRespectTheModelFrameAndProjectToThePaddedTarget() {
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

    @Test fun pitchPlacesFloorsBelowAndRoofsAboveTheMapAndClipsBehindTheCamera() {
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

    @Test fun aDoubleSidedRoofKeepsItsBorderWithoutShowingTheTriangulation() {
        val builder = StationMeshBuilder("roof", bern)
        builder.exterior(corners + StationPoint(0.01, 0.0, 4.0),
            intArrayOf(0, 1, 2, 2, 1, 4, 4, 2, 3, 3, 2, 0))
        val mesh = builder.finish(emptyList())!!
        assertEquals(4 * 3, mesh.vertices.size)
        assertEquals(2 * 3, mesh.triangles.size)
        assertEquals(4 * 2, mesh.outlines.size)
        assertEquals(0, mesh.creases.size)
        assertEquals(1, mesh.roofSamples.size)
        assertTrue(mesh.shades.all { it in 256..511 })
    }

    @Test fun aGableKeepsTheRidgeAndCorruptIndicesAreRejected() {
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

    @Test fun thinCanopiesDoNotDrawDuplicateEdges() {
        val builder = StationMeshBuilder("canopy", bern)
        val faces = intArrayOf(0, 1, 2, 2, 3, 0)
        builder.exterior(corners, faces)
        builder.exterior(corners.map { it.copy(z = it.z - 0.25) }, faces)
        assertEquals(8, builder.finish(emptyList())!!.outlines.size)
    }

    @Test fun actualStationAssetsSupplyRealRoofsAndOnlyExplicitUndergroundLevels() {
        val dir = listOf("build/santiagoAssets/public", "../../dist", "../dist", "dist")
            .map(::File).firstOrNull { File(it, "stations3d/exterior/index.json").isFile }
        assumeTrue("Generate the web assets for this integration check", dir != null)
        val entries = dir!!.listFiles()!!
        val pack = entries.single { it.name.startsWith("platforms-") && it.extension == "bin" }
        val platforms = GZIPInputStream(pack.inputStream()).use { Platforms.decode(it.readBytes()) }
        val assets = StationAssets(
            platforms, File(dir, "stations3d").list()!!.first { it.startsWith("layouts-") },
            entries.single { it.name.startsWith("station-ghosts-") }.name,
        ) { name -> File(dir, name).readText() }
        val box = BBox.newBuilder().setSouthWest(coord(46.947, 7.436)).setNorthEast(coord(46.951, 7.442)).build()
        assertEquals("bern", assets.nearest(coord(46.9488, 7.4391), box).first())
        val station = assets.load("bern")!!
        assertTrue(station.profile!!.serves("8507000"))
        assertTrue(station.triangles.size > 1_000)
        assertTrue(station.plates.any { it.z < 0 } && station.plates.any { it.z > 0 })
        assertTrue(station.links.isNotEmpty())
        assertTrue(station.walls.isNotEmpty())
        assertTrue(station.credits.any { it.contains("Bern") })
        val hb = assets.load("zurich")!!
        assertTrue(hb.plates.map { it.z }.distinct().size >= 3)
        assertTrue(hb.roofSamples.isNotEmpty())
        assertTrue(hb.walls.isNotEmpty())
        val layout = assets.load("rail-8501110")!!
        assertNull(layout.profile)
        assertTrue(layout.triangles.isNotEmpty())
        assertTrue(layout.plates.isEmpty())
        assertTrue(layout.links.isEmpty())
        for (mesh in listOf(station, hb, layout)) {
            assertEquals(mesh.triangles.size, 3 * mesh.shades.size)
            assertTrue(mesh.vertices.all { it.isFinite() })
            assertTrue(mesh.triangles.all { it in 0 until mesh.vertices.size / 3 })
        }
        assertNull(assets.load("../index"))
        assertNull(assets.load("missing"))
        assertNotNull(platforms.railCenter("8507000"))
    }
}
