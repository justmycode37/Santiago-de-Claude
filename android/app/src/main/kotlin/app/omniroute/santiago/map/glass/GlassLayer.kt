package app.omniroute.santiago.map.glass

import android.graphics.Path
import android.os.Handler
import android.os.Looper
import android.util.Log
import app.omniroute.santiago.rendering.MapLayerBridge
import app.omniroute.santiago.rendering.glass.GlassRegion
import app.omniroute.santiago.rendering.glass.GlassRenderer
import app.omniroute.santiago.ui.glass.GlassRegistry
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.Style
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

private const val TAG = "GlassLayer"

/** The style layer of the glass: the last one, over every overlay and custom layer. */
internal const val GLASS_LAYER = "santiago-liquid-glass"

/**
 * The liquid glass of one MapSurface: hands the renderer an immutable snapshot of the surfaces over the map and tells
 * the UI which of them are glass on screen. Everything but [readRegions] runs on the main thread.
 *
 * Nothing exists while glass is off ([bind] with null): no renderer, no layer, no listener, no repaint. A surface is
 * live only while the layer is in the loaded style, the map is resumed, the renderer says it draws, and its last frame
 * composited that surface ([GlassDrawLedger]). Style reloads, pauses, context loss and a renderer failure all turn
 * every surface frosted first; a failed renderer is removed with its GL objects and not tried again on this map.
 */
internal class GlassLayer : GlassRegistry.Listener {
    private val main = Handler(Looper.getMainLooper())
    private var link: MapGlass? = null
    private var style: Style? = null
    private var inStyle = false
    private var running = false
    private var supported = true
    private var released = false
    @Volatile private var installed: Installed? = null

    private val published = AtomicReference(GlassSnapshot.EMPTY)
    private val ledger = GlassDrawLedger()
    private val drawnPosted = AtomicBoolean(false)
    private var version = 0L
    private var flushPending = false
    private val flushNow = Runnable { flush() }
    private val drawnChanged = Runnable {
        drawnPosted.set(false)
        refreshLive()
    }

    var map: MapLibreMap? = null

    /** The glass on screen now, in MapView pixels (empty while nothing is live). */
    var liveRegions: List<GlassRegion> = emptyList()
        private set
    private var clip: Path? = null
    /** [liveRegions] changed: overlays drawn over the map must keep clear of the glass. */
    var onLiveRegionsChanged: () -> Unit = {}

    private inner class Installed {
        @Volatile var drawing = false
        /** Render thread only: the snapshot and ledger epoch the current frame read. */
        var reading = GlassSnapshot.EMPTY
        var readingEpoch = -1
        val renderer = GlassRenderer(
            regions = { readRegions(this) },
            onLive = { on -> main.post { rendererLive(this, on) } },
            onDrawn = { mask -> frameDrawn(this, mask) },
            onFailure = { main.post { failed(this) } },
        )
        val bridge = MapLayerBridge(renderer) { main.post { failed(this) } }
    }

    /** Render thread: the regions of this frame. Nothing counts as drawn until the renderer says what it drew. */
    private fun readRegions(owner: Installed): List<GlassRegion> {
        owner.readingEpoch = ledger.epoch
        val snapshot = if (installed === owner) published.get() else GlassSnapshot.EMPTY
        owner.reading = snapshot
        return snapshot.regions
    }

    /** Render thread, after the frame: what it composited. The main thread hears of changes only, coalesced. */
    private fun frameDrawn(owner: Installed, mask: Long) {
        if (installed !== owner) return
        if (ledger.record(owner.reading, mask, owner.readingEpoch) && drawnPosted.compareAndSet(false, true)) {
            main.post(drawnChanged)
        }
    }

    /** The map's glass link from this frame on (null: liquid glass is off or not allowed). */
    fun bind(next: MapGlass?) {
        if (released || next === link) return
        link?.registry?.detach(this)
        link = next
        if (next == null) {
            uninstall()
            return
        }
        install()
        next.registry.attach(this)
    }

    /** A style was loaded (null: it is being replaced and takes the layer with it). */
    fun styleLoaded(loaded: Style?) {
        if (released) return
        style = loaded
        inStyle = false
        ledger.invalidate()
        refreshLive()
        if (loaded != null) addToStyle()
    }

    fun resume() {
        if (released || running) return
        running = true
        ledger.invalidate()
        flush()
        if (inStyle) map?.triggerRepaint()
    }

