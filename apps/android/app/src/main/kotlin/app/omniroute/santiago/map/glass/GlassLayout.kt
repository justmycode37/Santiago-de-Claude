package app.omniroute.santiago.map.glass

import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassPlan
import app.omniroute.santiago.rendering.glass.GlassRegion
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.rendering.glass.unitOrHalf
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.max
import kotlin.math.min

/** A rectangle in root pixels of one window. */
internal data class GlassBounds(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width
        get() = right - left

    val height
        get() = bottom - top

    val usable
        get() = realBox(left, top, right, bottom)

    companion object {
        val NONE = GlassBounds(0f, 0f, 0f, 0f)
    }
}

/** A box of real numbers, at least a pixel wide and high. */
private fun realBox(left: Float, top: Float, right: Float, bottom: Float) =
    left.isFinite() &&
        top.isFinite() &&
        right.isFinite() &&
        bottom.isFinite() &&
        right - left >= 1f &&
        bottom - top >= 1f

/** A registered surface as the layout sees it (root pixels, radius in pixels). */
internal class GlassSpec(
    val id: Long,
    val kind: GlassKind,
    val bounds: GlassBounds,
    val radius: Float,
    val density: Float,
    val press: Float,
    val alpha: Float = 1f,
    val focusX: Float = 0.5f,
    val focusY: Float = 0.5f,
)

internal class PlacedGlass(val id: Long, val region: GlassRegion)

/**
 * At most this many surfaces get real glass at once; the rest keep their frosted fallback. The renderer's own budget,
 * so every placed surface can be drawn (which ones were is still only known from [GlassDrawLedger]).
 */
internal const val MAX_GLASS_REGIONS = GlassPlan.MAX_REGIONS
/** Rounding of layout positions: a surface flush with the map's edge still lies over it. */
private const val EDGE_SLACK = 1f
/** A surface that grew past this factor since GL drew it, in width or height, waits for GL again. */
private const val MAX_UNDRAWN_GROWTH = 2f

/**
 * Whether the map can draw glass under a surface with these edges: what is on [screen] of it lies over the [map], all
 * in the same root pixels. One off the screen, partly over something other than the map, degenerate or not finite stays
 * frosted. Off-screen parts of a surface are fine (nobody sees them). Allocates nothing.
 */
internal fun overMap(
    left: Float,
    top: Float,
    right: Float,
    bottom: Float,
    map: GlassBounds,
    screen: GlassBounds,
): Boolean {
    if (!map.usable || !realBox(left, top, right, bottom)) return false
    val view = if (screen.usable) screen else map
    val l = max(left, view.left)
    val t = max(top, view.top)
    val r = min(right, view.right)
    val b = min(bottom, view.bottom)
    return r - l >= 1f &&
        b - t >= 1f &&
        l >= map.left - EDGE_SLACK &&
        t >= map.top - EDGE_SLACK &&
        r <= map.right + EDGE_SLACK &&
        b <= map.bottom + EDGE_SLACK
}

/**
 * The surfaces the map can draw glass for ([overMap]), in physical pixels from the MapView's top-left corner. [map] is
 * the MapView and [screen] the window, both in the same root pixels as the specs.
 */
internal fun layoutGlass(specs: List<GlassSpec>, map: GlassBounds, screen: GlassBounds): List<PlacedGlass> {
    if (!map.usable || specs.isEmpty()) return emptyList()
    val placed = ArrayList<PlacedGlass>(min(specs.size, MAX_GLASS_REGIONS))
    for (spec in specs) {
        if (placed.size == MAX_GLASS_REGIONS) break
        val b = spec.bounds
        if (!spec.density.isFinite() || spec.density <= 0f) continue
        if (!overMap(b.left, b.top, b.right, b.bottom, map, screen)) continue
        val half = min(b.width, b.height) / 2f
        val radius = if (spec.radius.isFinite()) spec.radius.coerceIn(0f, half) else 0f
        placed +=
            PlacedGlass(
                spec.id,
                GlassRegion(
                    left = b.left - map.left,
                    top = b.top - map.top,
                    width = b.width,
                    height = b.height,
                    radius = radius,
                    density = spec.density,
                    kind = spec.kind,
                    alpha = unit(spec.alpha, 1f),
                    press = unit(spec.press, 0f),
                    focusX = unitOrHalf(spec.focusX),
                    focusY = unitOrHalf(spec.focusY),
                ),
            )
    }
    return placed
}

private fun unit(value: Float, otherwise: Float) = if (value.isNaN()) otherwise else value.coerceIn(0f, 1f)

/** What the renderer draws in a frame. Immutable, so the render thread can hold it while the main thread moves on. */
internal class GlassSnapshot
private constructor(
    val version: Long,
    val ids: LongArray,
    val regions: List<GlassRegion>,
    /** The look every region of this frame is drawn in. */
    val style: GlassStyle,
) {
    /** Whether [placed] in [look] draws the same picture. With nothing to draw the look changes nothing. */
    fun sameAs(placed: List<PlacedGlass>, look: GlassStyle = style): Boolean {
        if (placed.size != ids.size) return false
        for (i in placed.indices) if (placed[i].id != ids[i] || placed[i].region != regions[i]) return false
        return placed.isEmpty() || look == style
    }

    fun regionsOf(live: Set<Long>): List<GlassRegion> =
        if (live.isEmpty()) emptyList() else regions.filterIndexed { i, _ -> ids[i] in live }

    companion object {
        val EMPTY = GlassSnapshot(0L, LongArray(0), emptyList(), GlassStyle.LIVE)

        fun of(version: Long, placed: List<PlacedGlass>, style: GlassStyle = GlassStyle.LIVE): GlassSnapshot {
            if (placed.isEmpty()) return GlassSnapshot(version, LongArray(0), emptyList(), style)
            val regions = java.util.Collections.unmodifiableList(placed.map { it.region })
            return GlassSnapshot(version, LongArray(placed.size) { placed[it].id }, regions, style)
        }
    }
}

