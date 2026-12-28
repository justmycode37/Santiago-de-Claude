package app.omniroute.santiago.terrain

import android.opengl.GLSurfaceView
import javax.microedition.khronos.egl.EGL10
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.egl.EGLDisplay
import kotlin.math.floor
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * How much detail the terrain viewer spends, by device. LOW and NORMAL keep the budgets the viewer always had; HIGH (a
 * large app heap and at least about 8 GB of RAM, e.g. a Galaxy S25 Ultra) adds sharper imagery for the screen's pixel
 * density, full-resolution elevation close up and a finer mesh. Memory pressure drops any tier to LOW.
 */
internal enum class TerrainTier(
    /** Imagery tiles drawn at most. */
    val tileBudget: Int,
    /** Mesh squares along a tile side. */
    val grid: Int,
    val imageryMaxZoom: Int,
    /** Textures and meshes each kept on the GPU (wanted ones, their parents and previews are never dropped). */
    val gpuTileCap: Int,
    val elevationCapacity: Int,
    val imageryCapacity: Int,
    /** Screen pixels a 256 px tile may cover before it is split, before the legacy limit ([splitPx]). */
    private val maxTilePx: Double,
    val uploadsPerFrame: Int,
    val meshesPerFrame: Int,
    val maxAnisotropy: Float,
    /** Coarse parents fetched first where a new area has nothing to show yet. */
    val previews: Int,
    val msaaSamples: Int,
    /** Imagery decoded with 8 bits a channel instead of RGB 565 (no banding in lakes and haze). */
    val trueColour: Boolean,
) {
    LOW(25, 16, 16, 30, 16, 10, Double.POSITIVE_INFINITY, 2, 3, 2f, 2, 0, false),
    NORMAL(49, 32, 18, 64, 40, 24, 576.0, 4, 6, 8f, 4, 4, false),
    HIGH(96, 64, 18, 144, 40, 48, 512.0, 6, 5, 16f, 4, 4, true);

    /**
     * The on-screen size (px) at which a tile is split into four. The legacy limit picks the same level as
     * [TerrainScale.imageryZoom] straight down (about one tile pixel a dp); higher tiers go towards one a pixel.
     */
    fun splitPx(density: Float): Double = min(LEGACY_TILE_DP * density.coerceAtLeast(0.5f), maxTilePx)

    /** Imagery zoom [ViewCoverage.lod] picks straight down at the target, for matching ground elevation queries. */
    fun targetImageryZoom(zoom: Double, density: Float): Int {
        val d = density.coerceAtLeast(0.5f)
        val z = floor(zoom + log2(WORLD_TILE_DP * d / splitPx(d))).toInt() + 1
        return max(TerrainScale.imageryZoom(zoom, imageryMaxZoom), z).coerceIn(2, imageryMaxZoom)
    }

    /**
     * Elevation samples a side kept from a 512 px Mapterhorn tile: HIGH keeps all of the finest level (swissALTI3D).
     */
    fun demSize(z: Int): Int =
        when (this) {
            LOW -> 128
            NORMAL -> 256
            HIGH -> if (z >= TerrainLayer.ELEVATION.maxZoom) 512 else 256
        }

    companion object {
        /** Tile size in dp at which [TerrainScale.imageryZoom] moves to the next level (2^(8 + 0.65)). */
        val LEGACY_TILE_DP = 2.0.pow(8.65)

        fun of(lowMemory: Boolean, memoryClassMb: Int, totalMemBytes: Long): TerrainTier =
            when {
                lowMemory -> LOW
                memoryClassMb >= 256 && totalMemBytes >= 7_000_000_000L -> HIGH
                else -> NORMAL
            }
    }
}

/**
 * One terrain draw: [mesh]'s geometry with [top] (null: plain land), faded in over [under] (null: plain land) if
 * [fadeIn].
 */
internal data class TileDraw(
    val mesh: TileXY,
    val top: TileKey?,
    val under: TileKey? = null,
    val fadeIn: Boolean = false,
)

/**
 * The printed map retains paths and place names out in the mountains. In town the dedicated 3D base avoids painting
 * black footprints underneath the surveyed roofs.
 */
