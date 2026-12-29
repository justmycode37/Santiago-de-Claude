package app.omniroute.santiago.map.glass

import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassPlan
import app.omniroute.santiago.rendering.glass.GlassStyle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassLayoutTest {
    // A 1080 x 2400 window; the map fills it below a 60 px status area the map does not cover.
    private val screen = GlassBounds(0f, 0f, 1080f, 2400f)
    private val map = GlassBounds(0f, 60f, 1080f, 2400f)

    private fun spec(
        id: Long,
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
        radius: Float = 24f,
        press: Float = 0f,
        density: Float = 2.625f,
        kind: GlassKind = GlassKind.CARD,
    ) = GlassSpec(id, kind, GlassBounds(left, top, right, bottom), radius, density, press)

    @Test
    fun regionsAreMapViewPixelsWithInsetsIncluded() {
        val placed = layoutGlass(listOf(spec(1, 32f, 200f, 1048f, 360f, kind = GlassKind.BAR)), map, screen)
        val region = placed.single().region
        assertEquals(1L, placed.single().id)
        assertEquals(32f, region.left, 0f)
        assertEquals(140f, region.top, 0f) // 200 in the window, 60 below the map's top
        assertEquals(1016f, region.width, 0f)
        assertEquals(160f, region.height, 0f)
        assertEquals(2.625f, region.density, 0f)
        assertEquals(GlassKind.BAR, region.kind)
    }

    @Test
    fun surfacesOffScreenOrOffTheMapStayFrosted() {
        val placed =
            layoutGlass(
                listOf(
                    spec(1, 32f, 2500f, 400f, 2600f), // below the window
                    spec(2, -500f, 300f, -10f, 400f), // left of the window
                    spec(3, 32f, 20f, 400f, 120f), // half over the status area, which the map does not cover
                    spec(4, 32f, 2300f, 400f, 2500f), // partly below the window: what is visible lies over the map
                    spec(5, 0f, 59.5f, 1080f, 200f), // flush with the map's top edge, within rounding
                ),
                map,
                screen,
            )
        assertEquals(listOf(4L, 5L), placed.map { it.id })
    }

    @Test
    fun degenerateSurfacesAndAMissingMapGiveNothing() {
        val nan = spec(1, Float.NaN, 0f, 10f, 10f)
        val flat = spec(2, 10f, 100f, 400f, 100.5f)
        val noDensity = spec(3, 10f, 100f, 400f, 300f, density = 0f)
        assertTrue(layoutGlass(listOf(nan, flat, noDensity), map, screen).isEmpty())
        val ok = spec(4, 10f, 100f, 400f, 300f)
        assertTrue(layoutGlass(listOf(ok), GlassBounds.NONE, screen).isEmpty())
        // An unknown window falls back to the map's own bounds.
        assertEquals(1, layoutGlass(listOf(ok), map, GlassBounds.NONE).size)
    }

    @Test
    fun radiusAndPressAreClamped() {
        val placed =
            layoutGlass(
                listOf(
                    spec(1, 0f, 100f, 200f, 160f, radius = 500f, press = 3f),
                    spec(2, 0f, 300f, 200f, 360f, radius = Float.NaN, press = Float.NaN),
                ),
                map,
                screen,
            )
        assertEquals(30f, placed[0].region.radius, 0f)
        assertEquals(1f, placed[0].region.press, 0f)
        assertEquals(0f, placed[1].region.radius, 0f)
        assertEquals(0f, placed[1].region.press, 0f)
    }

    @Test
    fun theFocusOfAPressFollowsTheSurfaceAndIsMadeSafe() {
        fun region(x: Float, y: Float) =
            layoutGlass(
                    listOf(
                        GlassSpec(
                            1,
                            GlassKind.BAR,
                            GlassBounds(0f, 100f, 300f, 160f),
                            30f,
                            2f,
                            0.5f,
                            focusX = x,
                            focusY = y,
                        ),
                    ),
                    map,
                    screen,
                )
                .single()
                .region
        val aimed = region(0.2f, 0.9f)
        assertEquals(0.2f, aimed.focusX, 0f)
        assertEquals(0.9f, aimed.focusY, 0f)
        val unsafe = region(Float.NaN, -3f)
        assertEquals(0.5f, unsafe.focusX, 0f)
        assertEquals(0f, unsafe.focusY, 0f)
        // A finger that slides along a pressed surface is a new picture.
        fun shot(x: Float) = listOf(PlacedGlass(1, region(x, 0.5f)))
        assertTrue(GlassSnapshot.of(1, shot(0.2f)).sameAs(shot(0.2f)))
        assertFalse(GlassSnapshot.of(1, shot(0.2f)).sameAs(shot(0.3f)))
    }

    @Test
    fun theNumberOfGlassRegionsIsBounded() {
        val many = (1..MAX_GLASS_REGIONS + 5).map { spec(it.toLong(), 0f, 100f + it * 10f, 100f, 150f + it * 10f) }
        val placed = layoutGlass(many, map, screen)
        assertEquals(MAX_GLASS_REGIONS, placed.size)
        assertEquals(1L, placed.first().id)
    }

    @Test
    fun everyPlacedSurfaceFitsTheRenderersBudget() {
        // One cap for both: a placed surface the renderer could not draw would turn transparent over plain map.
        assertEquals(GlassPlan.MAX_REGIONS, MAX_GLASS_REGIONS)
        val many = (1..20).map { spec(it.toLong(), 0f, 100f + it * 80f, 300f, 160f + it * 80f, kind = GlassKind.PILL) }
        val snapshot = GlassSnapshot.of(1, layoutGlass(many, map, screen))
        val plan = GlassPlan().apply { plan(snapshot.regions, 0, 0, 1080, 2340, GlassStyle.DARK, msaa = false) }
        assertEquals(snapshot.regions.size, plan.count)
        assertEquals((1L shl snapshot.regions.size) - 1, plan.plannedMask())
    }

    @Test
    fun snapshotsCompareByIdAndGeometry() {
        val placed = layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen)
        val snapshot = GlassSnapshot.of(1, placed)
        assertTrue(snapshot.sameAs(layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen)))
        assertFalse(snapshot.sameAs(layoutGlass(listOf(spec(1, 0f, 101f, 200f, 161f)), map, screen)))
        assertFalse(snapshot.sameAs(layoutGlass(listOf(spec(2, 0f, 100f, 200f, 160f)), map, screen)))
        assertFalse(snapshot.sameAs(emptyList()))
        assertTrue(GlassSnapshot.EMPTY.sameAs(emptyList()))
    }

    private fun drawnAll(snapshot: GlassSnapshot, epoch: Int = 0) =
        GlassDrawn(snapshot, (1L shl snapshot.ids.size) - 1, epoch)

    @Test
    fun aSurfaceIsLiveOnlyOnceTheRendererDrewIt() {
        val one = GlassSnapshot.of(1, layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen))
        val two =
            GlassSnapshot.of(
                2,
                layoutGlass(listOf(spec(1, 0f, 120f, 200f, 180f), spec(2, 0f, 400f, 200f, 460f)), map, screen),
            )
        // Nothing drawn yet, or the renderer is not drawing (context lost, failed, paused).
        assertTrue(liveGlassIds(one, GlassDrawn.NONE, drawing = true).isEmpty())
        assertTrue(liveGlassIds(one, drawnAll(one), drawing = false).isEmpty())
        assertEquals(setOf(1L), liveGlassIds(one, drawnAll(one), drawing = true))
        // Surface 1 moved and keeps its glass while GL catches up; the new surface 2 waits for its first frame.
        assertEquals(setOf(1L), liveGlassIds(two, drawnAll(one), drawing = true))
        assertEquals(setOf(1L, 2L), liveGlassIds(two, drawnAll(two), drawing = true))
        // A surface that left is never live, even if the renderer still holds the frame that drew it.
        assertTrue(liveGlassIds(GlassSnapshot.EMPTY, drawnAll(two), drawing = true).isEmpty())
        assertEquals(listOf(two.regions[1]), two.regionsOf(setOf(2L)))
    }

    @Test
    fun onlyTheSurfacesTheFrameCompositedAreLive() {
        val two =
            GlassSnapshot.of(
                1,
                layoutGlass(listOf(spec(1, 0f, 120f, 200f, 180f), spec(2, 0f, 400f, 200f, 460f)), map, screen),
            )
        // The frame read both but drew only the second (the first was off its viewport): the first stays frosted.
        assertEquals(setOf(2L), liveGlassIds(two, GlassDrawn(two, 0b10L, 0), drawing = true))
        // A frame that read the snapshot and drew nothing (no viewport, skipped, blocked) makes nothing live.
        assertTrue(liveGlassIds(two, GlassDrawn(two, 0L, 0), drawing = true).isEmpty())
        // Bits past the snapshot mean nothing.
        assertEquals(setOf(1L), liveGlassIds(two, GlassDrawn(two, 0b101L, 0), drawing = true))
    }

    @Test
    fun theLedgerRecordsChangesOnlyAndForgetsAtEveryTransition() {
        val one = GlassSnapshot.of(1, layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen))
        val ledger = GlassDrawLedger()
        val epoch = ledger.epoch
        assertTrue(ledger.live(one, drawing = true).isEmpty())
        assertTrue(ledger.record(one, 1L, epoch))
        // The same frame again is no news: no post, no allocation, no refresh.
        assertFalse(ledger.record(one, 1L, epoch))
        assertEquals(setOf(1L), ledger.live(one, drawing = true))
        // A pause, a resume or a new style: what was drawn before no longer counts.
        ledger.invalidate()
        assertTrue(ledger.live(one, drawing = true).isEmpty())
        // A frame that read its snapshot before the transition and finished after it still does not count.
        assertFalse(ledger.record(one, 1L, epoch))
        assertTrue(ledger.live(one, drawing = true).isEmpty())
        // The next frame reads the new epoch, is news even with the same subset, and counts.
        assertTrue(ledger.record(one, 1L, ledger.epoch))
        assertEquals(setOf(1L), ledger.live(one, drawing = true))
        // A frame that drew nothing of it takes the glass away again.
        assertTrue(ledger.record(one, 0L, ledger.epoch))
        assertTrue(ledger.live(one, drawing = true).isEmpty())
    }

    @Test
    fun aSurfaceBackAfterAnEmptyFrameWaitsForGlAgain() {
        val one = GlassSnapshot.of(1, layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen))
        val back = GlassSnapshot.of(3, layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen))
        val ledger = GlassDrawLedger()
        ledger.record(one, 1L, ledger.epoch)
        ledger.record(GlassSnapshot.EMPTY, 0L, ledger.epoch) // every surface left for a frame
        assertTrue(ledger.live(back, drawing = true).isEmpty())
        ledger.record(back, 1L, ledger.epoch)
        assertEquals(setOf(1L), ledger.live(back, drawing = true))
    }

    @Test
    fun retuningKeepsTheGlassAndAToneFlipWaitsForAFrameInTheNewTone() {
        val placed = layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen)
        val night = GlassSnapshot.of(1, placed, GlassStyle.adjusted(light = false))
        val tuned = GlassSnapshot.of(2, placed, GlassStyle.adjusted(light = false, frost = 1f, tint = 0f, depth = 1f))
        val day = GlassSnapshot.of(3, placed, GlassStyle.adjusted(light = true))
        assertEquals(setOf(1L), liveGlassIds(tuned, drawnAll(night), drawing = true))
        assertTrue(liveGlassIds(day, drawnAll(night), drawing = true).isEmpty())
        assertTrue(liveGlassIds(night, drawnAll(day), drawing = true).isEmpty())
        assertEquals(setOf(1L), liveGlassIds(day, drawnAll(day), drawing = true))
    }

    @Test
    fun onlyAChangeOfThePictureIsANewSnapshot() {
        val placed = layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen)
        val snapshot = GlassSnapshot.of(1, placed, GlassStyle.adjusted(light = false))
        assertTrue(snapshot.sameAs(placed, GlassStyle.adjusted(light = false)))
        assertFalse(snapshot.sameAs(placed, GlassStyle.adjusted(light = false, tint = 0.8f)))
        assertFalse(snapshot.sameAs(placed, GlassStyle.adjusted(light = true)))
        // With nothing to draw, retuning asks for no frame.
        assertTrue(GlassSnapshot.EMPTY.sameAs(emptyList(), GlassStyle.adjusted(light = true, tint = 0.8f)))
    }

    @Test
    fun anotherKindOrAnOutgrownSurfaceWaitsForGlAgain() {
        fun shot(height: Float, top: Float = 100f, kind: GlassKind = GlassKind.CARD) =
            GlassSnapshot.of(1, layoutGlass(listOf(spec(1, 0f, top, 200f, top + height, kind = kind)), map, screen))
        val drawn = drawnAll(shot(100f))
        assertEquals(setOf(1L), liveGlassIds(shot(200f), drawn, drawing = true))
        assertTrue(liveGlassIds(shot(201f), drawn, drawing = true).isEmpty())
        assertEquals(setOf(1L), liveGlassIds(shot(40f, top = 900f), drawn, drawing = true))
        assertTrue(liveGlassIds(shot(100f, kind = GlassKind.PILL), drawn, drawing = true).isEmpty())
    }

    @Test
    fun theLedgerJudgesOneChangedSurfaceAsTheNextSnapshotWould() {
        val two =
            GlassSnapshot.of(
                1,
                layoutGlass(listOf(spec(1, 0f, 100f, 200f, 200f), spec(2, 0f, 400f, 200f, 500f)), map, screen),
            )
        val ledger = GlassDrawLedger()
        assertFalse("nothing drawn", ledger.serves(1, GlassKind.CARD, 200f, 100f))
        ledger.record(two, 0b01L, ledger.epoch)
        for ((kind, width, height, serves) in
            listOf(
                Change(GlassKind.CARD, 200f, 100f, true),
                Change(GlassKind.CARD, 400f, 200f, true),
                Change(GlassKind.CARD, 20f, 10f, true),
                Change(GlassKind.CARD, 401f, 100f, false),
                Change(GlassKind.CARD, 200f, 201f, false),
                Change(GlassKind.PILL, 200f, 100f, false),
            )) {
            val name = "$kind $width x $height"
            assertEquals(name, serves, ledger.serves(1, kind, width, height))
            val next = layoutGlass(listOf(spec(1, 0f, 600f, width, 600f + height, kind = kind)), map, screen)
            assertEquals(name, serves, 1L in ledger.live(GlassSnapshot.of(2, next), drawing = true))
        }
        assertFalse("read, but left out", ledger.serves(2, GlassKind.CARD, 200f, 100f))
        assertFalse("never seen", ledger.serves(3, GlassKind.CARD, 200f, 100f))
        ledger.invalidate()
        assertFalse("voided", ledger.serves(1, GlassKind.CARD, 200f, 100f))
        ledger.record(two, 0b01L, ledger.epoch)
        assertTrue(ledger.serves(1, GlassKind.CARD, 200f, 100f))
        ledger.forget()
        assertFalse("its context is gone", ledger.serves(1, GlassKind.CARD, 200f, 100f))
    }

    private data class Change(val kind: GlassKind, val width: Float, val height: Float, val serves: Boolean)

    @Test
    fun aLostContextForgetsWhatWasDrawnSoTheNewOneMustDrawAndSwapAgain() {
        val one = GlassSnapshot.of(1, layoutGlass(listOf(spec(1, 0f, 100f, 200f, 160f)), map, screen))
        val ledger = GlassDrawLedger()
        val events = ArrayList<Runnable>()
        val relay = GlassSwapRelay { snapshot, mask, epoch -> ledger.record(snapshot, mask, epoch) }
        relay.queue = { events += it }
        fun swap() {
            while (events.isNotEmpty()) events.removeAt(0).run()
        }
        relay.drawn(one, 1L, ledger.epoch)
        swap()
        assertEquals(setOf(1L), ledger.live(one, drawing = true))
        // Lost in the foreground, then the same frame again on the new context: not before its own swap.
        relay.forget()
        ledger.forget()
        assertTrue(ledger.live(one, drawing = true).isEmpty())
        relay.drawn(one, 1L, ledger.epoch)
        assertTrue(ledger.live(one, drawing = true).isEmpty())
        swap()
        assertEquals(setOf(1L), ledger.live(one, drawing = true))
        // A frame still waiting for its swap when the context goes never counts.
        relay.drawn(one, 3L, ledger.epoch)
        relay.forget()
        ledger.forget()
        swap()
        assertTrue(ledger.live(one, drawing = true).isEmpty())
    }

    @Test
    fun batterySaverHeatAndHighContrastTurnGlassFrosted() {
        assertTrue(glassAllowed(powerSave = false, thermalStatus = 0, highContrast = false))
        assertTrue(glassAllowed(powerSave = false, thermalStatus = GLASS_THERMAL_LIMIT - 1, highContrast = false))
        assertFalse(glassAllowed(powerSave = true, thermalStatus = 0, highContrast = false))
        assertFalse(glassAllowed(powerSave = false, thermalStatus = GLASS_THERMAL_LIMIT, highContrast = false))
        assertFalse(glassAllowed(powerSave = false, thermalStatus = 0, highContrast = true))
        assertTrue(GlassConditions().allowed)
    }
}
