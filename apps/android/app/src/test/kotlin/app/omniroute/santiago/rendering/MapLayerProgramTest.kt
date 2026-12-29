package app.omniroute.santiago.rendering

import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * MapLibre trusts its own record of the current program after a custom layer. A layer that left another one current had
 * the next piece of the map drawn with it, and its sampler uniforms overwritten: the glass then stayed sharp for good.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MapLayerProgramTest {
    private var current = MAPS
    private var changes = 0
    private val gl =
        object : GlProgram {
            override fun current() = current

            override fun use(program: Int) {
                current = program
                changes++
            }
        }
    private var throws = false
    private var drawnWith = -1
    private var failed = 0
    private val bridge =
        MapLayerBridge(
            object : MapLayerRenderer {
                override fun contextCreated() {}

                override fun render(frame: MapLayerFrame) {
                    drawnWith = OURS
                    current = OURS
                    if (throws) throw IllegalStateException("GL")
                }

                override fun contextLost() {}

                override fun contextDestroyed() {}
            },
            gl,
        ) {
            failed++
        }

    private fun mapFrame() {
        MapLayerBridge::class
            .java
            .getDeclaredMethod("onRender", DoubleArray::class.java)
            .also { it.isAccessible = true }
            .invoke(bridge, DoubleArray(MapLayerFrame.SIZE))
    }

    @Test
    fun mapLibreFindsItsOwnProgramAfterALayer() {
        mapFrame()
        assertEquals(OURS, drawnWith)
        assertEquals(MAPS, current)
    }

    @Test
    fun itAlsoDoesWhenTheLayerFails() {
        throws = true
        mapFrame()
        assertEquals(1, failed)
        assertEquals(MAPS, current)
    }

    @Test
    fun aLayerThatHasNoTurnChangesNothing() {
        bridge.turn = { false }
        mapFrame()
        assertEquals(0, changes)
        assertEquals(MAPS, current)
    }

    private companion object {
        const val MAPS = 7
        const val OURS = 30
    }
}
