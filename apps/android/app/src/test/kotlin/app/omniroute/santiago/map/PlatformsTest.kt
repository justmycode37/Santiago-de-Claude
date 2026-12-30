package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.GZIPInputStream
import kante.v1.BBox
import kante.v1.Mode
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class PlatformsTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    // Two stops with 2 and 1 edges. The third point is relative to the first, not the second.
    private fun pack(): ByteArray {
        val columns =
            listOf(
                "Zürich HB\nZürich, Bahnhofplatz".toByteArray(),
                byteArrayOf(-40, -3, -122, 4, 2), // UIC 8503000, +2
                byteArrayOf(0, 2),
                byteArrayOf(2, 1),
                byteArrayOf(-32, -97, 104, -48, -97, -62, 4, 100, 29, 99, 40),
                byteArrayOf(1, 2, 0),
                byteArrayOf(0, 90, -25, 2),
                byteArrayOf(0, 1, 1),
            )
        val sizes = columns.map { it.size }
        val header = """{"sizes":$sizes,"refs":["","21","22"],"levels":[[0,-1],[1,-1]]}""".toByteArray()
        val bytes = ByteBuffer.allocate(8 + header.size + sizes.sum()).order(ByteOrder.LITTLE_ENDIAN)
        bytes.put("PLF2".toByteArray()).putInt(header.size).put(header)
        columns.forEach { bytes.put(it) }
        return bytes.array()
    }

    @Test
    fun packedCoordinatesAndNearestPlatformAreConsistent() {
        val data = Platforms.decode(pack())
        assertEquals(3, data.edgeCount)
        assertEquals(2, data.size)
        assertEquals(coord(47.37, 8.54), data.stop("8503000")!!.pos)
        assertEquals(coord(47.3702, 8.5395), data.stop("st:Parentch:1:sloid:3002")!!.pos)
        assertEquals(Mode.MODE_BUS, data.at(2)!!.getModes(0))
        assertEquals("22", data.ref(1))
        assertEquals(0..1, data.edges("st:Parentch:1:sloid:3000"))
        assertEquals(2..2, data.edges("8503002"))
        assertTrue(data.edges("bad").isEmpty())
        assertNull(data.bearing(0))
        assertEquals(89, data.bearing(1))
        assertEquals(358, data.bearing(2))
        assertEquals(-1f, data.level(1))
        assertNull(data.level(2))
        val center = coord(47.36985, 8.5405)
        val nearby = data.stops("", center, 2)
        assertEquals(listOf("Zürich HB", "Zürich, Bahnhofplatz"), nearby.map { it.name })
        assertEquals("st:Parentch:1:sloid:3000", nearby.first().id)
        assertEquals(center, nearby.first().pos)
        assertEquals(0, nearby.first().distM)
        assertTrue(nearby.last().distM in 80..87)
        assertEquals(nearby.take(1), data.stops("", center, 1))
        assertTrue(data.stops("", center, 0).isEmpty())
    }

    @Test
    fun stationSearchFoldsAccentsAndHandlesUicsAndInvalidIds() {
        val data = Platforms.decode(pack())
        assertEquals("Zürich HB", data.stops("ZURICH hb", null, 1).single().name)
        assertEquals("Zürich, Bahnhofplatz", data.stops("bahnhof", null, 5).single().name)
        assertEquals(data.at(2), data.stops("8503002", null, 5).single())
        assertTrue(data.stops("!!!", coord(47.37, 8.54), 1).isEmpty())
        assertNull(data.at(-1))
        assertNull(data.at(3))
        assertNull(data.stop("st:Parentch:1:sloid:0"))
        assertNull(data.stop("st:Parentch:1:sloid:3011"))
    }

    @Test
    fun viewportContainsOnlyMatchingEdges() {
        val data = Platforms.decode(pack())
        val box = BBox.newBuilder().setSouthWest(coord(47.3698, 8.5404)).setNorthEast(coord(47.3699, 8.5406)).build()
        val result = JSONObject(platformShapes(data, box)).getJSONArray("features")
        assertEquals(1, result.length())
        assertEquals(1, result.getJSONObject(0).getJSONObject("properties").getInt("edge"))
        assertEquals("22", result.getJSONObject(0).getJSONObject("properties").getString("ref"))
        assertTrue(box.buffered().covers(box))
    }

    @Test
    fun boardHighlightMatchesTheActualEdgeAcrossStationIdFormats() {
        val data = Platforms.decode(pack())
        fun features(station: String, ref: String) =
            JSONObject(platformHighlight(data, PlatformSelection(station, ref)).json).getJSONArray("features")
        val point = features("8503000", " 22 ").getJSONObject(0)
        assertEquals("22", point.getJSONObject("properties").getString("ref"))
        assertEquals("st:Parentch:1:sloid:3000", point.getJSONObject("properties").getString("stationId"))
        assertEquals(1, features("st:Parentch:1:sloid:3000", "22").length())
        assertEquals(0, features("8503002", "22").length())
        assertEquals(0, features("8503000", "").length())
        assertEquals(0, features("8503000", "2").length())
    }

    @Test
    fun malformedOrTruncatedPackIsRejected() {
        val blob = pack()
        assertThrows(IllegalArgumentException::class.java) { Platforms.decode(blob.copyOf(blob.size - 1)) }
        assertThrows(IllegalArgumentException::class.java) {
            Platforms.decode(blob.copyOf().apply { this[lastIndex] = -1 })
        }
        assertThrows(IllegalArgumentException::class.java) { Platforms.decode(blob.copyOf().apply { this[3] = 49 }) }
        assertThrows(IllegalArgumentException::class.java) { Platforms.decode(ByteArray(2)) }
    }

    @Test
    fun generatedWebPackIsCompatibleWhenPresent() {
        val file =
            listOf("build/santiagoAssets/public", "../../web/dist", "../web/dist").firstNotNullOfOrNull { path ->
                File(path).listFiles()?.singleOrNull { it.name.startsWith("platforms-") && it.extension == "bin" }
            }
        assumeTrue("Generate the web assets for this integration check", file != null)
        val data = GZIPInputStream(file!!.inputStream()).use { Platforms.decode(it.readBytes()) }
        assertTrue(data.edgeCount > 48000)
        assertTrue(data.size > 20000)
        val bern = data.stop("8507000")!!
        assertEquals("Bern", bern.name)
        assertEquals(46.949, bern.pos.lat, 0.003)
        assertEquals(7.439, bern.pos.lon, 0.004)
        assertEquals("Zürich HB", data.stops("Zurich HB", null, 1).single().name)
        // The timetable server answers "unknown station" for the SZU platforms' own number.
        val szu = data.stop("8503088")!!
        assertEquals("Zürich HB SZU", szu.name)
        assertEquals(data.stop("8503000")!!.id, szu.id)
    }
}
