package app.omniroute.santiago.rendering

import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Which frames MapLibre has to draw, and which are the kept picture with the signs over it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MapReplayTest {
    private var now = 10_000L
    private val log = ArrayList<String>()
    private val events = ArrayDeque<Runnable>()
    private var mapAsked = false

    private val picture =
        object : StillPicture {
            var takes = true
            var begins = true
            var shows = true

            override fun take(): Boolean {
                log += "take"
                return takes
            }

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

                override fun contextLost() {}

                override fun contextDestroyed() {}
            },
        )

    private val signs = layer("signs")
    /** The main thread's queue; null: runs at once. */
    private var main: ArrayDeque<Runnable>? = null
    private val replay = MapReplay(picture, { now }) { r -> main?.add(r) ?: r.run() }

    private fun MapLayerBridge.call(name: String, vararg args: Any) {
        val types = args.map { it.javaClass }.toTypedArray()
        MapLayerBridge::class.java.getDeclaredMethod(name, *types).also { it.isAccessible = true }.invoke(this, *args)
    }

    private val mark =
        MapReplay::class.java.getDeclaredField("mark").also { it.isAccessible = true }.get(replay) as MapLayerBridge

    /** MapLibre draws a whole frame at [zoom]. */
    private fun mapFrame(zoom: Double = 16.0) {
        mapAsked = false
        log += "map"
        val values = DoubleArray(MapLayerFrame.SIZE).also { it[4] = zoom }
        midFrame?.invoke()
        mark.call("onRender", values)
        signs.call("onRender", values)
    }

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
        replay.signs = signs
        replay.repaintMap = { mapAsked = true }
        replay.queue = { events += it }
        replay.running = true
        mapFrame()
        now += 1_000
    }

    private val whole = listOf("map", "signs@16.0")
    private val wholeKept = listOf("map", "take", "signs@16.0")
    private val again = listOf("signs@16.0")

    @Test
    fun aStillMapIsDrawnOnceAndThenOnlyTheSignsOnIt() {
        replay.signsChanged()
        assertEquals(wholeKept, draw())
        repeat(5) {
            now += 33
            replay.signsChanged()
            assertEquals(again, draw())
        }
    }

    @Test
    fun manyRequestsBeforeAFrameDrawOneFrame() {
        replay.signsChanged()
        draw()
        repeat(4) { replay.signsChanged() }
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
        replay.signsChanged()
        draw()
        now += 33
        assertEquals(listOf("map", "take", "signs@15.5"), ownFrame(15.5))
        now += 33
        replay.signsChanged()
        assertEquals(listOf("signs@15.5"), draw())
    }

    @Test
    fun signsOnAMapThatDrawsByItselfNeverAskItForAFrame() {
        // MapLibre goes on drawing for a while when it is asked for a frame soon after placing labels: vehicles that
        // did so for each of their steps would keep it drawing for good.
        replay.signsChanged()
        draw()
        repeat(20) {
            now += 16
            ownFrame()
            now += 16
            replay.signsChanged()
            assertEquals(false, mapAsked)
            assertEquals(again, draw())
        }
    }

    @Test
    fun aMapNothingChangesOnIsNotCopied() {
        assertEquals(whole, ownFrame())
        replay.signsChanged()
        draw()
        now += MapReplay.WANTED_MS + 1
        assertEquals(whole, ownFrame())
        replay.signsChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun aFrameOfTheMapShowsWhatWasAskedForBeforeIt() {
        replay.signsChanged()
        draw()
        replay.signsChanged()
        ownFrame()
        assertEquals(emptyList<String>(), draw())
        replay.signsChanged()
        assertEquals(again, draw())
    }

    @Test
    fun aMovingCameraDrawsWholeFrames() {
        replay.signsChanged()
        draw()
        replay.moving = true
        replay.signsChanged()
        assertEquals(whole, draw())
        replay.moving = false
        now += 1_000
        replay.signsChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun aRequestTheCameraOvertakesStillGetsItsFrame() {
        replay.signsChanged()
        draw()
        replay.signsChanged()
        replay.moving = true
        assertEquals(whole, draw())
    }

    @Test
    fun aPictureThrownAwayDuringAFrameStaysAway() {
        midFrame = {
            midFrame = null
            replay.forget()
        }
        replay.signsChanged()
        draw()
        replay.signsChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun replaysThatFollowEachOtherLetTheMapDrawInBetween() {
        replay.signsChanged()
        draw()
        // Signs change while their last picture is being shown: the next one is not waiting in the render thread's
        // queue, which MapLibre empties before it draws, but comes back over the main thread.
        val tasks = ArrayDeque<Runnable>().also { main = it }
        replay.signs =
            MapLayerBridge(
                    object : MapLayerRenderer {
                        override fun contextCreated() {}

                        override fun render(frame: MapLayerFrame) = replay.signsChanged()

                        override fun contextLost() {}

                        override fun contextDestroyed() {}
                    },
                )
                .also { it.call("onRender", DoubleArray(MapLayerFrame.SIZE)) }
        while (events.isNotEmpty()) events.removeFirst().run()
        tasks.clear()
        replay.signsChanged()
        assertEquals(1, events.size)
        events.removeFirst().run()
        assertEquals(0, events.size)
        assertEquals(1, tasks.size)
        tasks.removeFirst().run()
        assertEquals(1, events.size)
    }

    @Test
    fun aPausedMapDrawsNothing() {
        replay.signsChanged()
        draw()
        replay.signsChanged()
        replay.running = false
        assertEquals(emptyList<String>(), draw())
        replay.forget()
        replay.running = true
        now += 1_000
        replay.signsChanged()
        assertEquals(wholeKept, draw())
    }

    @Test
    fun aLostSurfaceFallsBackToAWholeFrame() {
        replay.signsChanged()
        draw()
        picture.begins = false
        replay.signsChanged()
        assertEquals(wholeKept, draw())
        picture.begins = true
        picture.shows = false
        replay.signsChanged()
        assertEquals(again + wholeKept, draw())
    }

    @Test
    fun aDeviceThatCannotKeepThePictureDrawsWholeFrames() {
        picture.takes = false
        replay.signsChanged()
        assertEquals(wholeKept, draw())
        repeat(3) {
            now += 1_000
            replay.signsChanged()
            assertEquals(whole, draw())
        }
    }

    @Test
    fun aLayerTheMapHasNotDrawnYetIsLeftOut() {
        val fresh = layer("fresh")
        replay.signsChanged()
        draw()
        replay.signs = fresh
        replay.signsChanged()
        assertEquals(emptyList<String>(), draw())
    }
}
