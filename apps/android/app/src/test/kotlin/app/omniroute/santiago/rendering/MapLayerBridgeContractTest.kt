package app.omniroute.santiago.rendering

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Baseline contracts for [MapLayerBridge]: multi-layer host refcounting, context loss, replay, and failure latching.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MapLayerBridgeContractTest {
    private class FakeProgram(var active: Int = 7) : GlProgram {
        val used = mutableListOf<Int>()

        override fun current(): Int = active

        override fun use(program: Int) {
            active = program
            used += program
        }
    }

    private class RecordingRenderer : MapLayerRenderer {
        val events = mutableListOf<String>()
        var lastPrepareZoom: Double? = null
        var lastRenderZoom: Double? = null
        var repeatsFlag = false
        var lastTouchArgs: List<Int>? = null
        var touchesResult = true
        var failOnCreate = false
        var failOnPrepare = false
        var failOnRender = false
        var failOnLost = false
        var failOnDestroy = false

        override val repeats: Boolean
            get() = repeatsFlag

        override fun touches(x0: Int, y0: Int, x1: Int, y1: Int): Boolean {
            lastTouchArgs = listOf(x0, y0, x1, y1)
            return touchesResult
        }

        override fun contextCreated() {
            events += "create"
            if (failOnCreate) throw IllegalStateException("create failed")
        }

        override fun prepare(frame: MapLayerFrame) {
            events += "prepare"
            lastPrepareZoom = frame.zoom
            if (failOnPrepare) throw IllegalStateException("prepare failed")
        }

        override fun render(frame: MapLayerFrame) {
            events += "render"
            lastRenderZoom = frame.zoom
            if (failOnRender) throw IllegalStateException("render failed")
        }

        override fun contextLost() {
            events += "lost"
            if (failOnLost) throw IllegalStateException("lost failed")
        }

        override fun contextDestroyed() {
            events += "destroy"
            if (failOnDestroy) throw IllegalStateException("destroy failed")
        }
    }

    private fun MapLayerBridge.invokeNoArg(name: String) {
        MapLayerBridge::class.java.getDeclaredMethod(name).apply { isAccessible = true }.invoke(this)
    }

    private fun MapLayerBridge.invokeFrame(name: String, values: DoubleArray) {
        MapLayerBridge::class
            .java
            .getDeclaredMethod(name, DoubleArray::class.java)
            .apply { isAccessible = true }
            .invoke(this, values)
    }

    private fun frameValues(zoom: Double = 14.0): DoubleArray = DoubleArray(MapLayerFrame.SIZE).also { it[4] = zoom }

    @Test
    fun multiLayerHostsRefcountDefersContextDestroyedUntilLastLayerDeinitializes() {
        val renderer = RecordingRenderer()
        val gl = FakeProgram(active = 11)
        var failed = 0
        val bridge = MapLayerBridge(renderer, gl) { failed++ }

        // Two layers share the same bridge and GL context
        bridge.invokeNoArg("onInitialize")
        bridge.invokeNoArg("onInitialize")
        assertEquals(listOf("create"), renderer.events)

        // First layer leaves: context stays alive for the second layer
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create"), renderer.events)

        // Second layer can still prepare, render, and replay without recreating context
        bridge.invokeFrame("onPrepare", frameValues(15.0))
        bridge.invokeFrame("onRender", frameValues(16.0))
        bridge.replay(frameValues(17.0))
        assertEquals(listOf("create", "prepare", "render", "render"), renderer.events)
        assertEquals(15.0, renderer.lastPrepareZoom!!, 0.0)
        assertEquals(17.0, renderer.lastRenderZoom!!, 0.0)

        // Second layer leaves: refcount reaches zero and context is destroyed once
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create", "prepare", "render", "render", "destroy"), renderer.events)

        // Extra deinitialize does not double-destroy or drive hosts negative
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create", "prepare", "render", "render", "destroy"), renderer.events)

        // Next initialize creates a fresh context cleanly with hosts == 1
        bridge.invokeNoArg("onInitialize")
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create", "prepare", "render", "render", "destroy", "create", "destroy"), renderer.events)
        assertEquals(0, failed)
    }

    @Test
    fun onContextLostFiresOnceAcrossMultipleLayersBlocksReplayAndRecoversOnNextLifecycle() {
        val renderer = RecordingRenderer()
        val gl = FakeProgram()
        val bridge = MapLayerBridge(renderer, gl)

        // Replay before any context is created is a no-op
        bridge.replay(frameValues(12.0))
        assertTrue(renderer.events.isEmpty())

        bridge.invokeNoArg("onInitialize")
        bridge.invokeNoArg("onInitialize")
        assertEquals(listOf("create"), renderer.events)

        // First context loss drops the shared context; second layer's contextLost or deinit must not repeat it
        bridge.invokeNoArg("onContextLost")
        bridge.invokeNoArg("onContextLost")
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create", "lost"), renderer.events)

        // Replay while context is lost does nothing
        bridge.replay(frameValues(13.0))
        assertEquals(listOf("create", "lost"), renderer.events)

        // Recovery on next prepare / initialize recreates the context once
        bridge.invokeFrame("onPrepare", frameValues(14.5))
        assertEquals(listOf("create", "lost", "create", "prepare"), renderer.events)
        assertEquals(14.5, renderer.lastPrepareZoom!!, 0.0)
    }

    @Test
    fun mixedContextLostThenDeinitializeDoesNotCallContextDestroyed() {
        val renderer = RecordingRenderer()
        val bridge = MapLayerBridge(renderer, FakeProgram())

        bridge.invokeNoArg("onInitialize")
        bridge.invokeNoArg("onInitialize")
        bridge.invokeNoArg("onContextLost")
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create", "lost"), renderer.events)
    }

    @Test
    fun guardTrapsPrepareExceptionFiresOnFailedOnceAndSilencesSubsequentFrames() {
        val renderer = RecordingRenderer().apply { failOnPrepare = true }
        val gl = FakeProgram(active = 9)
        var failed = 0
        val bridge = MapLayerBridge(renderer, gl) { failed++ }

        bridge.invokeFrame("onPrepare", frameValues(14.0))
        assertEquals(1, failed)
        assertEquals(listOf("create", "prepare"), renderer.events)

        // Subsequent prepare, render, and replay calls must all be skipped
        bridge.invokeFrame("onPrepare", frameValues(15.0))
        bridge.invokeFrame("onRender", frameValues(15.0))
        bridge.replay(frameValues(15.0))
        assertEquals(1, failed)
        assertEquals(listOf("create", "prepare"), renderer.events)
        assertTrue(gl.used.isEmpty())
    }

    @Test
    fun guardTrapsCreateAndLaterDestroyOrLostExceptionsWithSingleFireOnFailedLatch() {
        val renderer =
            RecordingRenderer().apply {
                failOnCreate = true
                failOnDestroy = true
            }
        var failed = 0
        val bridge = MapLayerBridge(renderer, FakeProgram()) { failed++ }

        bridge.invokeNoArg("onInitialize")
        assertEquals(1, failed)
        assertEquals(listOf("create"), renderer.events)

        // Further draw calls do not run
        bridge.invokeFrame("onRender", frameValues())
        bridge.replay(frameValues())
        assertEquals(listOf("create"), renderer.events)

        // Deinitialize traps contextDestroyed exception too, without firing onFailed a second time
        bridge.invokeNoArg("onDeinitialize")
        assertEquals(listOf("create", "destroy"), renderer.events)
        assertEquals(1, failed)

        // Same single-fire latch when render fails first and contextLost later throws
        val renderer2 =
            RecordingRenderer().apply {
                failOnRender = true
                failOnLost = true
            }
        var failed2 = 0
        val bridge2 = MapLayerBridge(renderer2, FakeProgram()) { failed2++ }
        bridge2.invokeNoArg("onInitialize")
        bridge2.replay(frameValues())
        bridge2.invokeNoArg("onContextLost")
        assertEquals(listOf("create", "render", "lost"), renderer2.events)
        assertEquals(1, failed2)
    }

    @Test
    fun delegatesRepeatsTouchesAndReturnsNullLayerWithoutNativeLibrary() {
        val renderer = RecordingRenderer()
        val bridge = MapLayerBridge(renderer, FakeProgram())

        assertFalse(bridge.repeats)
        renderer.repeatsFlag = true
        assertTrue(bridge.repeats)

        renderer.touchesResult = false
        assertFalse(bridge.touches(10, 20, 30, 40))
        assertEquals(listOf(10, 20, 30, 40), renderer.lastTouchArgs)

        assertFalse(MapLayerBridge.available)
        assertNull(bridge.layer("test-layer"))
    }
}
