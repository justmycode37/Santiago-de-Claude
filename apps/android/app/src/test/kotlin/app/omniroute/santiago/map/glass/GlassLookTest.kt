package app.omniroute.santiago.map.glass

import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What the map tells the UI and hears from it: the veil over withdrawn glass, and the look it draws. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class GlassLookTest {
    @Test
    fun theMapLinkAsksForASnapshotOnlyWhenTheLookReallyChanges() {
        val registry = GlassRegistry()
        val asked = ArrayList<Boolean>()
        registry.attach { urgent -> asked += urgent }
        asked.clear()
        val link = MapGlass(registry, Any())
        link.restyle(GlassStyle.adjusted(light = false))
        assertTrue(asked.isEmpty())
        link.restyle(GlassStyle.adjusted(light = false, frost = 0.8f))
        link.restyle(GlassStyle.adjusted(light = false, frost = 0.8f))
        assertEquals(listOf(false), asked)
        // A tone flip cannot wait for the next turn of the main loop.
        link.restyle(GlassStyle.adjusted(light = true, frost = 0.8f))
        assertEquals(listOf(false, true), asked)
    }

    @Test
    fun theFocusOfAPressAsksForAFrameOnlyWhileItShows() {
        val root = Any()
        val entry = GlassEntry(root)
        fun style(press: Float, x: Float, y: Float, kind: GlassKind = GlassKind.BAR) =
            entry.style(kind, 30f, 2f, press, x, y)
        // At rest the finger's last place means nothing.
        assertTrue(entry.style(GlassKind.BAR, 30f, 2f, 0f))
        assertFalse(style(0f, 0.2f, 0.9f))
        assertFalse(style(0f, Float.NaN, 4f))
        assertEquals(0.5f, entry.focusX, 0f)
        // Pressed, every move counts once, and the map's own snapshot carries it.
        assertTrue(style(0.4f, 0.2f, 0.9f))
        assertFalse(style(0.4f, 0.2f, 0.9f))
        assertTrue(style(0.4f, 0.3f, 0.9f))
        val registry = GlassRegistry()
        registry.register(entry)
        entry.place(0f, 0f, 300f, 60f)
        val spec = MapGlass(registry, root).specs().single()
        assertEquals(0.3f, spec.focusX, 0f)
        assertEquals(0.9f, spec.focusY, 0f)
        assertEquals(1f, spec.alpha, 0f)
        assertTrue(style(0.4f, Float.POSITIVE_INFINITY, 7f))
        assertEquals(0.5f, entry.focusX, 0f)
        assertEquals(1f, entry.focusY, 0f)
        // Released: one last change, then quiet again.
        assertTrue(style(0f, 0.3f, 0.3f))
        assertFalse(style(0f, 0.8f, 0.1f))
        // A card is pressed as a whole.
        assertTrue(style(0.4f, 0.2f, 0.2f, GlassKind.CARD))
        assertFalse(style(0.4f, 0.8f, 0.8f, GlassKind.CARD))
    }

    @Test
    fun onlyLiveGlassIsVeiledAndTheVeilNeverOutlastsIt() {
        val registry = GlassRegistry()
        val map = GlassRegistry.Listener {}
        registry.attach(map)
        fun surface() =
            GlassEntry(Any()).also {
                it.place(0f, 0f, 100f, 40f)
                registry.register(it)
            }
        val one = surface()
        val two = surface()
        val ids = setOf(one.id)
        registry.showLive(ids)
        assertFalse(one.veiling.value)
        // Pacing: the live surface keeps its glass under the veil, the frosted one has nothing to veil.
        registry.showLive(ids, veiled = true)
        assertTrue(one.live.value)
        assertTrue(one.veiling.value)
        assertFalse(two.veiling.value)
        // The camera rested first: the veil lifts and the glass never left.
        registry.showLive(ids)
        assertTrue(one.live.value)
        assertFalse(one.veiling.value)
        // Glass that cannot be drawn leaves at once, veil and all.
        registry.showLive(ids, veiled = true)
        registry.showLive(emptySet(), veiled = true)
        assertFalse(one.live.value)
        assertFalse(one.veiling.value)
        for (leave in listOf<() -> Unit>({ registry.detach(map) }, { one.unplace() }, { registry.unregister(one) })) {
            one.place(0f, 0f, 100f, 40f)
            registry.showLive(ids, veiled = true)
            assertTrue(one.veiling.value)
            leave()
            assertFalse(one.live.value)
            assertFalse(one.veiling.value)
        }
    }
}
