package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.Platforms
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kante.v1.Due
import kante.v1.DueResponse
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class StopReaderTest {
    @get:Rule val rules = SharedRules.use()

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
        val noSign = reader.scan(emptyList(), 1f, fix, null, null)!!
        assertEquals(StopEvidence.NEARBY, noSign.evidence)
        assertNull(noSign.box)
        val generic = reader.scan(listOf(name.copy(text = "Bahnhof")), 1f, fix, null, null)!!
        assertEquals(StopEvidence.NEARBY, generic.evidence)
        assertNull(reader.scan(listOf(name.copy(text = "Bahnhof")), 1f, null, null, null))
    }

    @Test
    fun onlyAnExplicitBayOnTheSameSignCounts() {
        val letter = Reading("B", .98f, ViewBox(.4f, .32f, .44f, .37f))
        val bare = reader.scan(listOf(name, letter), 1f, fix, null, null)!!
        assertEquals("Bern, Zytglogge", bare.place.name)
        assertEquals(StopEvidence.SIGN, bare.evidence)
        assertNull(bare.signEdge)
        val bay = letter.copy(text = "Kante B")
        val full = reader.scan(listOf(name, bay), 1f, fix, null, null)!!
        assertEquals("B", full.signEdge?.label)
        val anotherPoster = bay.copy(box = ViewBox(.4f, .79f, .5f, .85f))
        assertNull(reader.scan(listOf(name, anotherPoster), 1f, fix, null, null)!!.signEdge)
    }

    @Test
    fun smallPrintDoesNotOverrideTheStopAndClearDistantNamesFlagConflict() {
        val destination = Reading("Belp", .99f, ViewBox(.4f, .31f, .62f, .35f))
        val nearby = reader.scan(listOf(name, destination), 1f, fix, null, null)!!
        assertEquals("Bern, Zytglogge", nearby.place.name)
        assertEquals(StopEvidence.SIGN, nearby.evidence)
        val far = reader.scan(listOf(destination), 1f, fix, null, null)!!
        assertEquals("Belp", far.place.name)
        assertEquals(StopEvidence.CONFLICT, far.evidence)
        assertNull(far.side)
        assertNull(far.signEdge)
    }

    @Test
    fun aDestinationThatLeavesFromOneEdgeOnlyTellsTheBay() {
        fun board(vararg runs: Due) =
            DepartureBoard(
                DueResponse.newBuilder().setComplete(true).addAllDue(runs.asList()).build(),
                0,
                null,
                reader.scan(emptyList(), 1f, fix, null, null)!!.place.id,
            )
        val a = published("10", "Ostermundigen, Rüti", "a").toBuilder().setQuayLabel("A").build()
        val b = published("9", "Wabern, Tram-Endstation", "b").toBuilder().setQuayLabel("B").build()
        val sign = listOf(name, Reading("Rüti", .97f, ViewBox(.3f, .33f, .4f, .37f)))
        assertEquals("A", reader.scan(sign, 1f, fix, null, board(a, b))!!.signEdge?.label)
        val both = a.toBuilder().setQuayLabel("B").build()
        assertNull(reader.scan(sign, 1f, fix, null, board(a, b, both))!!.signEdge)
        assertNull(reader.scan(sign, 1f, fix, null, null)!!.signEdge)
    }

    @Test
    fun theStopsAroundAreToldOnceAndNotForEachPicture() {
        val asked = mutableListOf<String>()
        val door = checkNotNull(Rules.forTests)
        Rules.forTests = { question ->
            JSONObject(question).optJSONObject("sight")?.let { asked += it.getString("ask") }
            door(question)
        }
        try {
            repeat(3) { reader.scan(listOf(name), 1f, fix, null, null) }
            assertEquals(
                listOf("reach", "stops", "country") + List(3) { listOf("sign", "accumulate", "standing") }.flatten(),
                asked,
            )
            asked.clear()
            reader.scan(listOf(name), 1f, CameraFix(coord(46.9504, 7.44), 6f), null, null)
            assertEquals(listOf("stops", "sign", "accumulate", "standing"), asked)
            asked.clear()
            reader.close()
            assertEquals(listOf("forget"), asked)
        } finally {
            Rules.forTests = door
        }
    }

    @Test
    fun staleFramesCannotBorrowOrOverwriteAnotherCamerasEvidence() {
        val sign = listOf(name)
        assertEquals(StopEvidence.SIGN, reader.scan(sign, 1f, fix, null, null, atMs = 2_000)?.evidence)
        assertNull(reader.scan(sign, 1f, fix, null, null, atMs = 1_000))
        reader.clearSigns()
        assertEquals(StopEvidence.SIGN, reader.scan(sign, 1f, fix, null, null, atMs = 1_000)?.evidence)
        val empty = reader.scan(emptyList(), 1f, fix, null, null, atMs = 2_000)!!
        assertEquals(StopEvidence.NEARBY, empty.evidence)
        assertNull(empty.box)
    }

    @Test
    fun withoutAPositionOnlyANameThatStandsForOnePlaceIsRecognised() {
        val alone = reader.scan(listOf(name), 1f, null, null, null)!!
        assertEquals("Bern, Zytglogge", alone.place.name)
        assertEquals(StopEvidence.SIGN, alone.evidence)
        val unsure = reader.scan(listOf(name.copy(text = "Zytglugga")), 1f, null, null, null)
        assertTrue(unsure == null || unsure.evidence == StopEvidence.UNCERTAIN)
    }

    @Test
    fun withoutTheSharedRulesOnlyThePositionCounts() {
        Rules.forTests = { null }
        try {
            val here = StopReader(Platforms.decode(pack())).scan(listOf(name), 1f, fix, null, null)!!
            assertEquals(StopEvidence.NEARBY, here.evidence)
            assertNull(here.box)
            assertNull(StopReader(Platforms.decode(pack())).scan(listOf(name), 1f, null, null, null))
        } finally {
            SharedRules.use()
        }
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
