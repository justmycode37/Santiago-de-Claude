package app.omniroute.santiago.bridges

import java.io.File
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * The deck heights vehicles read from the drawn bridges ([DeckIndex]): the web's matching rules, the mesh's own deck.
 */
class DeckIndexTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private val lon0 = 8.0
    private val lat0 = 47.0
    private val kx = cos(lat0 * PI / 180) * M_PER_DEG

    private fun bridge(id: Int, cls: String, pts: List<Pair<Double, Double>>, heights: List<Double>): RealBridge {
        val lon = DoubleArray(pts.size) { pts[it].first }
        val lat = DoubleArray(pts.size) { pts[it].second }
        val along = DoubleArray(pts.size)
        for (k in 1 until pts.size) along[k] = along[k - 1] + distM(lon[k - 1], lat[k - 1], lon[k], lat[k])
        return RealBridge(id, cls, null, lon, lat, heights.toDoubleArray(), along)
    }

    /** East-west from the origin, [eastM] m long, deck [from] to [to]; [northM] m north of the origin. */
    private fun eastWest(id: Int, cls: String, eastM: Double, from: Double, to: Double, northM: Double = 0.0) =
        bridge(
            id,
            cls,
            listOf(lon0 to lat0 + northM / M_PER_DEG, lon0 + eastM / kx to lat0 + northM / M_PER_DEG),
            listOf(from, to),
        )

    /** North-south through the road's middle (100 m east), 200 m long. */
    private fun northSouth(id: Int, cls: String, deck: Double) =
        bridge(
            id,
            cls,
            listOf(lon0 + 100 / kx to lat0 - 100 / M_PER_DEG, lon0 + 100 / kx to lat0 + 100 / M_PER_DEG),
            listOf(deck, deck),
        )

    private val high = BridgeGround { _, _ -> 400.0 }

    private fun index(vararg bridges: RealBridge): DeckIndex {
        val b = DeckIndex.Builder()
        for (r in bridges) assertTrue(b.add(r, BridgeMeshes.profile(r, high)))
        return b.build()
    }

    private val midLon
        get() = lon0 + 100 / kx

    @Test
    fun readsTheMeshedDeckAlongTheBridge() {
        val road = eastWest(1, "road", 200.0, 500.0, 510.0)
        val ix = index(road)
        val deck = BridgeMeshes.profile(road, high)
        assertEquals(1, ix.size)
        assertEquals(505.0, ix.metres(midLon, lat0, false, 90.0)!!, 0.01)
        val hit = ix.hit(lon0 + 50 / kx, lat0, false, 90.0)!!
        assertEquals(1, hit.bridgeId)
        assertEquals(50.0, hit.s, 0.05)
        // (exactly the deck the mesh was cut from, not a copy of its data)
        assertEquals(deck.at(hit.s), hit.metres, 0.0)
        // either way along it, and no bearing, are the same
        assertEquals(hit.metres, ix.metres(lon0 + 50 / kx, lat0, false, 270.0)!!, 0.0)
        assertEquals(hit.metres, ix.metres(lon0 + 50 / kx, lat0, false)!!, 0.0)
        assertEquals(hit.metres, ix.metres(lon0 + 50 / kx, lat0, false, Double.NaN)!!, 0.0)
        // within 45° of the way, not beyond it
        assertNotNull(ix.metres(lon0 + 50 / kx, lat0, false, 60.0))
        assertNull(ix.metres(lon0 + 50 / kx, lat0, false, 40.0))
    }

    @Test
    fun matchesOnlyWithinEightMetres() {
        val ix = index(eastWest(1, "road", 200.0, 500.0, 510.0))
        assertNotNull(ix.metres(midLon, lat0 + 7.0 / M_PER_DEG, false, 90.0))
        assertNull(ix.metres(midLon, lat0 + 9.0 / M_PER_DEG, false, 90.0))
        assertNull(ix.metres(midLon, lat0 - 9.0 / M_PER_DEG, false, 90.0))
        // past an end: its end deck while within 8 m, nothing beyond
        assertEquals(500.0, ix.metres(lon0 - 5 / kx, lat0, false, 90.0)!!, 0.001)
        assertNull(ix.metres(lon0 - 9 / kx, lat0, false, 90.0))
        // far away, outside every cell, bad input
        assertNull(ix.metres(lon0 + 0.5, lat0, false, 90.0))
        assertNull(ix.metres(Double.NaN, lat0, false))
        assertNull(ix.metres(midLon, Double.POSITIVE_INFINITY, false))
        assertNull(DeckIndex.EMPTY.metres(midLon, lat0, false))
    }

    @Test
    fun aRoadIsNeverOnARailBridgeNorARailwayOnARoadOne() {
        val road = eastWest(1, "road", 200.0, 500.0, 510.0)
        val rail = northSouth(2, "rail", 530.0)
        val ix = index(road, rail)
        // at the crossing: each way finds its own kind
        assertEquals(505.0, ix.metres(midLon, lat0, false, 90.0)!!, 0.01)
        assertEquals(530.0, ix.metres(midLon, lat0, true, 0.0)!!, 0.01)
        assertEquals(505.0, ix.metres(midLon, lat0, false)!!, 0.01)
        assertEquals(530.0, ix.metres(midLon, lat0, true)!!, 0.01)
        // a road running along the railway under it (or a railway along a road) is not on it
        assertNull(ix.metres(midLon, lat0 + 50 / M_PER_DEG, false, 0.0))
        assertNull(ix.metres(midLon + 50 / kx, lat0, true, 90.0))
        // crossing the other kind: a road over the railway's line, a railway over the road's, both bearings crossed
        assertNull(ix.metres(midLon, lat0 + 50 / M_PER_DEG, true, 90.0))
        assertNull(ix.metres(midLon, lat0, false, 0.0))
        assertNull(ix.metres(midLon, lat0, true, 90.0))
        // and a tram counts as rail, as on the web
        val tram = index(northSouth(3, "transit", 520.0))
        assertEquals(520.0, tram.metres(midLon, lat0, true, 0.0)!!, 0.01)
        assertNull(tram.metres(midLon, lat0, false, 0.0))
    }

    @Test
    fun stackedDecksThatDifferAreNotGuessedButCarriagewaysSideBySideAre() {
        val a = eastWest(1, "road", 200.0, 500.0, 500.0)
        val over = eastWest(2, "road", 200.0, 520.0, 520.0, northM = 1.0)
        assertNull(index(a, over).metres(midLon, lat0, false, 90.0))
        // a bridge's own two carriageways (about 1 m apart in height): the nearer
        val twin = eastWest(3, "road", 200.0, 500.8, 500.8, northM = 5.0)
        val ix = index(a, twin)
        assertEquals(500.0, ix.metres(midLon, lat0, false, 90.0)!!, 0.01)
        assertEquals(500.8, ix.metres(midLon, lat0 + 5.0 / M_PER_DEG, false, 90.0)!!, 0.01)
        // a stacked one that lies clearly farther away does not hide the near one
        val far = eastWest(4, "road", 200.0, 540.0, 540.0, northM = 6.5)
        assertEquals(500.0, index(a, far).metres(midLon, lat0, false, 90.0)!!, 0.01)
    }

    @Test
    fun aBridgeMadeWithSomeGroundMissingIsNotIn() {
        val road = eastWest(1, "road", 200.0, 500.0, 510.0)
        val bare = BridgeGround { _, _ -> null }
        val deck = BridgeMeshes.profile(road, bare)
        assertTrue(deck.partial)
        val b = DeckIndex.Builder()
        assertFalse(b.add(road, deck))
        assertFalse(b.add(road, BridgeMeshes.profile(road, high), partial = true))
        val ix = b.build()
        assertEquals(0, ix.size)
        assertNull(ix.metres(midLon, lat0, false, 90.0))
        // a repeated point or a bridge without length is not one either
        assertFalse(
            DeckIndex.Builder()
                .add(
                    bridge(5, "road", listOf(lon0 to lat0, lon0 to lat0), listOf(1.0, 1.0)),
                    DeckProfile(false, false, false) { 1.0 },
                ),
        )
    }

    @Test
    fun manyBridgesAreFoundThroughTheirCells() {
        // 400 parallel bridges 30 m apart, so a lookup sees the neighbours' cells but picks its own
        val list = (0 until 400).map { eastWest(it, "road", 200.0, 420.0 + it, 420.0 + it, northM = 30.0 * it) }
        val ix = index(*list.toTypedArray())
        assertEquals(400, ix.size)
        for (i in intArrayOf(0, 1, 137, 399)) {
            val hit = ix.hit(midLon, lat0 + 30.0 * i / M_PER_DEG, false, 90.0)!!
            assertEquals(i, hit.bridgeId)
            assertEquals(420.0 + i, hit.metres, 0.001)
        }
        assertNull(ix.metres(midLon, lat0 + 15.0 / M_PER_DEG, false, 90.0))
    }

    // ---- With the repository's real bridges (skipped where bridges/ is not found) ----

    private val data: File? =
        generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .map { File(it, "data/bridges") }
            .firstOrNull { File(it, "index.json").isFile }

    private class Flat(val lon0: Double, val lat0: Double) : BridgeFrame {
        val kx = cos(lat0 * PI / 180) * M_PER_DEG

        override fun x(lon: Double) = (lon - lon0) * kx

        override fun y(lat: Double) = (lat - lat0) * M_PER_DEG

        override fun stretch(lat: Double) = 1.0
    }

    private fun source() =
        BridgeSource(
            BridgeFiles { name, max ->
                val f = File(data, name)
                if (f.isFile) BridgeSource.readBounded(f.inputStream(), max) else null
            },
        )

    @Test
    fun sceneGivesTheIndexOfItsMeshedBridgesOnly() = runBlocking {
        assumeTrue("bridges/ not found", data != null)
        val src = source()
        val scene = BridgeScene(src)
        val frame = Flat(8.515, 47.39)
        val ground = BridgeGround { _, _ -> 400.0 }
        var calls = 0
        var got: DeckIndex? = null
        val meshes =
            scene.meshes(
                8.50,
                47.38,
                8.53,
                47.40,
                ground,
                frame,
                onDeckIndex = {
                    calls++
                    got = it
                },
            )
        assertEquals(1, calls)
        val ix = got!!
        assertTrue(meshes.isNotEmpty())
        assertEquals(meshes.filter { !it.partial }.map { it.bridgeId }.toSet(), ix.ids())
        // a budget: only those meshed (the nearest three), not the bridges around
        var few: DeckIndex? = null
        val three = scene.meshes(8.50, 47.38, 8.53, 47.40, ground, frame, maxBridges = 3, onDeckIndex = { few = it })
        assertEquals(three.map { it.bridgeId }.toSet(), few!!.ids())
        assertTrue(few!!.size <= 3)
        // none given: nothing changes
        assertEquals(meshes.size, scene.meshes(8.50, 47.38, 8.53, 47.40, ground, frame).size)
        // terrain not there: the bridges are drawn but not in the index
        var bare: DeckIndex? = null
        val partial = scene.meshes(8.50, 47.38, 8.53, 47.40, { _, _ -> null }, frame, onDeckIndex = { bare = it })
        assertTrue(partial.isNotEmpty() && partial.all { it.partial })
        assertEquals(0, bare!!.size)
    }

    @Test
    fun everyRealBridgeReadsItsOwnMeshDeck() = runBlocking {
        assumeTrue("bridges/ not found", data != null)
        val src = source()
        val ground = BridgeGround { _, _ -> 400.0 }
        var ix: DeckIndex? = null
        BridgeScene(src).meshes(8.50, 47.38, 8.53, 47.40, ground, Flat(8.515, 47.39), onDeckIndex = { ix = it })
        val index = ix!!
        val bridges = src.around(8.50, 47.38, 8.53, 47.40).filter { it.id in index.ids() }
        assertTrue(bridges.size > 20)
        var own = 0
        for (b in bridges) {
            // the middle of a piece of it, running its way
            val k = maxOf(1, b.size / 2)
            val lon = (b.lon[k - 1] + b.lon[k]) / 2
            val lat = (b.lat[k - 1] + b.lat[k]) / 2
            val kxh = cos(lat * PI / 180) * M_PER_DEG
            val bearing = Math.toDegrees(atan2((b.lon[k] - b.lon[k - 1]) * kxh, (b.lat[k] - b.lat[k - 1]) * M_PER_DEG))
            val hit = index.hit(lon, lat, b.rail, bearing)
            // (null where another bridge of another height lies as near: parallel or stacked ones)
            if (hit == null || hit.bridgeId != b.id) continue
            own++
            assertEquals(BridgeMeshes.profile(b, ground).at(hit.s), hit.metres, 0.0)
        }
        assertTrue("most find themselves: $own of ${bridges.size}", own > bridges.size / 2)
    }
}
