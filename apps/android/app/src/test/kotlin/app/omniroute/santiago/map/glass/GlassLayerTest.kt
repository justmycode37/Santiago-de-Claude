package app.omniroute.santiago.map.glass

import android.os.Looper
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassLiveSignal
import app.omniroute.santiago.rendering.glass.GlassRegion
import app.omniroute.santiago.rendering.glass.GlassRenderer
import app.omniroute.santiago.ui.glass.GlassEntry
import app.omniroute.santiago.ui.glass.GlassExitGroup
import app.omniroute.santiago.ui.glass.GlassRegistry
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowChoreographer

/**
 * The layer as MapSurface drives it. The test is MapLibre's GL thread: [frame], [swap] and [lose] call the renderer's
 * own callbacks in the order of its contract, and nothing they post runs until [main] lets the main thread go on. The
 * map and the style are missing, and frame times come from [nanos], so no verdict depends on how fast the test runs.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class GlassLayerTest {
    private val root = Any()
    private val registry = GlassRegistry()
    private val link = MapGlass(registry, root)
    private lateinit var layer: GlassLayer
    private lateinit var renderer: GlassRenderer
    private val afterSwap = ArrayList<Runnable>()
    private var repaints = 0
    private var nanos = 0L

    @Before
    fun setup() {
        layer = GlassLayer { nanos }
        // The map fills the window below a 60 px bar it does not cover.
        link.write("bounds", GlassBounds(0f, 60f, 1080f, 2400f))
        link.write("screen", GlassBounds(0f, 0f, 1080f, 2400f))
        layer.repaint = { repaints++ }
        layer.bind(link)
        layer.write("inStyle", true)
        layer.renderQueue = { afterSwap += it }
        layer.resume()
        renderer = layer.read("installed")!!.read("renderer") as GlassRenderer
        main()
    }

    @After fun tearDown() = layer.release()

    // --- A live surface changes under its glass ---------------------------------------------------------------------

    @Test
    fun aChangeThatVoidsTheGlassIsCoveredAtOnceAndStillAsksForOneFrameOnly() {
        val one = surface()
        val other = surface(top = 400f)
        goLive(one, other)
        fun voids(why: String, change: () -> Boolean) {
            val asked = repaints
            assertTrue(why, change())
            registry.changed(one)
            assertFalse("$why: covered before the frame that shows it", one.live.value)
            assertTrue("$why: the others keep their glass", other.live.value)
            assertEquals("$why: nothing asked for yet", asked, repaints)
            main()
            assertEquals("$why: one frame for the change", asked + 1, repaints)
            assertFalse("$why: until GL drew it", one.live.value)
            frame()
            main()
        }
        voids("another kind") { one.style(GlassKind.CARD, 20f, 2f, 0f) }
        assertTrue("drawn as a card", one.live.value)
        voids("over twice as high as GL drew it") { one.place(20f, 100f, 320f, 301f) }
        assertTrue("drawn at its new size", one.live.value)
        voids("partly off the map") { one.place(20f, 30f, 320f, 130f) }
        assertFalse("the map has nothing to draw there", one.live.value)
        assertTrue(other.live.value)
    }

    @Test
    fun aTravellingMorphKeepsItsGlassUntilItOutgrowsWhatGlReallyDrew() {
        val one = surface()
        goLive(one)
        // Moving, bending and growing while GL is behind: a snapshot each step, no frame, never a cut.
        for (step in 1..9) {
            one.place(20f, 100f + 90f * step, 320f, 200f + 100f * step)
            one.style(GlassKind.PILL, 20f + step, 2f, step / 10f, 0.3f, 0.6f)
            registry.changed(one)
            assertTrue("step $step", one.live.value)
            main(1)
            assertTrue("step $step, taken up", one.live.value)
        }
        // 1.6 times the last snapshot, but three times what is on screen.
        one.place(20f, 910f, 320f, 1215f)
        registry.changed(one)
        assertFalse(one.live.value)
        main()
        frame()
        main()
        assertTrue(one.live.value)
    }

    @Test
    fun newsFromGlAheadOfTheFlushDoesNotUncoverTheSurfaceAgain() {
        val one = surface()
        val other = surface(top = 400f)
        goLive(one, other)
        // GL left the other one out: that waits in the main loop, before the flush of the change that follows.
        frame(mask = 0b01L)
        one.style(GlassKind.CARD, 20f, 2f, 0f)
        registry.changed(one)
        assertFalse(one.live.value)
        Shadows.shadowOf(Looper.getMainLooper()).runOneTask()
        assertFalse("the news arrived", other.live.value)
        assertFalse("with a snapshot that knows only the old kind", one.live.value)
    }

    @Test
    fun aMapThatMovesAwayCoversTheSurfacesItLeavesBehind() {
        val one = surface()
        val other = surface(top = 400f)
        goLive(one, other)
        link.write("bounds", GlassBounds(0f, 60f, 1080f, 300f))
        registry.mapMoved()
        assertTrue(one.live.value)
        assertFalse(other.live.value)
    }

    // --- The context goes while the map is in the foreground --------------------------------------------------------

    @Test
    fun theFirstFrameOfTheNewContextCountsThoughTheLossIsHeardAfterIt() {
        val one = surface()
        goLive(one)
        val asked = repaints
        lose()
        frame(swap = false)
        main()
        assertFalse("drawn, but not on screen", one.live.value)
        swap()
        main()
        assertTrue("an idle map draws no second frame", one.live.value)
        assertEquals("and none is asked for", asked, repaints)
    }

    @Test
    fun aSwappedRecoveryFrameSurvivesTheMainThreadsCleanUp() {
        val one = surface()
        goLive(one)
        val asked = repaints
        lose()
        frame()
        main()
        assertTrue(one.live.value)
        assertEquals(asked, repaints)
    }

    @Test
    fun surfacesWithheldFromTheLostContextGoToTheNewOneBeforeTheMapRests() {
        val one = surface()
        goLive(one)
        pan()
        slowFrames(6)
        main(20)
        assertTrue("a living context's verdict takes the glass away", frame().isEmpty())
        assertFalse(one.live.value)

        lose()
        main()
        assertEquals("the finger never left the map", 1, frame().size)
        main()
        assertTrue(one.live.value)
        assertFalse(one.veiling.value)
    }

    @Test
    fun aVerdictOfTheLostContextNeverReachesTheNewOne() {
        val one = surface()
        goLive(one)
        pan()
        slowFrames(6) // the verdict waits in the main loop
        lose()
        main()
        frame()
        main()
        assertTrue(one.live.value)
        // Had it counted, its cooldown would veil the first motion.
        layer.cameraMoved()
        assertFalse(one.veiling.value)
        main(20)
        assertEquals(1, frame().size)
    }

    @Test
    fun aSlowRunDoesNotGoOnInTheNewContext() {
        val one = surface()
        goLive(one)
        pan()
        slowFrames(3) // two slow ones, one short of a verdict
        lose()
        slowFrames(2) // the first has nothing to compare with, the second is slow
        main(20)
        assertEquals(1, frame().size)
        assertTrue(one.live.value)
    }

    // --- Controls leave, and their glass a while later ---------------------------------------------------------------

    @Test
    fun aGroupWaitsForASwappedFrameWithoutItsControlsAndOneUiFrame() {
        val group = GlassExitGroup()
        val bar = surface(group = group)
        val locate = surface(top = 400f, group = group)
        assertFalse("GL knows of nothing yet", group.pending)
        goLive(bar, locate)
        assertTrue("known before anything leaves", group.pending)

        val asked = repaints
        leave(bar)
        leave(locate)
        assertFalse(bar.live.value)
        assertTrue("in the UI frame without the controls", group.pending)
        assertEquals("one frame a surface, for the glass to go", asked + 2, repaints)
        main(40)
        assertTrue("however long the map takes", group.pending)

        frame(swap = false)
        main()
        assertTrue("drawn, but not on screen", group.pending)
        swap()
        assertTrue(group.pending)
        step()
        assertTrue("the main thread knows, and one UI frame is due", group.pending)
        main(1)
        assertFalse(group.pending)
        frame()
        main()
        assertFalse(group.pending)
        assertEquals("waiting asks for no frame", asked + 2, repaints)
    }

    @Test
    fun aFrameThatWasUnderWayDoesNotLetTheGlassGo() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        goLive(one)
        one.place(20f, 140f, 320f, 240f)
        registry.changed(one)
        main(1)
        assertEquals("reads the control at its new place", 1, frame(swap = false).size)
        leave(one)
        swap()
        main()
        assertTrue("that frame shows it", group.pending)
        assertTrue(frame().isEmpty())
        main()
        assertFalse(group.pending)
    }

    @Test
    fun glassThatNeverTurnedLiveOrWasCoveredBeforeIsWaitedForToo() {
        val group = GlassExitGroup()
        val fresh = surface(group = group)
        main()
        frame(swap = false)
        leave(fresh)
        assertFalse(fresh.live.value)
        swap()
        main()
        assertTrue("its first frame came when it was gone", group.pending)
        frame()
        main()
        assertFalse(group.pending)

        val covered = surface(group = group)
        goLive(covered)
        covered.style(GlassKind.CARD, 20f, 2f, 0f)
        registry.changed(covered)
        assertFalse(covered.live.value)
        leave(covered)
        main()
        assertTrue(group.pending)
        frame()
        main()
        assertFalse(group.pending)

        val unseen = surface(group = group)
        leave(unseen)
        main()
        assertFalse("GL never heard of it", group.pending)
    }

    @Test
    fun onlyControlsOfTheGroupAreWaitedFor() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        val other = surface(top = 400f)
        goLive(one, other)
        leave(other)
        frame()
        main()
        assertTrue(one.live.value)
        assertTrue(group.pending)
        leave(one)
        frame()
        main()
        assertFalse(group.pending)
    }

    @Test
    fun controlsThatComeBackAreNotLetGoByTheFrameWithoutThem() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        goLive(one)
        // The node leaves the layout and is placed again, while the frame between the two reaches the screen.
        one.unplace()
        registry.changed(urgent = true)
        assertTrue(frame().isEmpty())
        one.place(20f, 100f, 320f, 200f)
        registry.changed(one)
        main()
        assertTrue("GL has it again", group.pending)
        frame()
        main()
        assertTrue(one.live.value)

        // Closed and opened again before GL drew once: new surfaces, and GL never saw the state between.
        leave(one)
        val again = surface(group = group)
        main()
        assertEquals(1, frame().size)
        main()
        assertTrue(again.live.value)
        assertTrue(group.pending)
        leave(again)
        main()
        assertTrue("the frame that took the first away shows the second", group.pending)
        frame()
        main()
        assertFalse(group.pending)
    }

    @Test
    fun aPausedMapIsNotWaitedForAndItsOldFramesProveNothingLater() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        val other = surface(top = 400f, group = group)
        goLive(one, other)
        leave(one)
        frame()
        step() // the last UI frame is asked for
        layer.pause()
        assertFalse("no frame will come", group.pending)
        main()
        assertFalse(group.pending)

        layer.resume()
        assertTrue("GL draws the one that stayed again", group.pending)
        main()
        leave(other)
        main()
        assertTrue("no frame since", group.pending)
        frame()
        main()
        assertFalse(group.pending)

        // Everything left while the map was paused: nothing to wait for when it goes on.
        val last = surface(group = group)
        goLive(last)
        layer.pause()
        leave(last)
        layer.resume()
        assertFalse(group.pending)
    }

    @Test
    fun withoutARendererNobodyWaits() {
        fun leaving(): GlassExitGroup {
            val group = GlassExitGroup()
            val one = surface(group = group)
            goLive(one)
            leave(one)
            assertTrue(group.pending)
            return group
        }
        val restyled = leaving()
        layer.styleLoaded(null)
        assertFalse("the style took the layer with it", restyled.pending)
        layer.write("inStyle", true)

        val failed = leaving()
        fail()
        main()
        assertFalse("the renderer gave up", failed.pending)
        val frosted = GlassExitGroup()
        surface(group = frosted)
        main()
        assertFalse("and is not tried again", frosted.pending)
    }

    @Test
    fun switchedOffOrReleasedTheMapLetsGoAtOnce() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        goLive(one)
        layer.bind(null)
        assertFalse(group.pending)
        layer.bind(link)
        layer.write("inStyle", true)
        renderer = layer.read("installed")!!.read("renderer") as GlassRenderer
        main()
        goLive(one)
        assertTrue("switched on again", group.pending)
        leave(one)
        frame()
        step()
        layer.release()
        assertFalse(group.pending)
        main()
        assertFalse(group.pending)
    }

    @Test
    fun controlsOfAnotherLinkAreWaitedForUntilTheirGlassIsGone() {
        val group = GlassExitGroup()
        goLive(surface(group = group))
        val next = MapGlass(GlassRegistry(), Any())
        next.write("bounds", link.bounds)
        next.write("screen", link.screen)
        layer.bind(next)
        main()
        assertTrue("the same renderer still shows them", group.pending)
        assertTrue(frame().isEmpty())
        main()
        assertFalse(group.pending)
    }

    @Test
    fun aContextLostBeforeTheLastUiFrameTakesItsProofWithIt() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        goLive(one)
        leave(one)
        ShadowChoreographer.setPaused(true) // UI frames come with the clock only
        // The swap itself failed: its queued event runs all the same, right before the loss.
        frame()
        Shadows.shadowOf(Looper.getMainLooper()).idle()
        lose()
        Shadows.shadowOf(Looper.getMainLooper()).idle()
        main()
        assertTrue("maybe never on screen", group.pending)
        frame()
        main()
        assertFalse(group.pending)
    }

    @Test
    fun onlyAFrameOfTheNewContextCountsAfterALoss() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        goLive(one)
        leave(one)
        frame(swap = false)
        lose()
        swap()
        main()
        assertTrue("drawn, and lost before its swap", group.pending)
        frame()
        main()
        assertFalse(group.pending)

        // The new context's first frame may be on screen before the main thread hears of the loss.
        val other = surface(group = group)
        goLive(other)
        leave(other)
        lose()
        frame()
        val asked = repaints
        main()
        assertFalse(group.pending)
        assertEquals(asked, repaints)
    }

    @Test
    fun glassThatPacingTookAwayIsNotWaitedFor() {
        val group = GlassExitGroup()
        val one = surface(group = group)
        goLive(one)
        pan()
        slowFrames(6)
        main(1)
        assertTrue("veiled, and GL still draws it", group.pending)
        main(20)
        assertTrue("withheld, but still on screen", group.pending)
        assertTrue(frame().isEmpty())
        main()
        assertFalse("the control stands there frosted", group.pending)

        layer.cameraMotion(false)
        layer.touch(false)
        main(60)
        assertTrue("GL has it back", group.pending)
        leave(one)
        frame()
        main()
        assertFalse(group.pending)
    }

    // --- Their glass stays until something stands in for it
    // -----------------------------------------------------------

    @Test
    fun aFastMapDrawsKeptGlassOnUntilItIsLetGo() {
        val group = GlassExitGroup()
        val bar = surface(group = group)
        val locate = surface(top = 400f, group = group)
        val plate = surface(top = 700f)
        goLive(bar, locate, plate)
        val before = frame()
        val asked = repaints
        val letGo = registry.keep(listOf(bar, locate))
        leave(bar)
        assertEquals("GL draws between the two", before, frame())
        leave(locate)
        assertEquals("and before the UI's next frame", before, frame())
        assertEquals("the same picture asks for no frame", asked, repaints)
        assertFalse("the controls themselves are gone", bar.live.value || locate.live.value)
        main(20)
        assertTrue(group.pending)
        assertEquals("overlays keep clear of all of it", before, layer.liveRegions)

        // Search's plate comes over them: they stay where they were, under it.
        plate.place(20f, 120f, 320f, 420f)
        registry.changed(plate)
        main(1)
        assertEquals(before.take(2) + frame().last(), frame())
        assertEquals(120f - 60f, frame().last().top, 0f)
        main()
        assertTrue(group.pending)

        val last = repaints
        letGo()
        main(1)
        assertEquals("one frame, for the glass to go", last + 1, repaints)
        assertTrue("until that is on screen", group.pending)
        assertEquals(1, frame().size)
        main()
        assertFalse(group.pending)
        assertEquals(1, layer.liveRegions.size)
        main(20)
        assertEquals("and then it is quiet", last + 1, repaints)
    }

    @Test
    fun aLateMapIsWaitedForAfterKeptGlassIsLetGo() {
        val group = GlassExitGroup()
        val letGo = keptAndGone(group)
        main(10)
        letGo()
        main(40)
        assertTrue("however long the map takes", group.pending)
        assertTrue(frame(swap = false).isEmpty())
        main()
        assertTrue("drawn, but not on screen", group.pending)
        swap()
        main()
        assertFalse(group.pending)
    }

    @Test
    fun controlsThatComeBackTakeOverFromTheirKeptGlassInOneFrame() {
        val group = GlassExitGroup()
        val letGo = keptAndGone(group)
        assertEquals(1, frame().size)
        // One composition: what is back registers, the old glass is let go, and then the layout places it.
        val again = surface(group = group)
        letGo()
        assertEquals("not yet", 1, frame().size)
        main(1)
        assertEquals("one slab, never none or two", 1, frame().size)
        main()
        assertTrue(again.live.value)
        leave(again)
        assertTrue("nothing keeps this one", frame().isEmpty())
        main()
        assertFalse(group.pending)
    }

    @Test
    fun aMapThatStoppedShowingKeptGlassDoesNotBringItBack() {
        val ways =
            mapOf<String, () -> Unit>(
                "paused" to
                    {
                        layer.pause()
                        layer.resume()
                    },
                "another style" to
                    {
                        layer.styleLoaded(null)
                        layer.write("inStyle", true)
                    },
                "switched off and on" to
                    {
                        layer.bind(null)
                        layer.bind(link)
                        layer.write("inStyle", true)
                        renderer = layer.read("installed")!!.read("renderer") as GlassRenderer
                    },
            )
        for ((what, stop) in ways) {
            val group = GlassExitGroup()
            val letGo = keptAndGone(group)
            stop()
            assertTrue(what, frame().isEmpty())
            main()
            assertTrue(what, frame().isEmpty())
            assertFalse(what, group.pending)
            letGo()
            main()
        }
    }

    @Test
    fun aNewContextDrawsKeptGlassUntilItIsLetGo() {
        val group = GlassExitGroup()
        val letGo = keptAndGone(group)
        lose()
        assertEquals("its picture has no body yet", 1, frame().size)
        main()
        assertEquals(1, frame().size)
        assertTrue(group.pending)
        letGo()
        main()
        assertTrue(frame().isEmpty())
        main()
        assertFalse(group.pending)
    }

    @Test
    fun pacingTakesKeptGlassAwayForGood() {
        val group = GlassExitGroup()
        val letGo = keptAndGone(group)
        pan()
        slowFrames(6)
        main(21)
        assertTrue("withheld like all glass", frame().isEmpty())
        main()
        assertFalse(group.pending)
        layer.cameraMotion(false)
        layer.touch(false)
        main(60)
        assertTrue("the map rests, and nothing is left to show", frame().isEmpty())
        letGo()
    }

    @Test
    fun keptGlassTakesNoPlaceFromLiveSurfaces() {
        val stay = List(4) { surface(top = 100f + 110f * it) }
        val group = GlassExitGroup()
        val go = List(2) { surface(top = 600f + 110f * it, group = group) }
        val late = List(2) { surface(top = 900f + 110f * it) }
        goLive(*(stay + go + late).toTypedArray())
        val letGo = registry.keep(go)
        go.forEach { leave(it) }
        val fresh = List(2) { surface(top = 1200f + 110f * it) }
        main()
        assertEquals(MAX_GLASS_REGIONS, frame().size)
        main()
        assertTrue("live before, live now", (stay + late).all { it.live.value })
        assertTrue("the new ones are frosted meanwhile", fresh.none { it.live.value })
        letGo()
        main()
        assertEquals(MAX_GLASS_REGIONS, frame().size)
        main()
        assertTrue((stay + late + fresh).all { it.live.value })
        assertFalse(group.pending)
    }

    @Test
    fun glassTheMapNeverShowedIsNotKept() {
        val unseen = surface()
        registry.keep(listOf(unseen))
        leave(unseen)
        main()
        assertTrue(frame().isEmpty())
    }

    // --- Helpers -----------------------------------------------------------------------------------------------------

    /** The composition drops the surface: its node leaves the layout, then its registration ends. */
    private fun leave(surface: GlassEntry) {
        if (surface.unplace()) registry.changed(urgent = true)
        registry.unregister(surface)
    }

    /** One live control of [group] that left while its glass is kept. Returns what lets that go. */
    private fun keptAndGone(group: GlassExitGroup): () -> Unit {
        val one = surface(group = group)
        goLive(one)
        val letGo = registry.keep(listOf(one))
        leave(one)
        assertTrue(group.pending)
        return letGo
    }

    /** A 300 x 100 pill that the layout just placed. */
    private fun surface(top: Float = 100f, group: GlassExitGroup? = null) =
        GlassEntry(root).also {
            it.exitGroup = group
            it.style(GlassKind.PILL, 20f, 2f, 0f)
            it.place(20f, top, 320f, top + 100f)
            registry.register(it)
        }

    private fun goLive(vararg surfaces: GlassEntry) {
        main()
        frame()
        main()
        for (surface in surfaces) assertTrue("drawn, swapped and revealed", surface.live.value)
    }

    @Test
    fun uninstallAndReleaseClearReplayGroundAlongWithReplayGlass() {
        val replay = app.omniroute.santiago.rendering.MapReplay()
        layer.replay = replay
        assertNotNull(replay.glass)
        assertNotNull(replay.ground)

        layer.bind(null)
        assertNull(replay.glass)
        assertNull(replay.ground)

        layer.bind(link)
        assertNotNull(replay.glass)
        assertNotNull(replay.ground)

        layer.release()
        assertNull(replay.glass)
        assertNull(replay.ground)
    }

    private fun pan() {
        layer.touch(true)
        layer.cameraMotion(true)
    }

    /** Frames at about 19 fps under the finger. */
    private fun slowFrames(count: Int) =
        repeat(count) {
            frame()
            layer.inputMoved()
            nanos += 52_000_000L
        }

    /** The main thread runs only the next task that waits for it. */
    private fun step() = Shadows.shadowOf(Looper.getMainLooper()).runOneTask()

    /** The main thread runs what waits for it, and [frames] UI frames. */
    private fun main(frames: Int = 4) =
        repeat(frames) {
            Shadows.shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(16))
        }

    /** GL thread: one frame that draws every region it reads, or those of [mask]. What it read. */
    @Suppress("UNCHECKED_CAST")
    private fun frame(mask: Long? = null, swap: Boolean = true): List<GlassRegion> {
        val regions = (renderer.read("regions") as () -> List<GlassRegion>)()
        // The renderer's own signal: the layer hears of changes only, as from a real frame or context loss.
        if (regions.isNotEmpty()) (renderer.read("signal") as GlassLiveSignal).report(true)
        (renderer.read("onDrawn") as (Long) -> Unit)(mask ?: ((1L shl regions.size) - 1))
        if (swap) swap()
        return regions
    }

    /** GL thread: the frame is on screen, and the queued events run. */
    private fun swap() {
        while (afterSwap.isNotEmpty()) afterSwap.removeAt(0).run()
    }

    /** GL thread: the renderer gave up. */
    @Suppress("UNCHECKED_CAST") private fun fail() = (renderer.read("onFailure") as () -> Unit)()

    /** GL thread: MapLibre lost its context and has a new one. */
    private fun lose() {
        renderer.contextLost()
        renderer.contextCreated()
    }

    private fun Any.read(name: String): Any? = javaClass.getDeclaredField(name).apply { isAccessible = true }.get(this)

    private fun Any.write(name: String, value: Any) =
        javaClass.getDeclaredField(name).apply { isAccessible = true }.set(this, value)
}
