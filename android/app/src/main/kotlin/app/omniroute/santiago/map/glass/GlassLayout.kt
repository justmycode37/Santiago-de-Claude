package app.omniroute.santiago.map.glass

import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassPlan
import app.omniroute.santiago.rendering.glass.GlassRegion
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.max
import kotlin.math.min

/** A rectangle in root pixels of one window. */
internal data class GlassBounds(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width get() = right - left
    val height get() = bottom - top
    val usable get() = left.isFinite() && top.isFinite() && right.isFinite() && bottom.isFinite() &&
        width >= 1f && height >= 1f

    companion object {
        val NONE = GlassBounds(0f, 0f, 0f, 0f)
    }
}

/** A registered surface as the layout sees it (root pixels, radius in pixels). */
internal class GlassSpec(
    val id: Long,
    val kind: GlassKind,
    val bounds: GlassBounds,
    val radius: Float,
    val density: Float,
    val press: Float,
    val alpha: Float = 1f,
)

internal class PlacedGlass(val id: Long, val region: GlassRegion)

/**
 * At most this many surfaces get real glass at once; the rest keep their frosted fallback. The renderer's own budget,
 * so every placed surface can be drawn (which ones were is still only known from [GlassDrawLedger]).
 */
internal const val MAX_GLASS_REGIONS = GlassPlan.MAX_REGIONS
/** Rounding of layout positions: a surface flush with the map's edge still lies over it. */
private const val EDGE_SLACK = 1f

/**
 * The surfaces the map can draw glass for, in physical pixels from the MapView's top-left corner. [map] is the
 * MapView and [screen] the window, both in the same root pixels as the specs. A surface gets glass only where what
 * is on screen of it lies over the map: one off the screen, partly over something other than the map, degenerate
 * or not finite stays frosted. Off-screen parts of a surface are fine (nobody sees them).
 */
internal fun layoutGlass(specs: List<GlassSpec>, map: GlassBounds, screen: GlassBounds): List<PlacedGlass> {
    if (!map.usable || specs.isEmpty()) return emptyList()
    val view = if (screen.usable) screen else map
    val placed = ArrayList<PlacedGlass>(min(specs.size, MAX_GLASS_REGIONS))
    for (spec in specs) {
        if (placed.size == MAX_GLASS_REGIONS) break
        val b = spec.bounds
        if (!b.usable || !spec.density.isFinite() || spec.density <= 0f) continue
        val left = max(b.left, view.left)
        val top = max(b.top, view.top)
        val right = min(b.right, view.right)
        val bottom = min(b.bottom, view.bottom)
        if (right - left < 1f || bottom - top < 1f) continue
        if (left < map.left - EDGE_SLACK || top < map.top - EDGE_SLACK ||
            right > map.right + EDGE_SLACK || bottom > map.bottom + EDGE_SLACK) continue
        val half = min(b.width, b.height) / 2f
        val radius = if (spec.radius.isFinite()) spec.radius.coerceIn(0f, half) else 0f
        placed += PlacedGlass(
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
            ),
        )
    }
    return placed
}

private fun unit(value: Float, otherwise: Float) = if (value.isNaN()) otherwise else value.coerceIn(0f, 1f)

/** What the renderer draws in a frame. Immutable, so the render thread can hold it while the main thread moves on. */
internal class GlassSnapshot private constructor(
    val version: Long,
    val ids: LongArray,
    val regions: List<GlassRegion>,
) {
    fun sameAs(placed: List<PlacedGlass>): Boolean {
        if (placed.size != ids.size) return false
        for (i in placed.indices) if (placed[i].id != ids[i] || placed[i].region != regions[i]) return false
        return true
    }

    fun regionsOf(live: Set<Long>): List<GlassRegion> =
        if (live.isEmpty()) emptyList() else regions.filterIndexed { i, _ -> ids[i] in live }

    companion object {
        val EMPTY = GlassSnapshot(0L, LongArray(0), emptyList())

        fun of(version: Long, placed: List<PlacedGlass>): GlassSnapshot {
            if (placed.isEmpty()) return GlassSnapshot(version, LongArray(0), emptyList())
            val regions = java.util.Collections.unmodifiableList(placed.map { it.region })
            return GlassSnapshot(version, LongArray(placed.size) { placed[it].id }, regions)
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
 * voids earlier frames (style, pause, resume, install) and asks which surfaces are [live]. Lock-free, and it allocates
 * only when the drawn subset changes, never per frame.
 */
internal class GlassDrawLedger {
    private val last = AtomicReference(GlassDrawn.NONE)

    /** Written by the main thread only. A frame that read an older epoch no longer counts. */
    @Volatile var epoch = 0
        private set

    /** Main thread: nothing drawn so far counts any more (it must be drawn again first). */
    fun invalidate() {
        epoch++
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

    /** Main thread: the surfaces of [current] that are glass on screen (see [liveGlassIds]). */
    fun live(current: GlassSnapshot, drawing: Boolean): Set<Long> {
        val drawn = last.get()
        return if (drawn.epoch != epoch) emptySet() else liveGlassIds(current, drawn, drawing)
    }
}

/**
 * The surfaces that are glass on screen now: in the [current] snapshot, and composited in the last frame of a
 * renderer that is [drawing]. A surface the frame left out (over budget, off its viewport) or never saw (new, or back
 * after an empty frame) stays frosted until GL draws it; one that only moved keeps its glass while the renderer
 * catches up a frame.
 */
internal fun liveGlassIds(current: GlassSnapshot, drawn: GlassDrawn, drawing: Boolean): Set<Long> {
    if (!drawing || drawn.mask == 0L || current.ids.isEmpty()) return emptySet()
    val ids = drawn.snapshot.ids
    var live: LinkedHashSet<Long>? = null
    for (id in current.ids) {
        for (i in ids.indices) {
            if (ids[i] == id && drawn.drew(i)) {
                (live ?: LinkedHashSet<Long>().also { live = it }).add(id)
                break
            }
        }
    }
    return live ?: emptySet()
}
