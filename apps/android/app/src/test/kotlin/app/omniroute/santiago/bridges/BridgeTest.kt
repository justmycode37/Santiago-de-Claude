package app.omniroute.santiago.bridges

import java.io.File
import java.io.IOException
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlinx.coroutines.Job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** The measured bridges (the repository's real bridges/ files), their decks and shapes. */
class BridgeTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    /** The repository's bridges/ (built by tools/build_bridges.py), found from wherever the tests run. */
    private val data: File? =
        generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .map { File(it, "data/bridges") }
            .firstOrNull { File(it, "index.json").isFile }

    private fun real(name: String): ByteArray {
        assumeTrue("bridges/ not found", data != null)
        return File(data, name).readBytes()
    }

    private fun files(reads: MutableList<String> = ArrayList(), fail: Set<String> = emptySet()) =
        BridgeFiles { name, max ->
            reads += name
            if (name in fail) throw IOException("down")
            val f = File(data, name)
            if (f.isFile) BridgeSource.readBounded(f.inputStream(), max) else null
        }

    /** A flat local frame in metres round a point (stretch 1), so heights and lengths read as metres. */
    private class Flat(val lon0: Double, val lat0: Double) : BridgeFrame {
        val kx = cos(lat0 * PI / 180) * M_PER_DEG

        override fun x(lon: Double) = (lon - lon0) * kx

        override fun y(lat: Double) = (lat - lat0) * M_PER_DEG

        override fun stretch(lat: Double) = 1.0
    }

    @Test
    fun readsTheRealIndexAndATile() {
        val index = BridgeCodec.index(real("index.json"))!!
        assertEquals(1004, index.size)
        assertTrue("2145-1433" in index)
        val tile = BridgeCodec.tile(real("12-2145-1433.json"))!!
        assertEquals(334, tile.size)
        // its first point and heights as decodeBridges() gives them: lon·1e6, lat·1e6, height·10, then deltas
        val b = tile.first { it.id == -48175 }
        assertEquals("rail", b.cls)
        assertEquals(BridgeStructure.BEAM, b.structure)
        assertEquals(8.552713, b.lon[0], 1e-9)
        assertEquals(47.420563, b.lat[0], 1e-9)
        assertEquals(435.4, b.deck[0], 1e-9)
        assertEquals(435.6, b.deck[1], 1e-9)
        assertEquals(8.552642, b.lon[1], 1e-9)
        assertTrue(b.length in 14.0..16.0)
    }

    @Test
    fun everyRealTileReads() {
        val index = BridgeCodec.index(real("index.json"))!!
        var bridges = 0
        val structures = HashMap<BridgeStructure?, Int>()
        for (k in index) {
            val t = BridgeCodec.tile(File(data, "12-$k.json").readBytes())
            assertNotNull(k, t)
            bridges += t!!.size
            for (b in t) {
                structures.merge(b.structure, 1, Int::plus)
                assertTrue(b.lon.all { it in 5.5..11.0 } && b.lat.all { it in 45.5..48.0 })
                assertTrue(b.deck.all { it in 150.0..4000.0 })
            }
        }
        // the web's docs speak of some 60,700 bridges, each tile's own (one along a tile edge is in both)
        assertTrue("$bridges", bridges in 60_000..62_000)
        assertTrue((structures[BridgeStructure.SUSPENSION] ?: 0) > 50)
        assertTrue((structures[BridgeStructure.ARCH] ?: 0) > 200)
    }

    @Test
    fun malformedInputReadsSafely() {
        assertNull(BridgeCodec.tile(null))
        assertNull(BridgeCodec.tile("not json".toByteArray()))
        assertNull(BridgeCodec.tile("[1,2]".toByteArray()))
        assertNull(BridgeCodec.tile(ByteArray(BridgeCodec.MAX_TILE_BYTES + 1)))
        assertNull(BridgeCodec.index("""{"z":14,"tiles":["1-2"]}""".toByteArray()))
        assertEquals(setOf("1-2"), BridgeCodec.index("""{"z":12,"tiles":["1-2","../x",3]}""".toByteArray()))
        // bad bridges skipped, the good one kept
        val t =
            BridgeCodec.tile(
                ("""{"bridges":[{"i":1,"c":"rail","p":[8000000,47000000,4000]},""" +
                        """{"i":2,"c":"rail","p":[8000000,47000000,"x",1,1,1]},{"i":3,"p":[8000000,47000000,4000,100,0,0]},""" +
                        """{"i":4,"c":"road","p":[999000000,47000000,4000,100,0,0]},{"i":5,"c":"road","p":[8000000,47000000,4000,0,0,0]},""" +
                        """{"i":6,"c":"road","s":"pontoon","p":[8000000,47000000,4000,100,0,5]}]}""")
                    .toByteArray(),
            )!!
        assertEquals(listOf(6), t.map { it.id })
        assertNull(t[0].structure)
        assertEquals(400.5, t[0].deck[1], 1e-9)
    }

    @Test
    fun shapesAsTheWeb() {
        assertEquals(listOf(0.0, 20.0, 40.0), BridgeShapes.nodesOf(doubleArrayOf(0.0, 40.0), 20.0).toList())
        assertEquals(2, BridgeShapes.nodesOf(doubleArrayOf(0.0, 10.0), 20.0, 2).size - 1)
        assertNull(BridgeShapes.archRise(20.0, 1.5))
        assertEquals(10.0, BridgeShapes.archRise(20.0, 30.0)!!, 1e-9)
        val curve = BridgeShapes.archCurve(20.0, 10.0, 8)
        assertEquals(10.0, curve[4][1], 1e-9)
        val towers = BridgeShapes.towersOf(BridgeStructure.SUSPENSION, 500.0)
        val top = BridgeShapes.towerHeight(BridgeStructure.SUSPENSION, 500.0, towers)
        assertEquals(BridgeShapes.CABLE_LOW, BridgeShapes.cableZ(250.0, 500.0, towers, top), 1e-9)
        assertEquals(top, BridgeShapes.cableZ(100.0, 500.0, towers, top), 1e-9)
    }

    @Test
    fun deckSitsOnSolidEndsAndNeverUnderTheGround() {
        val b = BridgeCodec.tile(real("12-2145-1433.json"))!!.first { it.id == -45145 } // a real railway arch bridge
        // ground 1 m under the deck at both ends: solid there, set on the ground
        val endA = b.deck[0] - 1
        val endB = b.deck.last() - 1
        val p =
            BridgeMeshes.profile(b) { lon, _ ->
                if (abs(lon - b.lon[0]) < 1e-7) endA else if (abs(lon - b.lon.last()) < 1e-7) endB else 380.0
            }
        assertTrue(p.solidA && p.solidB)
        assertEquals(endA + 0.5, p.at(0.0), 1e-6) // (the floor's 0.5 m over it)
        // the ground 40 m off the deck at the ends: neither end solid, the measured heights kept
        val q = BridgeMeshes.profile(b) { _, _ -> 380.0 }
        assertFalse(q.solidA || q.solidB)
        for (i in b.along.indices) assertEquals(b.deck[i], q.at(b.along[i]), 1e-9)
        // the ground over the deck (the elevation model smoothing a quay): never under it
        val r = BridgeMeshes.profile(b) { _, _ -> 500.0 }
        assertTrue(r.at(b.length / 2) >= 500.5 - 1e-9)
        // no ground: partial, the measured heights
        val none = BridgeMeshes.profile(b) { _, _ -> null }
        assertTrue(none.partial)
        assertEquals(b.deck[0], none.at(0.0), 1e-9)
    }

    @Test
    fun meshesRealBridgesOfEachKind() {
        val zurich = BridgeCodec.tile(real("12-2145-1433.json"))!!
        val geneva = BridgeCodec.tile(real("12-2117-1453.json"))!!
        val arch = zurich.first { it.id == -45145 }
        val beam = zurich.first { it.id == -48175 }
        val suspension = geneva.first { it.id == 892564 }
        for (b in listOf(arch, beam, suspension)) {
            val ground = BridgeGround { _, _ -> b.deck.min() - 25 }
            val m = BridgeMeshes.build(b, ground, Flat(b.lon[0], b.lat[0]))!!
            assertFalse(m.partial)
            assertTrue(m.triangleVertices > 0 && m.triangleVertices % 3 == 0)
            assertTrue(m.triangles.all { it.isFinite() } && m.lines.all { it.isFinite() })
            // the deck's top at its measured height, in metres here (stretch 1): the highest vertex of a beam bridge
            val zs = (0 until m.triangleVertices).map { m.triangles[it * 6 + 2] }
            if (b === beam) assertEquals(b.deck.max(), zs.max().toDouble(), 1e-3)
            // the piers and walls stand down into the ground
            assertTrue(zs.min() < b.deck.min() - 25)
        }
        val s =
            BridgeMeshes.build(
                suspension,
                { _, _ -> suspension.deck.min() - 25 },
                Flat(suspension.lon[0], suspension.lat[0]),
            )!!
        assertTrue("a suspension bridge has its cables", s.lineVertices > 0)
        val a = BridgeMeshes.build(arch, { _, _ -> arch.deck.min() - 25 }, Flat(arch.lon[0], arch.lat[0]))!!
        val b =
            BridgeMeshes.build(
                BridgeCodec.tile(real("12-2145-1433.json"))!!.first { it.id == -45145 }
                    .let {
                        RealBridge(it.id, it.cls, null, it.lon, it.lat, it.deck, it.along)
                    },
                { _, _ -> arch.deck.min() - 25 },
                Flat(arch.lon[0], arch.lat[0]),
            )!!
        assertTrue("arches add to the beam bridge's shape", a.triangleVertices > b.triangleVertices)
        // the deck's top faces up
        assertTrue(a.triangles[5] > 0.9f)
        // no ground at all: still drawn at the measured heights, marked to build again, no piers
        val bare = BridgeMeshes.build(beam, { _, _ -> null }, Flat(beam.lon[0], beam.lat[0]))!!
        assertTrue(bare.partial)
        assertEquals(
            beam.deck.min() - 1.5,
            (0 until bare.triangleVertices).minOf { bare.triangles[it * 6 + 2] }.toDouble(),
            1e-3,
        )
    }

    @Test
    fun sourceLoadsEachTileOnceWithinItsBounds() = runBlocking {
        assumeTrue(data != null)
        val reads = ArrayList<String>()
        val source = BridgeSource(files(reads), maxTiles = 4)
        // Zurich, round Hardbrücke: one zoom-12 tile
        val got = source.around(8.50, 47.38, 8.53, 47.40)
        assertTrue(got.isNotEmpty())
        assertTrue(got.all { it.east >= 8.50 && it.west <= 8.53 })
        assertEquals(got.size, got.map { it.id }.toSet().size)
        val n = reads.size
        source.around(8.50, 47.38, 8.53, 47.40)
        assertEquals("kept, not read again", n, reads.size)
        // bounded: a big box asks for at most maxTilesPerCall tiles, and keeps at most maxTiles
        source.around(8.0, 47.0, 9.0, 47.8, maxTilesPerCall = 4)
        assertTrue(reads.count { it != "index.json" } <= n - 1 + 4)
        assertTrue(source.cachedTiles() <= 4)
        // outside the data (not in the index): nothing read
        val before = reads.size
        assertTrue(source.around(-0.2, 51.4, -0.1, 51.5).isEmpty())
        assertEquals(before, reads.size)
        assertTrue(source.around(Double.NaN, 0.0, 1.0, 1.0).isEmpty())
        assertEquals(1, reads.count { it == "index.json" })
    }

    @Test
    fun aFailedTileWaitsBeforeItIsTriedAgain() = runBlocking {
        assumeTrue(data != null)
        var clock = 0L
        val reads = ArrayList<String>()
        val fail = hashSetOf("12-2145-1433.json")
        val source = BridgeSource(files(reads, fail), now = { clock })
        assertTrue(source.tile("2145-1433").isEmpty())
        clock = 10_000
        assertTrue(source.tile("2145-1433").isEmpty())
        assertEquals(1, reads.count { it == "12-2145-1433.json" })
        fail.clear()
        clock = 31_000
        assertEquals(334, source.tile("2145-1433").size)
    }

    @Test
    fun cancelledBeforeItStartsReadsNothing() {
        assumeTrue(data != null)
        val reads = ArrayList<String>()
        val source = BridgeSource(files(reads))
        val job = Job().apply { cancel() }
        val r = runCatching { runBlocking { withContext(job) { source.around(8.50, 47.38, 8.53, 47.40) } } }
        assertTrue(r.isFailure)
        assertTrue(reads.none { it.startsWith("12-") })
    }

    @Test
    fun sceneMeshesWithinItsBudget() = runBlocking {
        assumeTrue(data != null)
        val scene = BridgeScene(BridgeSource(files()))
        val frame = Flat(8.515, 47.39)
        val all = scene.meshes(8.50, 47.38, 8.53, 47.40, { _, _ -> 400.0 }, frame)
        assertTrue(all.isNotEmpty())
        val few = scene.meshes(8.50, 47.38, 8.53, 47.40, { _, _ -> 400.0 }, frame, maxBridges = 3)
        assertEquals(3, few.size)
        val small = scene.meshes(8.50, 47.38, 8.53, 47.40, { _, _ -> 400.0 }, frame, maxBytes = 50_000)
        assertTrue(small.sumOf { it.bytes } <= 50_000)
    }
}
