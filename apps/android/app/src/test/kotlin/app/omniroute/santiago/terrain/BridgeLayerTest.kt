package app.omniroute.santiago.terrain

import app.omniroute.santiago.bridges.BridgeFiles
import app.omniroute.santiago.bridges.BridgeMesh
import app.omniroute.santiago.bridges.BridgeSource
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test

class BridgeLayerTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private val cam = TerrainCamera(0.0, 0.0, 790.0, 15.75, 55.0, 0.0)
    private val bern = WorldFrame(46.9507, 7.4513)

    @Test
    fun flatAndFarViewsUseNoBridgeTiles() {
        assertNull(BridgeWindow.forView(cam.copy(zoom = 13.49), 13, 0, false))
        assertNull(BridgeWindow.forView(cam.copy(pitchDeg = 3.0), 13, 0, false))
        val normal = BridgeWindow.forView(cam, 13, 0, false)!!
        assertTrue(BridgeWindow.forView(cam, 13, 0, true)!!.radius < normal.radius)
        assertEquals(normal, BridgeWindow.forView(cam.copy(targetX = 50.0, bearingDeg = 55.0), 13, 0, false))
        assertNotEquals(normal, BridgeWindow.forView(cam, 13, 1, false))
    }

    @Test
    fun decksAndCablesKeepMeasuredHeightsAndUseSeparateBuffers() {
        val mesh =
            BridgeMesh(
                1,
                floatArrayOf(
                    1f,
                    2f,
                    770f,
                    0f,
                    0f,
                    1f,
                    2f,
                    4f,
                    771f,
                    0f,
                    0f,
                    1f,
                    3f,
                    3f,
                    771f,
                    0f,
                    0f,
                    1f,
                ),
                floatArrayOf(2f, 4f, 773f, 3f, 3f, 778f),
                false,
            )
        val (faces, lines) = bridgeSolids(listOf(mesh, mesh), 18)
        assertEquals(18, faces.version)
        assertFalse(faces.lines)
        assertTrue(lines.lines)
        assertEquals(30, faces.vertices.size)
        assertEquals(20, lines.vertices.size)
        assertEquals(770f, faces.vertices[2], 0.001f)
        assertEquals(0f, faces.vertices[3], 0f)
        assertEquals(778f, lines.vertices[17], 0.001f)
        assertTrue(bridgeSolids(emptyList(), 19).isEmpty())
    }

    @Test
    fun transfersUseABoundedScratchBufferAndDiscardOldVersions() {
        val upload = SolidUpload("Bern", 24, 11, 215_165)
        assertTrue(upload.matches("Bern", 24, 215_165))
        assertFalse(upload.matches("Bern", 25, 215_165))
        assertFalse(upload.matches("Basel", 24, 215_165))
        assertFalse(upload.matches("Bern", 24, 211_630))
        assertEquals(100_000, upload.next())
        assertEquals(100_000, upload.next())
        assertFalse(upload.done)
        assertEquals(15_165, upload.next())
        assertTrue(upload.done)
        assertEquals(215_165, upload.sent)
    }

    @Test
    fun distantPanCancelsLoadingAndPublishesNoStaleBridge() = runBlocking {
        val started = CompletableDeferred<Unit>()
        val cancelled = CompletableDeferred<Unit>()
        val frames = AtomicInteger()
        val files = BridgeFiles { _, _ ->
            started.complete(Unit)
            try {
                awaitCancellation()
            } finally {
                cancelled.complete(Unit)
            }
        }
        val layer = BridgeLayer(this, BridgeSource(files), bern, { _, _, _ -> null }, { frames.incrementAndGet() })
        assertTrue(layer.want(cam, 13, 1, false).isEmpty())
        withTimeout(5000) { started.await() }
        assertTrue(layer.want(cam.copy(zoom = 8.0), 12, 1, false).isEmpty())
        withTimeout(5000) { cancelled.await() }
        assertEquals(0, frames.get())
    }

    @Test
    fun realBernDecksAreRebuiltOnceWhenElevationChanges() = runBlocking {
        val dir =
            generateSequence(File(".").absoluteFile) { it.parentFile }
                .map { File(it, "data/bridges") }
                .first { it.resolve("index.json").exists() }
        val reads = AtomicInteger()
        val files = BridgeFiles { name, bound ->
            reads.incrementAndGet()
            dir.resolve(name).inputStream().use { BridgeSource.readBounded(it, bound) }
        }
        val frames = Channel<Unit>(Channel.UNLIMITED)
        val layer = BridgeLayer(this, BridgeSource(files), bern, { _, _, _ -> 490.0 }, { frames.trySend(Unit) })
        layer.want(cam, 13, 1, false)
        withTimeout(5000) { frames.receive() }
        val first = layer.want(cam, 13, 1, false)
        val loaded = reads.get()
        assertTrue(loaded >= 2)
        val vertices = first.single { !it.lines }.vertices
        assertTrue(vertices.size >= 15 && vertices.size % 15 == 0)
        assertTrue(vertices.all { it.isFinite() })
        assertTrue(vertices[2] in 650f..1200f)
        repeat(20) { assertSame(first, layer.want(cam, 13, 1, false)) }
        assertSame(first, layer.want(cam, 13, 2, false))
        withTimeout(5000) { frames.receive() }
        assertNotEquals(first[0].version, layer.want(cam, 13, 2, false)[0].version)
        assertEquals(loaded, reads.get())
        assertTrue(layer.want(cam.copy(targetX = 65_000.0), 13, 2, false).isEmpty())
        layer.want(cam.copy(zoom = 12.0), 12, 3, false)
        Unit
    }
}