internal fun nationalMapDefault(zoom: Double, trails: Boolean, buildings: Boolean): Boolean =
    trails || !buildings || zoom < 13.0

/** Colour each side of a tile fade independently, so switching layers never inverts an aerial photo. */
internal fun tileColorStyle(layer: TerrainLayer?): Float =
    when (layer) {
        TerrainLayer.PHOTO -> 0f
        TerrainLayer.RELIEF -> 2f
        else -> 1f
    }

internal data class TilePlan(val draws: List<TileDraw>, val holes: Int)

/** What is on the GPU, as the planner sees it. */
internal interface TileState {
    fun hasMesh(t: TileXY): Boolean

    /** A real picture (not the plain-land stand-in) of [t] in [layer]. */
    fun hasImage(layer: TerrainLayer, t: TileXY): Boolean
}

/**
 * Keeps the land whole while tiles load: a tile without its picture shows its nearest loaded parent's (cut to it), the
 * other layer's, or plain shaded land; a tile without geometry is covered by a loaded parent drawn whole, or by its
 * four children. Draws never overlap, so nothing flickers in the depth test.
 */
internal object TileFallback {
    /** Levels up looked at for a parent picture or mesh. */
    const val MAX_UP = 6
    const val FADE_MS = 220L

    val IDENTITY = floatArrayOf(1f, 1f, 0f, 0f)

    fun children(t: TileXY): List<TileXY> {
        if (t.z >= 22) return emptyList()
        val z = t.z + 1
        return listOf(
            TileXY(z, 2 * t.x, 2 * t.y),
            TileXY(z, 2 * t.x + 1, 2 * t.y),
            TileXY(z, 2 * t.x, 2 * t.y + 1),
            TileXY(z, 2 * t.x + 1, 2 * t.y + 1),
        )
    }

    fun ancestors(t: TileXY, levels: Int = MAX_UP): List<TileXY> =
        (1..levels).mapNotNull { up -> if (t.z - up >= 0) t.parent(t.z - up) else null }

    fun isAncestorOrSelf(a: TileXY, t: TileXY) = a.z <= t.z && t.parent(a.z) == a

    /** Scale (u, v) and offset (u, v) that take [child]'s 0..1 texture coordinates into [ancestor]'s picture. */
    fun uv(child: TileXY, ancestor: TileXY): FloatArray {
        require(isAncestorOrSelf(ancestor, child)) { "Not an ancestor" }
        if (child == ancestor) return IDENTITY
        val shift = child.z - ancestor.z
        val k = 1 shl shift
        val inv = 1f / k
        return floatArrayOf(
            inv,
            inv,
            (child.x - (ancestor.x shl shift)) * inv,
            (child.y - (ancestor.y shl shift)) * inv,
        )
    }

    /** 0 → 1 over [durationMs] since a picture arrived. */
    fun fade(elapsedMs: Long, durationMs: Long = FADE_MS): Float =
        if (durationMs <= 0) 1f else (elapsedMs.toFloat() / durationMs).coerceIn(0f, 1f)

    /** Hill-shade strength for a layer: satellite photos carry their own shadows, maps need moderate relief. */
    fun shade(layer: TerrainLayer): Float = if (layer == TerrainLayer.PHOTO) 0.25f else 0.6f

    /** Smoothly blends relief shading across a fade from [under] (or plain hill-shaded land if null) to [top]. */
    fun blendShade(top: TerrainLayer?, under: TerrainLayer?, fade: Float): Float {
        if (top == null) return 1f
        val to = shade(top)
        if (fade >= 1f) return to
        val from = if (under != null) shade(under) else 1f
        return from + (to - from) * fade.coerceIn(0f, 1f)
    }

    /** Keys to drop to stay within [cap], oldest first; entries touched in [activeFrame] are never dropped. */
    fun <K> evictOldest(lastUsed: Map<K, Long>, cap: Int, activeFrame: Long): List<K> {
        val excess = lastUsed.size - cap
        if (excess <= 0) return emptyList()
        return lastUsed.entries.filter { it.value < activeFrame }.sortedBy { it.value }.take(excess).map { it.key }
    }