    /** The map stops drawing (app left, panel over it): the UI shows its fallback until GL draws again. */
    fun pause() {
        if (!running) return
        running = false
        ledger.invalidate()
        refreshLive()
    }

    /**
     * Memory is short: the renderer frees its offscreen targets at the next frame without glass (never under glass on
     * screen), and such a frame is asked for when no surface wants glass now.
     */
    fun trimMemory() {
        if (released) return
        val owner = installed ?: return
        owner.renderer.trim()
        if (inStyle && running && published.get().ids.isEmpty()) map?.triggerRepaint()
    }

    fun release() {
        if (released) return
        link?.registry?.detach(this)
        link = null
        installed = null
        released = true
        running = false
        style = null
        inStyle = false
        map = null
        main.removeCallbacks(flushNow)
        main.removeCallbacks(drawnChanged)
        published.set(GlassSnapshot.EMPTY)
        ledger.invalidate()
        setLive(emptySet())
    }

    /** For clipping overlay Views drawn over the map, or null while no glass is live. */
    fun overlayClip(): Path? {
        val regions = liveRegions
        if (regions.isEmpty()) return null
        return clip ?: Path().also { path ->
            for (r in regions) {
                path.addRoundRect(r.left, r.top, r.left + r.width, r.top + r.height, r.radius, r.radius, Path.Direction.CW)
            }
            clip = path
        }
    }

    override fun glassChanged(urgent: Boolean) {
        if (released) return
        if (urgent) {
            flush()
        } else if (!flushPending) {
            // Many surfaces move in one layout pass: one snapshot and one repaint for all of them.
            flushPending = true
            main.post(flushNow)
        }
    }

    private fun flush() {
        main.removeCallbacks(flushNow)
        flushPending = false
        if (released) return
        val glass = link
        val placed = if (glass == null || installed == null) emptyList()
            else layoutGlass(glass.specs(), glass.bounds, glass.screen)
        if (!published.get().sameAs(placed)) {
            published.set(GlassSnapshot.of(++version, placed))
            if (inStyle && running) map?.triggerRepaint()
        }
        refreshLive()
    }

    private fun install() {
        if (!supported || installed != null) return
        installed = Installed()
        ledger.invalidate()
        addToStyle()
    }

    private fun addToStyle() {
        val loaded = style ?: return
        val owner = installed ?: return
        if (inStyle) return
        try {
            if (loaded.getLayer(GLASS_LAYER) == null) {
                val layer = owner.bridge.layer(GLASS_LAYER)
                if (layer == null) {
                    unsupported()
                    return
                }
                loaded.addLayer(layer)
            }
            inStyle = true
            if (running) map?.triggerRepaint()
        } catch (e: RuntimeException) {
            Log.w(TAG, "The glass layer could not be added", e)
            unsupported()
        }
    }

    /** Glass was switched off: the layer leaves the style, so MapLibre frees the renderer's GL objects. */
    private fun uninstall() {
        val loaded = style
        if (inStyle && loaded != null) {
            try {
                loaded.removeLayer(GLASS_LAYER)
            } catch (e: RuntimeException) {
                Log.w(TAG, "The glass layer could not be removed", e)
            }
        }
        inStyle = false
        installed = null
        main.removeCallbacks(flushNow)
        flushPending = false
        published.set(GlassSnapshot.EMPTY)
        ledger.invalidate()
        refreshLive()
    }

    private fun rendererLive(owner: Installed, on: Boolean) {
        if (released || installed !== owner) return
        owner.drawing = on
        refreshLive()
    }

    private fun failed(owner: Installed) {
        if (released || installed !== owner) return
        Log.w(TAG, "Glass renderer failed; surfaces stay frosted")
        unsupported()
    }

    private fun unsupported() {
        supported = false
        uninstall()
    }

    private fun refreshLive() {
        if (released) return
        val owner = installed
        val drawing = owner != null && owner.drawing && inStyle && running && link != null && map != null
        setLive(ledger.live(published.get(), drawing))
    }

    private fun setLive(ids: Set<Long>) {
        link?.registry?.showLive(ids)
        val regions = published.get().regionsOf(ids)
        if (regions != liveRegions) {
            liveRegions = regions
            clip = null
            onLiveRegionsChanged()
        }
    }
}
