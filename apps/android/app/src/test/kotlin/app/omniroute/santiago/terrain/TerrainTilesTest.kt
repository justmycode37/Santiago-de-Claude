package app.omniroute.santiago.terrain

import java.io.IOException
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class TerrainTilesTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @After fun tearDown() = scope.cancel()

    private fun key(x: Int, layer: TerrainLayer = TerrainLayer.MAP) = TileKey(layer, TileXY(10, x, 360))

    private suspend fun until(timeoutMs: Long = 3_000, check: () -> Boolean) =
        withTimeout(timeoutMs) {
            while (!check()) delay(5)
        }

    @Test
    fun onlyAnAbsentReliefTileFallsBackToTheSameNationalMapTile() = runBlocking {
        val original = key(533, TerrainLayer.RELIEF)
        val printed = original.copy(layer = TerrainLayer.MAP)
        val requests = mutableListOf<TileKey>()
        val bytes = Fetched.Bytes(byteArrayOf(1, 2, 3))
        val reply =
            fetchBaseTile(original) {
                requests.add(it)
                if (it == printed) bytes else Fetched.Absent
            }
        assertEquals(bytes, reply)
        assertEquals(listOf(original, printed), requests)
        for (layer in TerrainLayer.entries) {
            requests.clear()
            val key = original.copy(layer = layer)
            val expected = if (layer == TerrainLayer.RELIEF) bytes else Fetched.Absent
            assertEquals(
                expected,
                fetchBaseTile(key) {
                    requests.add(it)
                    expected
                },
            )
            assertEquals(listOf(key), requests)
        }
        requests.clear()
        try {
            fetchBaseTile(original) {
                requests.add(it)
                throw IOException("offline")
            }
            fail("Offline failures must be retried later")
        } catch (_: IOException) {
            assertEquals(listOf(original), requests)
        }
    }

    @Test
    fun urlsCarryOnlyTheTileAddress() {
        assertEquals(
            "https://tiles.mapterhorn.com/12/2135/1445.webp",
            TerrainLayer.ELEVATION.url(TileXY(12, 2135, 1445)),
        )
        assertEquals(
            "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/13/4270/2891.jpeg",
            TerrainLayer.PHOTO.url(TileXY(13, 4270, 2891)),
        )
        assertEquals(
            "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.pixelkarte-farbe/default/current/3857/13/4270/2891.jpeg",
            TerrainLayer.MAP.url(TileXY(13, 4270, 2891)),
        )
        assertEquals(
            "https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swisstlm3d-karte-farbe.3d/default/current/3857/13/4270/2891.jpeg",
            TerrainLayer.RELIEF.url(TileXY(13, 4270, 2891)),
        )
        for (bad in listOf(TileXY(14, 0, 0), TileXY(3, 8, 0), TileXY(3, 0, -1))) {
            try {
                TerrainLayer.ELEVATION.url(bad)
                fail("$bad")
            } catch (_: IllegalArgumentException) {}
        }
    }

    @Test
    fun loadsCachesAndEvictsLeastRecentlyUsed() = runBlocking {
        val evicted = Collections.synchronizedList(ArrayList<String>())
        val fetches = AtomicInteger()
        val loader =
            TileLoader(
                scope,
                2,
                2,
                fetch = { k ->
                    fetches.incrementAndGet()
                    Fetched.Bytes(byteArrayOf(k.tile.x.toByte()))
                },
                decode = { k, _ -> "t${k.tile.x}" },
                onEvict = { evicted += it },
            )
        loader.want(listOf(key(1), key(2)))
        until { loader.get(key(1)) != null && loader.get(key(2)) != null }
        loader.get(key(1)) // touch 1, so 2 is the oldest
        loader.want(listOf(key(3)))
        // finish() publishes the cache entry, then calls onEvict outside its lock.
        until { loader.get(key(3)) != null && evicted.isNotEmpty() }
        assertEquals(listOf("t2"), evicted.toList())
        loader.want(listOf(key(1), key(3)))
        delay(50)
        assertEquals(3, fetches.get()) // cached tiles are not fetched again
        assertEquals("t1", loader.take(key(1)))
        assertNull(loader.get(key(1)))
        loader.close()
        assertTrue(evicted.contains("t3"))
    }

    @Test
    fun aCancelledDecodeCannotOverwriteItsReplacementAfterAPanBack() = runBlocking {
        val entered = CompletableDeferred<Unit>()
        val release = java.util.concurrent.CountDownLatch(1)
        val discarded = Collections.synchronizedList(ArrayList<Int>())
        val order = AtomicInteger()
        val loader =
            TileLoader(
                scope,
                2,
                4,
                fetch = { Fetched.Bytes(byteArrayOf(order.incrementAndGet().toByte())) },
                decode = { _, bytes ->
                    if (bytes.first() == 1.toByte()) {
                        entered.complete(Unit)
                        check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
                    }
                    bytes.first().toInt()
                },
                onEvict = { discarded += it },
            )
        try {
            loader.want(listOf(key(1), key(1)))
            withTimeout(3000) { entered.await() }
            loader.want(emptyList())
            loader.want(listOf(key(1)))
            until { loader.get(key(1)) == 2 }
            release.countDown()
            until { 1 in discarded }
            assertEquals(2, loader.get(key(1)))
            assertEquals(2, order.get())
            assertEquals(listOf(1), discarded.toList())
            assertFalse(loader.isLoading(key(1)))
        } finally {
            release.countDown()
            loader.close()
        }
    }

    @Test
    fun absentTilesAreNotRetried() = runBlocking {
        val fetches = AtomicInteger()
        val loader =
            TileLoader(
                scope,
                2,
                4,
                fetch = {
                    fetches.incrementAndGet()
                    Fetched.Absent
                },
                decode = { _, _ -> "x" },
            )
        loader.want(listOf(key(1)))
        until { loader.isAbsent(key(1)) }
        loader.want(listOf(key(1)))
        delay(50)
        assertEquals(1, fetches.get())
        assertEquals(1, loader.status().absent)
    }

    @Test
    fun failuresBackOffThenHoldUntilRetried() = runBlocking {
        val fetches = AtomicInteger()
        val pauses = Collections.synchronizedList(ArrayList<Int>())
        var healthy = false
        val loader =
            TileLoader(
                scope,
                2,
                4,
                fetch = {
                    fetches.incrementAndGet()
                    if (healthy) Fetched.Bytes(ByteArray(1)) else throw IOException("offline")
                },
                decode = { _, _ -> "ok" },
                attempts = 3,
                backoff = {
                    pauses += it
                    1L
                },
            )
        loader.want(listOf(key(1)))
        until { loader.isFailed(key(1)) }
        assertEquals(3, fetches.get())
        assertEquals(listOf(1, 2), pauses.toList())
        loader.want(listOf(key(1)))
        delay(50)
        assertEquals(3, fetches.get()) // held as failed
        healthy = true
        loader.retryFailed()
        loader.want(listOf(key(1)))
        until { loader.get(key(1)) == "ok" }
    }

    @Test
    fun undecodableTilesFailWithoutRetry() = runBlocking {
        val fetches = AtomicInteger()
        val loader =
            TileLoader<String>(
                scope,
                1,
                4,
                fetch = {
                    fetches.incrementAndGet()
                    Fetched.Bytes(ByteArray(1))
                },
                decode = { _, _ -> throw IllegalArgumentException("corrupt") },
            )
        loader.want(listOf(key(1)))
        until { loader.isFailed(key(1)) }
        assertEquals(1, fetches.get())
    }

    @Test
    fun unwantedDownloadsAreCancelledAndParallelismIsBounded() = runBlocking {
        val gate = CompletableDeferred<Unit>()
        val running = AtomicInteger()
        val peak = AtomicInteger()
        val cancelled = AtomicInteger()
        val entered = Collections.synchronizedSet(mutableSetOf<Int>())
        val loader =
            TileLoader(
                scope,
                2,
                10,
                fetch = { k ->
                    entered.add(k.tile.x)
                    val now = running.incrementAndGet()
                    peak.accumulateAndGet(now) { a, b -> maxOf(a, b) }
                    try {
                        gate.await()
                        Fetched.Bytes(byteArrayOf(k.tile.x.toByte()))
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        cancelled.incrementAndGet()
                        throw e
                    } finally {
                        running.decrementAndGet()
                    }
                },
                decode = { k, _ -> k.tile.x },
            )
        loader.want((1..6).map { key(it) })
        until { peak.get() == 2 }
        assertEquals(setOf(1, 2), entered.toSet())
        assertEquals(2, peak.get())
        loader.want(listOf(key(5), key(6)))
        until { cancelled.get() >= 2 }
        gate.complete(Unit)
        until { loader.get(key(5)) != null && loader.get(key(6)) != null }
        assertEquals(2, peak.get())
        assertNull(loader.get(key(1)))
        assertFalse(loader.isLoading(key(1)))
    }

    @Test
    fun closedLoaderIgnoresRequests() = runBlocking {
        val fetches = AtomicInteger()
        val loader =
            TileLoader(
                scope,
                1,
                4,
                fetch = {
                    fetches.incrementAndGet()
                    Fetched.Absent
                },
                decode = { _, _ -> "x" },
            )
        loader.close()
        loader.want(listOf(key(1)))
        delay(30)
        assertEquals(0, fetches.get())
    }

    private fun response(code: Int, body: ByteArray, k: TileKey) =
        Response.Builder()
            .request(Request.Builder().url(k.url).build())
            .protocol(Protocol.HTTP_1_1)
            .code(code)
            .message("x")
            .body(body.toResponseBody("image/jpeg".toMediaType()))
            .build()

    @Test
    fun httpAnswersAreClassified() {
        val k = key(1)
        assertTrue(TerrainNet.accept(k, response(404, ByteArray(0), k)) is Fetched.Absent)
        assertTrue(TerrainNet.accept(k, response(400, ByteArray(0), k)) is Fetched.Absent)
        assertEquals(3, (TerrainNet.accept(k, response(200, ByteArray(3), k)) as Fetched.Bytes).data.size)
        for (bad in
            listOf(
                response(500, ByteArray(0), k),
                response(504, ByteArray(0), k),
                response(200, ByteArray(TerrainLayer.MAP.maxBytes + 1), k),
            )) {
            try {
                TerrainNet.accept(k, bad)
                fail()
            } catch (_: IOException) {}
        }
    }
}
