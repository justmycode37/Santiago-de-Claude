package app.omniroute.santiago.rendering

import app.omniroute.santiago.rendering.glass.GlassBackdropTouch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Which frames MapLibre has to draw, and which are the kept picture with the moving layers over it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MapReplayTest {
    private var now = 10_000L
    private val log = ArrayList<String>()
    private val events = ArrayDeque<Runnable>()
    private var mapAsked = false
    private var pins = 0

    private val picture =
        object : StillPicture {
            var takes = true
            var begins = true
            var shows = true

            override fun take(): Boolean {
                log += "take"
                return takes
            }

            var lifts = true
            var keepsSheet = true

            override fun lift(sheet: Int): Boolean {
                log += "lift$sheet"
                if (!lifts) return false
                sheets += sheet
                aloft = true
                return true
            }

            override fun ground(): Boolean {
                log += "ground"
                aloft = false
                return keepsSheet
            }

            override fun lay(sheet: Int) {
                log += "lay$sheet"
            }

            override fun drop(sheet: Int) {
                sheets -= sheet
            }

            val sheets = HashSet<Int>()
            /** Lifted and not grounded again: MapLibre would go on drawing there for good. */
            var aloft = false

            override fun begin(): Boolean {
                log += "begin"
                return begins
            }

            override fun show(): Boolean {
                log += "show"
                return shows
            }

            override fun mapDrew() {}

            override fun contextCreated() {}

            override fun contextLost() {}

            override fun release() {
                log += "release"
            }
        }

    private fun layer(name: String) =
        MapLayerBridge(
            object : MapLayerRenderer {
                override fun contextCreated() {}

                override fun render(frame: MapLayerFrame) {
                    log += "$name@${frame.zoom}"
                }

                override val repeats
                    get() = markerRepeats

                override fun touches(x0: Int, y0: Int, x1: Int, y1: Int) = markerTouches

                override fun contextLost() {}

                override fun contextDestroyed() {}
            },
        )

    private var markerRepeats = false
    private var markerTouches = false
    private val vehicles = layer("vehicles")
    private val follow = layer("follow")
    private val glass = layer("glass")
    /** The main thread's queue; null: runs at once. */
    private var main: ArrayDeque<Runnable>? = null
    private val replay = MapReplay(picture, { now }) { r -> main?.add(r) ?: r.run() }

    private fun MapLayerBridge.call(name: String, vararg args: Any) {
        val types = args.map { it.javaClass }.toTypedArray()
        MapLayerBridge::class.java.getDeclaredMethod(name, *types).also { it.isAccessible = true }.invoke(this, *args)
    }

    private fun mark(name: String) =
        MapReplay::class.java.getDeclaredField(name).also { it.isAccessible = true }.get(replay) as MapLayerBridge

    private val floor = mark("floor")
    private val ceiling = mark("ceiling")

    /** MapLibre draws a whole frame at [zoom]. */
    private fun mapFrame(zoom: Double = 16.0) {
        mapAsked = false
        log += "map"
        val values = DoubleArray(MapLayerFrame.SIZE).also { it[4] = zoom }
        floor.call("onRender", values)
        vehicles.call("onRender", values)
        if (pins and MapReplay.LOWER != 0) log += "lower pins"
        if (followDraws) follow.call("onRender", values)
        if (pins and MapReplay.UPPER != 0) log += "upper pins"
        midFrame?.invoke()
        ceiling.call("onRender", values)
        assertFalse("MapLibre is back in its own framebuffer", picture.aloft)
        glass.call("onRender", values)
    }

    private var followDraws = true
    private var midFrame: (() -> Unit)? = null

    /** Runs what was asked for, as the render thread does: queued events first, then the map's frame. */
    private fun draw(): List<String> {
        log.clear()
        while (events.isNotEmpty()) events.removeFirst().run()
        if (mapAsked) mapFrame()
        return log.filter { it != "begin" && it != "show" }
    }

    @Before
    fun connect() {
        replay.markers = listOf(vehicles, follow)
        replay.glass = glass
        replay.repaintMap = { mapAsked = true }
        replay.queue = { events += it }
        replay.pins = { pins }
        replay.running = true
        mapFrame()
        now += 1_000
    }

    private val whole = listOf("map", "vehicles@16.0", "follow@16.0", "glass@16.0")
    private val wholeKept = listOf("map", "take", "vehicles@16.0", "follow@16.0", "glass@16.0")
    private val again = listOf("vehicles@16.0", "follow@16.0", "glass@16.0")

    @Test
    fun aStillMapIsDrawnOnceAndThenOnlyWhatMovesOnIt() {
        replay.markersChanged()
        assertEquals(wholeKept, draw())
        repeat(5) {
            now += 33
            replay.markersChanged()
            assertEquals(again, draw())
        }
        replay.glassChanged()
        assertEquals(again, draw())
    }

    @Test
    fun manyRequestsBeforeAFrameDrawOneFrame() {
        replay.markersChanged()
        draw()
        repeat(4) {
            replay.markersChanged()
            replay.glassChanged()
        }
        assertEquals(again, draw())
        assertEquals(emptyList<String>(), draw())
    }

    /** A tile has arrived, or a label fades. */
    private fun ownFrame(zoom: Double = 16.0): List<String> {
        log.clear()
        mapFrame(zoom)
        return log.toList()
    }

    @Test
    fun everyFrameOfTheMapBringsANewPicture() {
        replay.markersChanged()
        draw()
        now += 33
        assertEquals(listOf("map", "take", "vehicles@15.5", "follow@15.5", "glass@15.5"), ownFrame(15.5))
        now += 33
        replay.markersChanged()
        assertEquals(listOf("vehicles@15.5", "follow@15.5", "glass@15.5"), draw())
    }

    @Test
    fun markersOnAMapThatDrawsByItselfNeverAskItForAFrame() {
        // MapLibre goes on drawing for a while when it is asked for a frame soon after placing labels: markers that
        // did so for each of their steps would keep it drawing for good.
        replay.markersChanged()
        draw()
        repeat(20) {
            now += 16
            ownFrame()
            now += 16
            replay.markersChanged()
            assertEquals(false, mapAsked)
            assertEquals(again, draw())
        }
    }

    @Test
    fun aMapNothingMovesOnIsNotCopied() {
        assertEquals(whole, ownFrame())
        replay.markersChanged()
        draw()
        now += MapReplay.WANTED_MS + 1
        assertEquals(whole, ownFrame())
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun aFrameOfTheMapShowsWhatWasAskedForBeforeIt() {
        replay.markersChanged()
        draw()
        replay.markersChanged()
        ownFrame()
        assertEquals(emptyList<String>(), draw())
        replay.markersChanged()
        assertEquals(again, draw())
    }

    @Test
    fun aMovingCameraDrawsWholeFrames() {
        replay.markersChanged()
        draw()
        replay.moving = true
        replay.markersChanged()
        assertEquals(whole, draw())
        replay.moving = false
        now += 1_000
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun aRequestTheCameraOvertakesStillGetsItsFrame() {
        replay.markersChanged()
        draw()
        replay.markersChanged()
        replay.moving = true
        assertEquals(whole, draw())
    }

    @Test
    fun pinsOverTheMarkersAreKeptOnSheetsInTheirPlace() {
        pins = MapReplay.LOWER or MapReplay.UPPER
        replay.markersChanged()
        assertEquals(
            listOf(
                "map",
                "take",
                "lift0",
                "lower pins",
                "ground",
                "lift1",
                "upper pins",
                "ground",
                "vehicles@16.0",
                "lay0",
                "follow@16.0",
                "lay1",
                "glass@16.0",
            ),
            draw(),
        )
        val replayed = listOf("vehicles@16.0", "lay0", "follow@16.0", "lay1", "glass@16.0")
        replay.markersChanged()
        assertEquals(replayed, draw())
        replay.glassChanged()
        assertEquals(replayed, draw())
    }

    @Test
    fun onlyTheSheetsOfThePinsThatShowAreMade() {
        pins = MapReplay.LOWER
        replay.markersChanged()
        assertEquals(
            listOf(
                "map",
                "take",
                "lift0",
                "lower pins",
                "ground",
                "vehicles@16.0",
                "lay0",
                "follow@16.0",
                "glass@16.0",
            ),
            draw(),
        )
        // Other pins need another picture, no pins the plain one.
        pins = MapReplay.UPPER
        replay.markersChanged()
        assertEquals(
            listOf(
                "map",
                "take",
                "lift1",
                "upper pins",
                "ground",
                "vehicles@16.0",
                "follow@16.0",
                "lay1",
                "glass@16.0",
            ),
            draw(),
        )
        replay.markersChanged()
        assertEquals(listOf("vehicles@16.0", "follow@16.0", "lay1", "glass@16.0"), draw())
        pins = 0
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun pinsAmongTheBlocksKeepTheirPlace() {
        replay.markersChanged()
        draw()
        pins = MapReplay.LOWER or MapReplay.SOLID
        val pinned = listOf("map", "vehicles@16.0", "lower pins", "follow@16.0", "glass@16.0")
        replay.markersChanged()
        assertEquals(pinned, draw())
        // Glass is above the pins, so for glass alone everything below it is one picture.
        replay.glassChanged()
        assertEquals(pinned.dropLast(1) + "take" + pinned.last(), draw())
        replay.glassChanged()
        assertEquals(listOf("glass@16.0"), draw())
        replay.markersChanged()
        assertEquals(pinned, draw())
    }

    @Test
    fun aMapThatDoesNotKeepToTheSheetGetsNone() {
        picture.keepsSheet = false
        pins = MapReplay.LOWER
        replay.markersChanged()
        draw()
        val pinned = listOf("map", "vehicles@16.0", "lower pins", "follow@16.0", "glass@16.0")
        repeat(3) {
            now += 1_000
            replay.markersChanged()
            assertEquals(pinned, draw())
        }
        // Without pins the picture still serves.
        pins = 0
        replay.markersChanged()
        assertEquals(wholeKept, draw())
        replay.markersChanged()
        assertEquals(again, draw())
    }

    @Test
    fun aMissingMarkerLayerNeverLeavesMapLibreOnASheet() {
        followDraws = false
        for (kind in listOf(MapReplay.LOWER, MapReplay.UPPER, MapReplay.LOWER or MapReplay.UPPER)) {
            pins = kind
            replay.markersChanged()
            draw()
            // (mapFrame checks where MapLibre draws) The picture is not used, and no other is made.
            replay.markersChanged()
            assertEquals("map", draw().first())
            assertEquals(emptySet<Int>(), picture.sheets)
        }
    }

    @Test
    fun aSheetThatCannotBeMadeCostsNoPins() {
        pins = MapReplay.LOWER or MapReplay.UPPER
        replay.markersChanged()
        draw()
        assertEquals(setOf(0, 1), picture.sheets)
        // A frame of the map's own in which the memory is gone.
        picture.lifts = false
        assertFalse("lift0 failed, so nothing is laid from it" in ownFrame())
        // The map is asked again right away, and draws its pins itself.
        assertEquals(listOf("map", "vehicles@16.0", "lower pins", "follow@16.0", "upper pins", "glass@16.0"), draw())
    }

    @Test
    fun sheetsNoPinsNeedAreGivenBack() {
        pins = MapReplay.LOWER or MapReplay.UPPER
        replay.markersChanged()
        draw()
        pins = MapReplay.UPPER
        replay.markersChanged()
        draw()
        assertEquals(setOf(1), picture.sheets)
        pins = 0
        replay.markersChanged()
        draw()
        assertEquals(emptySet<Int>(), picture.sheets)
    }

    @Test
    fun aPictureThrownAwayDuringAFrameStaysAway() {
        midFrame = {
            midFrame = null
            replay.forget()
        }
        replay.markersChanged()
        draw()
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun replaysThatFollowEachOtherLetTheMapDrawInBetween() {
        replay.markersChanged()
        draw()
        // Glass changes while its last picture is being shown: the next one is not waiting in the render thread's
        // queue, which MapLibre empties before it draws, but comes back over the main thread.
        val tasks = ArrayDeque<Runnable>().also { main = it }
        replay.markers =
            listOf(
                vehicles,
                MapLayerBridge(
                        object : MapLayerRenderer {
                            override fun contextCreated() {}

                            override fun render(frame: MapLayerFrame) = replay.glassChanged()

                            override fun contextLost() {}

                            override fun contextDestroyed() {}
                        },
                    )
                    .also { it.call("onRender", DoubleArray(MapLayerFrame.SIZE)) },
            )
        while (events.isNotEmpty()) events.removeFirst().run()
        tasks.clear()
        replay.glassChanged()
        assertEquals(1, events.size)
        events.removeFirst().run()
        assertEquals(0, events.size)
        assertEquals(1, tasks.size)
        tasks.removeFirst().run()
        assertEquals(1, events.size)
    }

    @Test
    fun aCopyWithTheMarkersInItEndsWithTheirNextStep() {
        pins = MapReplay.LOWER or MapReplay.SOLID
        replay.glassChanged()
        draw()
        replay.markersChanged()
        replay.glassChanged()
        assertEquals("no old markers before the map has drawn the new ones", 0, events.size)
        assertEquals("map", draw().first())
    }

    @Test
    fun theGlassHearsWhatHasChangedUnderIt() {
        val told = ArrayList<String>()
        replay.ground = GlassGround { copy, moved, touched ->
            told +=
                "$copy ${if (moved) "moved" else "still"} ${if (touched.touches(0, 0, 9, 9)) "touched" else "clear"}"
        }
        fun step(repeats: Boolean, touches: Boolean) {
            markerRepeats = repeats
            markerTouches = touches
            replay.glassChanged()
            draw()
        }
        replay.markersChanged()
        draw()
        assertEquals("the map's own frames say nothing", emptyList<String>(), told)
        // The first replay cannot know what the glass was drawn over before.
        step(repeats = true, touches = true)
        step(repeats = true, touches = true)
        step(repeats = false, touches = false)
        step(repeats = true, touches = false)
        assertEquals(listOf("1 moved touched", "1 still touched", "1 moved clear", "1 still clear"), told)

        // Markers that change while no glass is drawn are not forgotten.
        told.clear()
        val glass = replay.glass
        replay.glass = null
        step(repeats = false, touches = false)
        replay.glass = glass
        step(repeats = true, touches = false)
        assertEquals(listOf("1 moved clear"), told)

        // Another picture of the map, and one with the markers in it.
        told.clear()
        ownFrame()
        step(repeats = true, touches = false)
        pins = MapReplay.LOWER or MapReplay.SOLID
        replay.glassChanged()
        draw()
        step(repeats = false, touches = true)
        assertEquals(2, told.size)
        assertEquals("2", told[0].substringBefore(' '))
        assertEquals("3 still clear", told[1])
    }

    @Test
    fun theGlassHearsOfAFrameThatNeverReachedTheScreen() {
        var missed = 0
        replay.ground =
            object : GlassGround {
                override fun tell(copy: Int, moved: Boolean, touched: GlassBackdropTouch) {}

                override fun missed() {
                    missed++
                }
            }
        replay.markersChanged()
        draw()
        replay.glassChanged()
        draw()
        assertEquals(0, missed)
        picture.shows = false
        replay.glassChanged()
        draw()
        assertEquals(1, missed)
    }

    @Test
    fun aPausedMapDrawsNothing() {
        replay.markersChanged()
        draw()
        replay.markersChanged()
        replay.running = false
        assertEquals(emptyList<String>(), draw())
        replay.forget()
        replay.running = true
        now += 1_000
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun aLostSurfaceFallsBackToAWholeFrame() {
        replay.markersChanged()
        draw()
        picture.begins = false
        replay.markersChanged()
        assertEquals(wholeKept, draw())
        picture.begins = true
        picture.shows = false
        replay.markersChanged()
        assertEquals(again + wholeKept, draw())
    }

    @Test
    fun aDeviceThatCannotKeepThePictureDrawsWholeFrames() {
        picture.takes = false
        replay.markersChanged()
        assertEquals(wholeKept, draw())
        repeat(3) {
            now += 1_000
            replay.markersChanged()
            assertEquals(whole, draw())
        }
    }

    @Test
    fun aLayerTheMapHasNotDrawnYetIsLeftOut() {
        val fresh = layer("fresh")
        replay.markersChanged()
        draw()
        replay.glass = fresh
        replay.markersChanged()
        assertEquals(listOf("vehicles@16.0", "follow@16.0"), draw())
    }
}
