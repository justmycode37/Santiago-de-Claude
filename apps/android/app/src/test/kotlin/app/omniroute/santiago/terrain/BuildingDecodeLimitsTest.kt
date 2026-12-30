package app.omniroute.santiago.terrain

import java.io.ByteArrayOutputStream
import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * The swissBUILDINGS3D decoder's bounds on hostile input (sizes, counts, offsets, node graphs) and its cooperative
 * cancellation, plus the real cells: shared/fixtures and, when present, the scratch cells in
 * apps/android/build/buildings-extra/data (with draco3d's decoding of each, *.ref.json).
 */
class BuildingDecodeLimitsTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    // ---------- inputs

    private fun findUp(vararg rel: String): File? {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            for (r in rel) File(dir, r).let { if (it.exists()) return it }
            dir = dir.parentFile
        }
        return null
    }

    private fun fixture(): ByteArray? = findUp("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm")?.readBytes()

    private fun scratchCells(): List<Pair<File, File>> {
        val dir =
            findUp(
                    "apps/android/build/buildings-extra/data",
                    "build/buildings-extra/data",
                    "data/sb3_0-11-1329-1610.ref.json",
                )
                ?.let { if (it.isFile) it.parentFile else it } ?: return emptyList()
        return dir.listFiles { f -> f.name.endsWith(".b3dm") }
            .orEmpty()
            .sortedBy { it.name }
            .mapNotNull { b ->
                File(dir, b.name.removeSuffix(".b3dm") + ".ref.json").takeIf { it.isFile }?.let { b to it }
            }
    }

    private class Bytes {
        val o = ByteArrayOutputStream()

        fun u8(v: Int) = apply { o.write(v and 0xFF) }

        fun u16(v: Int) = apply {
            u8(v)
            u8(v shr 8)
        }

        fun u32(v: Int) = apply {
            u16(v)
            u16(v shr 16)
        }

        fun varint(v: Long) = apply {
            var x = v
            while (true) {
                val b = (x and 0x7F).toInt()
                x = x ushr 7
                if (x == 0L) {
                    u8(b)
                    break
                } else u8(b or 0x80)
            }
        }

        fun raw(b: ByteArray) = apply { o.write(b) }

        fun zeros(n: Int) = apply { repeat(n) { u8(0) } }

        fun bytes(): ByteArray = o.toByteArray()
    }

    /** A Draco 2.2 edgebreaker header up to (and including) the split count. */
    private fun header(vertices: Long, faces: Long, symbols: Long, splitSymbols: Long = 0, valence: Boolean = false) =
        Bytes()
            .raw("DRACO".toByteArray())
            .u8(2)
            .u8(2)
            .u8(1)
            .u8(1)
            .u16(0)
            .u8(if (valence) 2 else 0)
            .varint(vertices)
            .varint(faces)
            .u8(0)
            .varint(symbols)
            .varint(splitSymbols)

    private fun rejected(what: String, bytes: ByteArray, maxFaces: Int = DracoLimits.MAX_FACES) {
        try {
            BuildingDraco.decode(bytes, maxFaces = maxFaces)
            fail("$what decoded")
        } catch (e: DracoTooLarge) {
            throw e
        } catch (_: DracoUnsupported) {}
    }

    private fun glb(gltf: String, bin: ByteArray): ByteArray {
        var j = gltf.toByteArray()
        while (j.size % 4 != 0) j += ' '.code.toByte()
        var b = bin
        while (b.size % 4 != 0) b += 0
        return Bytes()
            .u32(0x46546c67)
            .u32(2)
            .u32(12 + 8 + j.size + 8 + b.size)
            .u32(j.size)
            .u32(0x4E4F534A)
            .raw(j)
            .u32(b.size)
            .u32(0x004e4942)
            .raw(b)
            .bytes()
    }

    private fun b3dm(gltf: String, bin: ByteArray = ByteArray(16), ft: String = ""): ByteArray {
        var f = ft.toByteArray()
        while (f.size % 8 != 0) f += ' '.code.toByte()
        val g = glb(gltf, bin)
        return Bytes()
            .raw("b3dm".toByteArray())
            .u32(1)
            .u32(28 + f.size + g.size)
            .u32(f.size)
            .u32(0)
            .u32(0)
            .u32(0)
            .raw(f)
            .raw(g)
            .bytes()
    }

    private fun prim() = """{"extensions":{"KHR_draco_mesh_compression":{"bufferView":0}}}"""

    private val oneView = """"bufferViews":[{"buffer":0,"byteOffset":4,"byteLength":8}]"""

    private fun parseRejected(what: String, b: ByteArray) {
        try {
            B3dm.parse(b)
            fail("$what parsed")
        } catch (_: DracoUnsupported) {}
    }

    private class Stop : RuntimeException()

    // ---------- Draco bounds

    @Test
    fun implausibleCountsAreRefusedBeforeAllocating() {
        // More faces than any mesh may hold, and more than a few bytes could carry.
        rejected("3M faces", header(9_000_000, 3_000_000, 3_000_000).zeros(64).bytes())
        rejected("1M faces in 100 bytes", header(3_000_000, 1_000_000, 1_000_000).zeros(64).bytes())
        // More start faces than symbols could leave on the stack.
        rejected("start faces", header(30, 10, 4).zeros(64).bytes())
        rejected("no symbols", header(3, 1, 0).zeros(64).bytes())
        // More vertices than three a face, more split symbols than symbols.
        rejected("vertices", header(31, 10, 10).zeros(64).bytes())
        rejected("split symbols", header(30, 10, 10, splitSymbols = 11).zeros(64).bytes())
        // Splits: more than the bytes hold, more than the symbols, a source past the symbols, and sums that overflow.
        rejected("split count", header(30, 10, 10).varint(10).zeros(8).bytes())
        rejected("split source", header(30, 10, 10).varint(1).varint(10).varint(0).zeros(64).bytes())
        rejected(
            "split overflow",
            header(30, 10, 10).varint(2).varint(5).varint(0).varint(Int.MAX_VALUE.toLong()).varint(0).zeros(64).bytes(),
        )
        rejected("split distance", header(30, 10, 10).varint(1).varint(3).varint(4).zeros(64).bytes())
        // Standard traversal: ten symbols need two bytes at least.
        rejected("traversal size", header(30, 10, 10).varint(0).varint(1).zeros(64).bytes())
        // Valence traversal: contexts holding more symbols than the mesh, and an rANS table bigger than allowed.
        val valence = {
            header(30, 10, 10, valence = true).varint(0).u8(0).varint(0)
        } // no splits, empty start-face bits
        rejected("context symbols", valence().varint(11).zeros(64).bytes())
        rejected("rans table", valence().varint(1).u8(1).u8(5).varint((1L shl 20) + 1).zeros(64).bytes())
        rejected("rans table for its bytes", valence().varint(1).u8(1).u8(5).varint(64L * 80).zeros(64).bytes())
        rejected("raw symbol bits", valence().varint(1).u8(1).u8(19).zeros(64).bytes())
    }

    @Test
    fun aCallersFaceBudgetIsEnforcedBeforeDecoding() {
        val small = header(30, 10, 10).zeros(64).bytes()
        try {
            BuildingDraco.decode(small, maxFaces = 9)
            fail()
        } catch (_: DracoTooLarge) {}
        val bytes = fixture()
        assumeTrue("fixture not found", bytes != null)
        val t = B3dm.parse(bytes!!)
        val p = t.primitives[0]
        val faces = BuildingDraco.decode(t.bytes, p.offset, p.length).triangleCount
        assertEquals(faces, BuildingDraco.decode(t.bytes, p.offset, p.length, maxFaces = faces).triangleCount)
        try {
            BuildingDraco.decode(t.bytes, p.offset, p.length, maxFaces = faces - 1)
            fail()
        } catch (_: DracoTooLarge) {}
        // The cell: a budget the first mesh passes leaves the rest out, not the cell.
        val c = CellBuildings.of(t, WorldFrame(47.3975, 8.5263), maxTriangles = faces)
        assertTrue(c.triangleCount in 1..faces)
        assertEquals(0, CellBuildings.of(t, WorldFrame(47.3975, 8.5263), maxTriangles = 10).triangleCount)
        // Out-of-range windows of the bytes.
        for ((from, len) in listOf(-1 to 20, 0 to -1, Int.MAX_VALUE to 20, 10 to Int.MAX_VALUE)) {
            try {
                BuildingDraco.decode(t.bytes, from, len)
                fail("$from+$len")
            } catch (_: DracoUnsupported) {}
        }
    }

    // ---------- cancellation

    @Test
    fun decodingStopsWhenTheCheckThrows() {
        val bytes = fixture()
        assumeTrue("fixture not found", bytes != null)
        val t = B3dm.parse(bytes!!)
        val p = t.primitives[0]
        var calls = 0
        BuildingDraco.decode(t.bytes, p.offset, p.length) { calls++ }
        assertTrue("checked $calls times", calls >= 3)
        for (stopAt in 1..calls) {
            var n = 0
            try {
                BuildingDraco.decode(t.bytes, p.offset, p.length) { if (++n == stopAt) throw Stop() }
                fail("not stopped at $stopAt")
            } catch (_: Stop) {}
        }
        var cellCalls = 0
        CellBuildings.of(t, WorldFrame(47.3975, 8.5263)) { cellCalls++ }
        assertTrue(cellCalls >= t.primitives.size * 2)
        for (stopAt in listOf(1, 2, cellCalls / 2, cellCalls)) {
            var n = 0
            try {
                CellBuildings.of(t, WorldFrame(47.3975, 8.5263)) { if (++n == stopAt) throw Stop() }
                fail("cell not stopped at $stopAt")
            } catch (_: Stop) {}
        }
    }

    @Test
    fun bigCellsAreCheckedEveryFewThousand() {
        val cells = scratchCells().filter { it.first.length() > 100_000 }
        assumeTrue("no big scratch cell", cells.isNotEmpty())
        val t = B3dm.parse(cells[0].first.readBytes())
        val p = t.primitives.maxBy { it.length }
        var calls = 0
        val faces = BuildingDraco.decode(t.bytes, p.offset, p.length) { calls++ }.triangleCount
        assertTrue("$calls checks for $faces faces", calls >= faces / DracoLimits.CHECK_EVERY)
    }

    // ---------- the real cells still decode as draco3d does

    @Test
    fun theRealCellsDecodeAsDraco3dDoes() {
        val cells = scratchCells()
        assumeTrue("no scratch cells", cells.isNotEmpty())
        val json = Json { ignoreUnknownKeys = true }
        val datasets = HashSet<String>()
        for ((b3dmFile, refFile) in cells) {
            val t = B3dm.parse(b3dmFile.readBytes())
            val ref = json.parseToJsonElement(refFile.readText()).jsonArray
            assertEquals(b3dmFile.name, ref.size, t.primitives.size)
            t.primitives.forEachIndexed { k, p ->
                val r = ref[k].jsonObject
                val m = BuildingDraco.decode(t.bytes, p.offset, p.length)
                assertEquals("${b3dmFile.name} #$k faces", r["nf"]!!.jsonPrimitive.int, m.triangleCount)
                // Far below the bound on faces a byte.
                assertTrue(
                    "${b3dmFile.name} #$k: ${m.triangleCount} faces in ${p.length} bytes",
                    m.triangleCount <= p.length * DracoLimits.FACES_PER_BYTE / 16,
                )
                val faces = r["faces"]!!.jsonArray
                val pos =
                    (r["atts"]!!.jsonArray.first { (it as JsonObject)["type"]!!.jsonPrimitive.int == 0 } as JsonObject)[
                            "v"]!!
                        .jsonArray
                assertEquals(faces.size, m.indices.size)
                for (c in m.indices.indices) {
                    val rp = faces[c].jsonPrimitive.int
                    for (j in 0..2) assertEquals(
                        "${b3dmFile.name} #$k corner $c",
                        pos[rp * 3 + j].jsonPrimitive.double,
                        m.positions[m.indices[c] * 3 + j].toDouble(),
                        0.002,
                    )
                }
            }
            datasets.add(b3dmFile.name.substringBefore('-'))
            val frame = WorldFrame(47.0, 8.0)
            val c = CellBuildings.of(t, frame)
            assertTrue(c.triangleCount > 0 && c.pieces > 0)
            // Ellipsoidal heights of Swiss buildings.
            assertTrue(c.h.all { it.isFinite() && it in 150.0..5000.0 })
        }
        assertTrue("sb3_0 seen: $datasets", "sb3_0" in datasets)
    }

    // ---------- b3dm bounds

    @Test
    fun aWellFormedTileParses() {
        val gltf =
            """{"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"translation":[1,2,3]}],"meshes":[{"primitives":[${prim()}]}],$oneView}"""
        val t = B3dm.parse(b3dm(gltf, ft = """{"RTC_CENTER":[4300000.5,650000.25,4600000.0],"BATCH_LENGTH":0}"""))
        assertArrayEquals(doubleArrayOf(4300000.5, 650000.25, 4600000.0), t.rtc, 0.0)
        assertEquals(1, t.primitives.size)
        assertEquals(8, t.primitives[0].length)
        assertEquals(3.0, t.primitives[0].matrix[14], 0.0)
        // The primitive's bytes are the BIN chunk's, from its offset.
        assertEquals(t.bytes.size - 16 + 4, t.primitives[0].offset)
        // No RTC_CENTER: zero.
        assertArrayEquals(DoubleArray(3), B3dm.parse(b3dm(gltf)).rtc, 0.0)
    }

    @Test
    fun malformedTilesAreRefused() {
        val gltf = """{"nodes":[{"mesh":0}],"meshes":[{"primitives":[${prim()}]}],$oneView}"""
        val good = b3dm(gltf)
        fun patched(at: Int, v: Int) = good.copyOf().also { b -> for (i in 0..3) b[at + i] = (v shr (8 * i)).toByte() }
        parseRejected("byteLength past the end", patched(8, good.size + 1))
        parseRejected("byteLength too small", patched(8, 10))
        for (at in listOf(12, 16, 20, 24)) parseRejected("table size at $at", patched(at, Int.MAX_VALUE))
        parseRejected("table sizes past the end", patched(24, good.size))
        parseRejected("truncated", good.copyOf(good.size - 20))
        parseRejected("glTF JSON length", patched(28 + 12, Int.MAX_VALUE))
        parseRejected("glTF length", patched(28 + 8, good.size))
        parseRejected("bad JSON", b3dm("""{"nodes":[""", ByteArray(16)))
        parseRejected("not an object", b3dm("""[1,2]""", ByteArray(16)))
        for (rtc in listOf("[1e9,0,0]", "[1,2]", "[\"x\",0,0]", "{\"a\":1}", "[1,2,3,4]")) parseRejected(
            "RTC $rtc",
            b3dm(gltf, ft = """{"RTC_CENTER":$rtc}"""),
        )
        parseRejected("feature table JSON", b3dm(gltf, ft = """[1"""))
        parseRejected(
            "node transform",
            b3dm("""{"nodes":[{"mesh":0,"translation":[1e999,0,0]}],"meshes":[{"primitives":[${prim()}]}],$oneView}"""),
        )
        // A view past the BIN chunk, or with an overflowing offset, is left out.
        assertEquals(
            0,
            B3dm.parse(
                    b3dm(
                        """{"nodes":[{"mesh":0}],"meshes":[{"primitives":[${prim()}]}],"bufferViews":[{"byteOffset":2147483647,"byteLength":10}]}""",
                    ),
                )
                .primitives
                .size,
        )
        assertEquals(
            0,
            B3dm.parse(
                    b3dm(
                        """{"nodes":[{"mesh":0}],"meshes":[{"primitives":[${prim()}]}],"bufferViews":[{"byteOffset":8,"byteLength":9}]}""",
                    ),
                )
                .primitives
                .size,
        )
        // Elements of another kind where numbers belong are left out, not thrown as something else.
        assertEquals(
            1,
            B3dm.parse(
                    b3dm(
                        """{"nodes":[{"mesh":0,"children":[{"x":1},"a",7]}],"meshes":[{"primitives":[${prim()}]}],$oneView}""",
                    ),
                )
                .primitives
                .size,
        )
    }

    @Test
    fun nodeGraphsCannotMultiplyTheWork() {
        // Each node names the next twice: a tree walk would make 2^32 visits; each node counts once.
        val n = 40
        val nodes =
            (0 until n).joinToString(",") { i ->
                if (i < n - 1) """{"mesh":0,"children":[${i + 1},${i + 1}]}""" else """{"mesh":0}"""
            }
        val t =
            B3dm.parse(
                b3dm(
                    """{"scenes":[{"nodes":[0,0]}],"nodes":[$nodes],"meshes":[{"primitives":[${prim()}]}],$oneView}""",
                ),
            )
        assertEquals(33, t.primitives.size) // depth 0..32
        // A node that is its own child: once from the scene, and no root at all without one.
        assertEquals(
            1,
            B3dm.parse(
                    b3dm(
                        """{"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"children":[0]}],"meshes":[{"primitives":[${prim()}]}],$oneView}""",
                    ),
                )
                .primitives
                .size,
        )
        assertEquals(
            0,
            B3dm.parse(b3dm("""{"nodes":[{"mesh":0,"children":[0]}],"meshes":[{"primitives":[${prim()}]}],$oneView}"""))
                .primitives
                .size,
        )
        // No scene: the roots are the nodes nobody names as a child, and the child takes its parent's transform.
        val t2 =
            B3dm.parse(
                b3dm(
                    """{"nodes":[{"mesh":0,"children":[1],"translation":[0,0,5]},{"mesh":0,"translation":[0,0,1]}],"meshes":[{"primitives":[${prim()}]}],$oneView}""",
                ),
            )
        assertEquals(2, t2.primitives.size)
        assertEquals(6.0, t2.primitives[1].matrix[14], 0.0)
        // Runaway primitives.
        val many = (0..B3dm.MAX_PRIMITIVES).joinToString(",") { prim() }
        parseRejected("primitives", b3dm("""{"nodes":[{"mesh":0}],"meshes":[{"primitives":[$many]}],$oneView}"""))
    }

    // ---------- cells

    @Test
    fun cellKeysAndEquality() {
        val ds = BuildingDataset("sb3_0", "https://example.invalid/a/sb3_0/", doubleArrayOf(0.1, 0.8, 0.2, 0.9), 11)
        val same = BuildingDataset("sb3_0", "https://example.invalid/a/sb3_0/", doubleArrayOf(0.1, 0.8, 0.2, 0.9), 11)
        val other = BuildingDataset("sb3_0", "https://example.invalid/b/sb3_0/", doubleArrayOf(0.1, 0.8, 0.2, 0.9), 11)
        val c = BuildingCell(ds, 12, 34)
        assertTrue(c.key === c.key) // made once
        assertEquals("sb3_0/12/34", c.key)
        assertEquals(c, BuildingCell(same, 12, 34))
        assertEquals(c.hashCode(), BuildingCell(same, 12, 34).hashCode())
        assertTrue(c != BuildingCell(other, 12, 34) && c != BuildingCell(ds, 34, 12) && c != BuildingCell(ds, 12, 35))
        val set = HashSet<BuildingCell>()
        for (x in 0 until 50) for (y in 0 until 50) set.add(BuildingCell(ds, x, y))
        assertEquals(2500, set.size)
    }
}