/**
 * What the renderer composited of [snapshot] in one frame: bit i of [mask] is snapshot.regions[i]. [epoch] is the
 * [GlassDrawLedger]'s epoch when the frame read its snapshot.
 */
internal class GlassDrawn(val snapshot: GlassSnapshot, val mask: Long, val epoch: Int) {
    fun drew(index: Int) = index < Long.SIZE_BITS && (mask ushr index) and 1L != 0L

    companion object {
        val NONE = GlassDrawn(GlassSnapshot.EMPTY, 0L, -1)
    }
}

/**
 * What GL really drew, handed from the render thread to the main thread. The render thread [record]s every frame's
 * drawn subset of the snapshot it read, after the composite; the main thread [invalidate]s on each transition that
 * voids earlier frames (style, tone, pause, resume, install, pacing) and asks which surfaces are [live], and the render
 * thread [forget]s what a lost context drew. Lock-free, and it allocates only when the drawn subset changes, never per
 * frame.
 */
internal class GlassDrawLedger {
    private val last = AtomicReference(GlassDrawn.NONE)

    /** Written by the main thread only. A frame that read an older epoch no longer counts. */
    @Volatile
    var epoch = 0
        private set

    /** Main thread: nothing drawn so far counts any more (it must be drawn again first). */
    fun invalidate() {
        epoch++
    }

    /** Render thread: the context that drew is gone, so is what it drew. The next frame is news again. */
    fun forget() {
        last.set(GlassDrawn.NONE)
    }

    /**
     * Render thread, after a frame that read [snapshot] while the ledger was at [epochAtRead] and composited [mask] of
     * it. True when that differs from the last record, so the main thread should look again.
     */
    fun record(snapshot: GlassSnapshot, mask: Long, epochAtRead: Int): Boolean {
        val previous = last.get()
        if (previous.snapshot === snapshot && previous.mask == mask && previous.epoch == epochAtRead) return false
        last.set(GlassDrawn(snapshot, mask, epochAtRead))
        return true
    }

    /**
     * Main thread: the version of the snapshot that the last swapped frame read, whatever it drew of it and in
     * whichever epoch (0: none since the context came). Later frames never read an older one.
     */
    val swapped: Long
        get() = last.get().snapshot.version

    /** Main thread: the surfaces of [current] that are glass on screen (see [liveGlassIds]). */
    fun live(current: GlassSnapshot, drawing: Boolean): Set<Long> {
        val drawn = last.get()
        return if (drawn.epoch != epoch) emptySet() else liveGlassIds(current, drawn, drawing)
    }

    /**
     * Main thread: whether the last frame drew surface [id], and what it drew still stands in for the surface as it is
     * now, by the rule of [live]. For one surface that changed before a snapshot of it exists; allocates nothing.
     */
    fun serves(id: Long, kind: GlassKind, width: Float, height: Float): Boolean {
        val drawn = last.get()
        if (drawn.epoch != epoch) return false
        val ids = drawn.snapshot.ids
        for (i in ids.indices) {
            if (ids[i] == id) return drawn.drew(i) && stillServes(drawn.snapshot.regions[i], kind, width, height)
        }
        return false
    }
}

/**
 * The surfaces that are glass on screen now: in the [current] snapshot, and composited in the last frame of a renderer
 * that is [drawing]. A surface the frame left out (over budget, off its viewport) or never saw (new, or back after an
 * empty frame) stays frosted until GL draws it; one that only moved or was retuned keeps its glass while the renderer
 * catches up a frame. A frame in the other tone, of another kind of surface, or of one less than half as wide or high
 * as it is now does not count.
 */
internal fun liveGlassIds(current: GlassSnapshot, drawn: GlassDrawn, drawing: Boolean): Set<Long> {
    if (!drawing || drawn.mask == 0L || current.ids.isEmpty()) return emptySet()
    // The ink over the surfaces changes with the tone, so glass of the other tone never stands in.
    if (drawn.snapshot.style.light != current.style.light) return emptySet()
    val ids = drawn.snapshot.ids
    var live: LinkedHashSet<Long>? = null
    for (at in current.ids.indices) {
        val id = current.ids[at]
        val now = current.regions[at]
        for (i in ids.indices) {
            if (
                ids[i] == id && drawn.drew(i) && stillServes(drawn.snapshot.regions[i], now.kind, now.width, now.height)
            ) {
                (live ?: LinkedHashSet<Long>().also { live = it }).add(id)
                break
            }
        }
    }
    return live ?: emptySet()
}

/** What GL [drawn] still stands in for the surface as it is now: the same optics, not outgrown. */
private fun stillServes(drawn: GlassRegion, kind: GlassKind, width: Float, height: Float) =
    drawn.kind == kind && width <= drawn.width * MAX_UNDRAWN_GROWTH && height <= drawn.height * MAX_UNDRAWN_GROWTH
