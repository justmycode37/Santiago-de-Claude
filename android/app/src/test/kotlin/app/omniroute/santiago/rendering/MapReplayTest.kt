package app.omniroute.santiago.rendering

import org.junit.Assert.assertEquals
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
    private var overlaid = false

    private val picture = object : StillPicture {
        var takes = true
        var begins = true
        var shows = true
        override fun take(): Boolean { log += "take"; return takes }
        override fun begin(): Boolean { log += "begin"; return begins }
        override fun show(): Boolean { log += "show"; return shows }
        override fun mapDrew() {}
        override fun contextCreated() {}
        override fun contextLost() {}
        override fun release() { log += "release" }
    }

    private fun layer(name: String) = MapLayerBridge(object : MapLayerRenderer {
        override fun contextCreated() {}
        override fun render(frame: MapLayerFrame) { log += "$name@${frame.zoom}" }
        override fun contextLost() {}
        override fun contextDestroyed() {}
    })

    private val vehicles = layer("vehicles")
    private val follow = layer("follow")
    private val glass = layer("glass")
    private val replay = MapReplay(picture, { now }) { it.run() }

    private fun MapLayerBridge.call(name: String, vararg args: Any) {
        val types = args.map { it.javaClass }.toTypedArray()
        MapLayerBridge::class.java.getDeclaredMethod(name, *types).also { it.isAccessible = true }.invoke(this, *args)
    }

    private val still = MapReplay::class.java.getDeclaredField("bridge").also { it.isAccessible = true }.get(replay) as MapLayerBridge

    /** MapLibre draws a whole frame at [zoom]. */
    private fun mapFrame(zoom: Double = 16.0) {
        mapAsked = false
        log += "map"
        val values = DoubleArray(MapLayerFrame.SIZE).also { it[4] = zoom }
        still.call("onRender", values)
        vehicles.call("onRender", values)
        follow.call("onRender", values)
        replay.beforeGlass()
        glass.call("onRender", values)
    }

    /** Runs what was asked for, as the render thread does: queued events first, then the map's frame. */
    private fun draw(): List<String> {
        log.clear()
        while (events.isNotEmpty()) events.removeFirst().run()
        if (mapAsked) mapFrame()
        return log.filter { it != "begin" && it != "show" }
    }

    @Before fun connect() {
        replay.markers = listOf(vehicles, follow)
        replay.glass = glass
        replay.repaintMap = { mapAsked = true }
        replay.queue = { events += it }
        replay.overlaid = { overlaid }
        replay.running = true
        mapFrame()
        now += 1_000
    }

    private val whole = listOf("map", "vehicles@16.0", "follow@16.0", "glass@16.0")
    private val wholeKept = listOf("map", "take", "vehicles@16.0", "follow@16.0", "glass@16.0")
    private val again = listOf("vehicles@16.0", "follow@16.0", "glass@16.0")

    @Test fun aStillMapIsDrawnOnceAndThenOnlyWhatMovesOnIt() {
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

    @Test fun manyRequestsBeforeAFrameDrawOneFrame() {
        replay.markersChanged()
        draw()
        repeat(4) { replay.markersChanged(); replay.glassChanged() }
        assertEquals(again, draw())
        assertEquals(emptyList<String>(), draw())
    }

    @Test fun anyFrameOfTheMapEndsThePicture() {
        replay.markersChanged()
        draw()
        // A tile has arrived.
        now += 33
        mapFrame()
        now += 1_000
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test fun aMapThatKeepsDrawingIsNotCopied() {
        repeat(6) {
            now += 16
            mapFrame()
            now += 16
            replay.markersChanged()
            assertEquals(whole, draw())
        }
        now += MapReplay.SETTLE_MS
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test fun aMovingCameraDrawsWholeFrames() {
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

    @Test fun aRequestTheCameraOvertakesStillGetsItsFrame() {
        replay.markersChanged()
        draw()
        replay.markersChanged()
        replay.moving = true
        assertEquals(whole, draw())
    }

    @Test fun pinsOverTheMarkersKeepTheirPlace() {
        replay.markersChanged()
        draw()
        overlaid = true
        replay.markersChanged()
        assertEquals(whole, draw())
        // Glass is above the pins, so for glass alone everything below it is one picture.
        now += 1_000
        replay.glassChanged()
        assertEquals(listOf("map", "vehicles@16.0", "follow@16.0", "take", "glass@16.0"), draw())
        replay.glassChanged()
        assertEquals(listOf("glass@16.0"), draw())
        // Back to a picture without the markers once the pins are gone.
        overlaid = false
        replay.markersChanged()
        assertEquals(wholeKept, draw())
    }

    @Test fun aPausedMapDrawsNothing() {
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

    @Test fun aLostSurfaceFallsBackToAWholeFrame() {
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

    @Test fun aDeviceThatCannotKeepThePictureDrawsWholeFrames() {
        picture.takes = false
        replay.markersChanged()
        assertEquals(wholeKept, draw())
        repeat(3) {
            now += 1_000
            replay.markersChanged()
            assertEquals(whole, draw())
        }
    }

    @Test fun aLayerTheMapHasNotDrawnYetIsLeftOut() {
        val fresh = layer("fresh")
        replay.markersChanged()
        draw()
        replay.glass = fresh
        replay.markersChanged()
        assertEquals(listOf("vehicles@16.0", "follow@16.0"), draw())
    }
}
