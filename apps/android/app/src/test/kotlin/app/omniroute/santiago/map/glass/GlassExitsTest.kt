package app.omniroute.santiago.map.glass

import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassRegion
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassExitGroup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** When the glass of a surface that left counts as gone, and how few UI frames that takes. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class GlassExitsTest {
    private var posted = 0
    private val exits = GlassExits { posted++ }
    private var version = 0L

    @Test
    fun steadyFramesAndMovesAskForNothing() {
        val group = GlassExitGroup()
        val one = entry(group)
        val still = snapshot(one)
        repeat(50) { exits.follow(still, listOf(one), still.version) }
        // A morph: a new snapshot each step, and GL one behind.
        repeat(50) { exits.follow(snapshot(one), listOf(one), version - 1) }
        assertTrue(group.pending)
        assertEquals(0, posted)
        assertFalse(exits.pending)
    }

    @Test
    fun surfacesWithoutAGroupLeaveWithoutAUiFrame() {
        val one = entry(null)
        exits.follow(snapshot(one), listOf(one), 0L)
        val without = snapshot()
        exits.follow(without, emptyList(), without.version)
        assertEquals(0, posted)
        // Let go: a group it joins now has nothing to wait for.
        val group = GlassExitGroup()
        one.exitGroup = group
        assertFalse(group.pending)
    }

    @Test
    fun aLaterExitGetsAUiFrameOfItsOwn() {
        val first = GlassExitGroup()
        val second = GlassExitGroup()
        val one = entry(first)
        val other = entry(second)
        exits.follow(snapshot(one, other), listOf(one, other), 0L)
        val withoutOne = snapshot(other)
        exits.follow(withoutOne, listOf(other), withoutOne.version)
        assertEquals(1, posted)
        // The second leaves before that UI frame comes, which was not asked for it.
        val empty = snapshot()
        exits.follow(empty, emptyList(), empty.version)
        exits.follow(empty, emptyList(), empty.version)
        assertEquals("one at a time", 1, posted)
        exits.frame()
        assertFalse(first.pending)
        assertTrue(second.pending)
        assertEquals(2, posted)
        exits.frame()
        assertFalse(second.pending)
        assertFalse(exits.pending)
        exits.frame()
        assertEquals("and then it is quiet", 2, posted)
    }

    @Test
    fun aSurfaceThatIsBackBeforeTheUiFrameStays() {
        val group = GlassExitGroup()
        val one = entry(group)
        exits.follow(snapshot(one), listOf(one), 0L)
        val without = snapshot()
        exits.follow(without, emptyList(), without.version)
        exits.follow(snapshot(one), listOf(one), without.version)
        exits.frame()
        assertTrue(group.pending)
        assertEquals(1, posted)
        assertFalse(exits.pending)
    }

    @Test
    fun aDoubtedProofMustComeAgain() {
        val group = GlassExitGroup()
        val one = entry(group)
        exits.follow(snapshot(one), listOf(one), 0L)
        val without = snapshot()
        exits.follow(without, emptyList(), without.version)
        exits.doubt()
        exits.follow(without, emptyList(), 0L)
        exits.frame()
        assertTrue(group.pending)
        assertEquals(1, posted)
        exits.follow(without, emptyList(), without.version)
        exits.frame()
        assertFalse(group.pending)
        assertEquals(2, posted)
    }

    @Test
    fun clearedNothingIsHeldAndALateUiFrameChangesNothing() {
        val group = GlassExitGroup()
        val one = entry(group)
        val with = snapshot(one)
        exits.follow(with, listOf(one), 0L)
        val without = snapshot()
        exits.follow(without, emptyList(), without.version)
        exits.clear()
        assertFalse(group.pending)
        assertFalse(exits.pending)
        // Drawing goes on with a snapshot that was published before: the surface counts again.
        exits.follow(with, listOf(one), with.version)
        exits.frame()
        assertTrue(group.pending)
    }

    @Test
    fun aSurfaceOnTwoMapsIsGoneWhenBothLetGo() {
        val group = GlassExitGroup()
        val one = entry(group)
        val next = GlassExits {}
        val with = snapshot(one)
        exits.follow(with, listOf(one), 0L)
        next.follow(with, listOf(one), 0L)
        exits.clear()
        assertTrue(group.pending)
        next.clear()
        assertFalse(group.pending)
    }

    private fun entry(group: GlassExitGroup?) = GlassEntry(this).also { it.exitGroup = group }

    private fun snapshot(vararg entries: GlassEntry) =
        GlassSnapshot.of(++version, entries.map { PlacedGlass(it.id, REGION) })

    private companion object {
        val REGION =
            GlassRegion(
                left = 0f,
                top = 0f,
                width = 300f,
                height = 100f,
                radius = 20f,
                density = 2f,
                kind = GlassKind.PILL,
            )
    }
}
