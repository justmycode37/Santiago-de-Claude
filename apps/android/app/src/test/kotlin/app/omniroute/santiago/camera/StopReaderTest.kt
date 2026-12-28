package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.Platforms
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class StopReaderTest {
    private val fix = CameraFix(coord(46.95, 7.44), 6f)
    private val name = Reading("Zytglogge", .96f, ViewBox(.25f, .2f, .75f, .3f))
    private val reader = StopReader(Platforms.decode(pack()))

    @Test
    fun stationHandOffPreservesWordsAndGeometryAndOmitsWeakText() {
        val line =
            listOf(
                name.copy(text = "22", box = ViewBox(.65f, .51f, .7f, .61f)),
                name.copy(text = "Uncertain", score = .4f),
                name.copy(text = "Gleis", box = ViewBox(.15f, .50f, .5f, .60f)),
                name.copy(text = "Zürich HB"),
            )
        assertEquals("Zürich HB\nGleis 22", stationSignText(line))
    }

    @Test
    fun gpsAndGenericNamesNeverClaimRecognition() {
        val noSign = reader.scan(emptyList(), fix, null, null)!!
        assertEquals(StopEvidence.NEARBY, noSign.evidence)
        assertNull(noSign.box)
        val generic = reader.scan(listOf(name.copy(text = "Bahnhof")), fix, null, null)!!
        assertEquals(StopEvidence.NEARBY, generic.evidence)
        assertNull(reader.scan(listOf(name.copy(text = "Bahnhof")), null, null, null))
    }

    @Test
    fun onlyAnExplicitBayOnTheSameSignCounts() {
        val letter = Reading("B", .98f, ViewBox(.4f, .32f, .44f, .37f))
        val bare = reader.scan(listOf(name, letter), fix, null, null)!!
        assertEquals("Bern, Zytglogge", bare.place.name)
        assertEquals(StopEvidence.SIGN, bare.evidence)
        assertNull(bare.signEdge)
        val bay = letter.copy(text = "Kante B")
        val full = reader.scan(listOf(name, bay), fix, null, null)!!
        assertEquals("B", full.signEdge?.label)
        val anotherPoster = bay.copy(box = ViewBox(.4f, .79f, .5f, .85f))
        assertNull(reader.scan(listOf(name, anotherPoster), fix, null, null)!!.signEdge)
    }

    @Test
    fun smallPrintDoesNotOverrideTheStopAndClearDistantNamesFlagConflict() {
        val destination = Reading("Belp", .99f, ViewBox(.4f, .31f, .62f, .35f))
        val nearby = reader.scan(listOf(name, destination), fix, null, null)!!
        assertEquals("Bern, Zytglogge", nearby.place.name)
        assertEquals(StopEvidence.SIGN, nearby.evidence)
        val far = reader.scan(listOf(destination), fix, null, null)!!
        assertEquals("Belp", far.place.name)
        assertEquals(StopEvidence.CONFLICT, far.evidence)
        assertNull(far.side)
        assertNull(far.signEdge)
    }

    private fun pack(): ByteArray {
        fun ints(vararg values: Int) =
            ByteArrayOutputStream()
                .apply {
                    for (value in values) {
                        var n = value
                        while (n > 127) {
                            write((n and 127) or 128)
                            n = n ushr 7
                        }
                        write(n)
                    }
                }
                .toByteArray()
        fun delta(value: Int) = (value shl 1) xor (value shr 31)
        val columns =
            listOf(
                "Bern, Zytglogge\nBelp".toByteArray(),
                ints(8_507_001, 1),
                byteArrayOf(2, 0),
                ints(2, 1),
                ints(delta(744000), delta(4695000), delta(-15), 0, delta(4000), delta(-9000)),
                byteArrayOf(1, 2, 0),
                ints(1, 181, 0),
                byteArrayOf(1, 1, 0),
            )
        val sizes = columns.map { it.size }
        val header = """{"sizes":$sizes,"refs":["","A","B"],"levels":[]}""".toByteArray()
        val data = ByteBuffer.allocate(8 + header.size + sizes.sum()).order(ByteOrder.LITTLE_ENDIAN)
        data.put("PLF2".toByteArray()).putInt(header.size).put(header)
        columns.forEach { data.put(it) }
        return data.array()
    }
}