    /** The best stand-in picture for [t]: a parent in [layer], the same tile in [other], then a parent in [other]. */
    fun standIn(t: TileXY, layer: TerrainLayer, other: TerrainLayer, state: TileState): TileKey? {
        val up = ancestors(t)
        up.firstOrNull { state.hasImage(layer, it) }
            ?.let {
                return TileKey(layer, it)
            }
        if (state.hasImage(other, t)) return TileKey(other, t)
        return up.firstOrNull { state.hasImage(other, it) }?.let { TileKey(other, it) }
    }

    private fun childrenReady(t: TileXY, layer: TerrainLayer, state: TileState): List<TileXY>? =
        children(t).takeIf { k -> k.isNotEmpty() && k.all { state.hasMesh(it) && state.hasImage(layer, it) } }

    private fun childrenMeshed(t: TileXY, state: TileState): List<TileXY>? =
        children(t).takeIf { k -> k.isNotEmpty() && k.all { state.hasMesh(it) } }

    private fun drawsFor(m: TileXY, layer: TerrainLayer, other: TerrainLayer, state: TileState): List<TileDraw> {
        val stand = standIn(m, layer, other, state)
        val kids = childrenReady(m, layer, state)
        if (state.hasImage(layer, m)) {
            // Replacing four finer children of this layer: swap directly instead of flashing a coarser parent or plain
            // land.
            if (kids != null) return listOf(TileDraw(m, TileKey(layer, m)))
            return listOf(TileDraw(m, TileKey(layer, m), stand, fadeIn = true))
        }
        if (kids != null) return kids.map { TileDraw(it, TileKey(layer, it)) }
        return listOf(TileDraw(m, stand))
    }

    /**
     * The draws for [wanted] (non-overlapping tiles, nearest first) in [layer]; [TilePlan.holes] have nothing at all to
     * show.
     */
    fun plan(wanted: List<TileXY>, layer: TerrainLayer, other: TerrainLayer, state: TileState): TilePlan {
        val covers = LinkedHashSet<TileXY>()
        for (w in wanted) {
            if (state.hasMesh(w) || childrenMeshed(w, state) != null) continue
            ancestors(w).firstOrNull { state.hasMesh(it) }?.let { covers += it }
        }
        val outer = covers.filter { c -> covers.none { o -> o != c && isAncestorOrSelf(o, c) } }
        val draws = ArrayList<TileDraw>()
        for (c in outer) draws += drawsFor(c, layer, other, state)
        var holes = 0
        for (w in wanted) {
            if (outer.any { isAncestorOrSelf(it, w) }) continue
            if (state.hasMesh(w)) draws += drawsFor(w, layer, other, state)
            else {
                val kids = childrenMeshed(w, state)
                if (kids != null) {
                    for (k in kids) {
                        if (state.hasImage(layer, k)) draws += TileDraw(k, TileKey(layer, k))
                        else draws += drawsFor(k, layer, other, state)
                    }
                } else holes++
            }
        }
        return TilePlan(draws, holes)
    }

    /**
     * Coarse parents (two levels up, at least level 2) to fetch first for wanted tiles that have neither a picture nor
     * a parent picture within three levels ([ready]: a picture or a definite "none" is on the GPU), nearest first.
     */
    fun previews(
        wanted: List<TileXY>,
        limit: Int,
        unavailable: (TileXY) -> Boolean = { false },
        ready: (TileXY) -> Boolean,
    ): List<TileXY> {
        if (limit <= 0) return emptyList()
        val out = LinkedHashSet<TileXY>()
        for (t in wanted) {
            if (out.size >= limit) break
            if (t.z <= 2 || ready(t)) continue
            // The usual two-level preview covers 16 children. If the tile is known
            // to be missing, keep the sharpest available parent as its final image.
            // A failed preview must not consume a slot on every subsequent frame.
            val missing = unavailable(t)
            if (!missing && ancestors(t, 3).any(ready)) continue
            val start = if (missing) t.z - 1 else maxOf(2, t.z - 2)
            for (z in start downTo maxOf(2, t.z - 3)) {
                val p = t.parent(z)
                if (ready(p)) break
                if (unavailable(p)) continue
                out += p
                break
            }
        }
        return out.toList()
    }
}

/** What matters of an EGL config when choosing one. */
internal data class EglTraits(
    val red: Int,
    val green: Int,
    val blue: Int,
    val alpha: Int,
    val depth: Int,
    val samples: Int,
)

internal object EglPick {
    /**
     * The config closest to [samples]× multisampling with 8-bit colour, no alpha (the view is opaque) and the most
     * depth (24 bits keep far ridges from fighting with each other); null if none has RGB 888 and a depth buffer.
     */
    fun best(candidates: List<EglTraits>, samples: Int): Int? {
        var bestIndex: Int? = null
        var bestScore = Int.MAX_VALUE
        candidates.forEachIndexed { i, c ->
            if (c.red != 8 || c.green != 8 || c.blue != 8 || c.depth < 16) return@forEachIndexed
            val score =
                kotlin.math.abs(c.samples - samples) * 100 +
                    (if (c.depth >= 24) 0 else 10) +
                    (if (c.alpha != 0) 5 else 0)
            if (score < bestScore) {
                bestScore = score
                bestIndex = i
            }
        }
        return bestIndex
    }
}

/**
 * An EGL config with [samples]× multisampling (smooth ridge lines and building edges) and a 24-bit depth buffer when
 * the device offers them, else what GLSurfaceView would have picked (RGB 888, 16-bit depth). Pass to
 * GLSurfaceView.setEGLConfigChooser before setRenderer, with [TerrainScene.msaaSamples].
 */
internal class TerrainEglConfigChooser(private val samples: Int) : GLSurfaceView.EGLConfigChooser {
    override fun chooseConfig(egl: EGL10, display: EGLDisplay): EGLConfig {
        val wanted =
            when {
                samples > 2 -> listOf(samples, 2, 0)
                samples > 1 -> listOf(samples, 0)
                else -> listOf(0)
            }
        for (target in wanted) {
            val s = spec(target)
            val count = IntArray(1)
            if (!egl.eglChooseConfig(display, s, null, 0, count) || count[0] <= 0) continue
            val configs = arrayOfNulls<EGLConfig>(count[0])
            if (!egl.eglChooseConfig(display, s, configs, count[0], count)) continue
            val found = configs.take(count[0]).filterNotNull()
            val traits = found.map { c ->
                EglTraits(
                    attr(egl, display, c, EGL10.EGL_RED_SIZE),
                    attr(egl, display, c, EGL10.EGL_GREEN_SIZE),
                    attr(egl, display, c, EGL10.EGL_BLUE_SIZE),
                    attr(egl, display, c, EGL10.EGL_ALPHA_SIZE),
                    attr(egl, display, c, EGL10.EGL_DEPTH_SIZE),
                    attr(egl, display, c, EGL10.EGL_SAMPLES),
                )
            }
            EglPick.best(traits, target)?.let {
                return found[it]
            }
        }
        throw IllegalArgumentException("No OpenGL ES 2 configuration with a depth buffer")
    }

    private fun spec(samples: Int): IntArray {
        val base =
            intArrayOf(
                EGL10.EGL_RED_SIZE,
                8,
                EGL10.EGL_GREEN_SIZE,
                8,
                EGL10.EGL_BLUE_SIZE,
                8,
                EGL10.EGL_DEPTH_SIZE,
                16,
                EGL_RENDERABLE_TYPE,
                EGL_OPENGL_ES2_BIT,
            )
        val multi =
            if (samples > 1) intArrayOf(EGL10.EGL_SAMPLE_BUFFERS, 1, EGL10.EGL_SAMPLES, samples) else IntArray(0)
        return base + multi + intArrayOf(EGL10.EGL_NONE)
    }

    private fun attr(egl: EGL10, display: EGLDisplay, config: EGLConfig, name: Int): Int {
        val v = IntArray(1)
        return if (egl.eglGetConfigAttrib(display, config, name, v)) v[0] else 0
    }

    private companion object {
        const val EGL_RENDERABLE_TYPE = 0x3040
        const val EGL_OPENGL_ES2_BIT = 4
    }
}
