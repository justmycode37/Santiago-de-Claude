package app.omniroute.santiago.rendering.glass

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * One frame of glass laid out on the CPU: which regions draw, which pixels of MapLibre's framebuffer each needs, the
 * passes' rectangles and every uniform. Pure and allocation-free per frame (materials are made again only when the
 * style changes), so the whole layout is tested on the JVM.
 *
 * Rectangles are ints x0, y0, x1, y1 (end exclusive) in GL pixels relative to MapLibre's viewport (y up).
 * - capture: framebuffer pixels copied into the capture texture, whose texel 0 is the pixel ([originX], [originY]).
 * - down: the pre-downsampled ("small") texels the horizontal pass reads, the lane's [lanePre] × [lanePre] boxes of the
 *   capture (pre 1: there is no small texture, the pass reads the capture and down is capture).
 * - rows: the horizontal pass's output in its lane's tmp texture (x downsampled by the lane's step, y by its pre).
 * - frost: the vertical pass's output in the lane's frosted texture (both downsampled by the step). A lane is one blur
 *   (BAR and PILL share lane 0, CARD uses lane 1); its textures are viewport-aligned, so regions of one lane that
 *   overlap write the same values and never disagree. Regions of one lane whose frosted rectangles overlap are blurred
 *   once as their bounding rectangle when that costs no more than blurring both ([blurs]).
 */
internal class GlassPlan {
    var count = 0
        private set

    var viewportX = 0
        private set

    var viewportY = 0
        private set

    var viewportWidth = 0
        private set

    var viewportHeight = 0
        private set

    val lane = IntArray(MAX_REGIONS)
    /** For each planned region, its index in the list handed to [plan] (left-out regions have none). */
    val source = IntArray(MAX_REGIONS)
    /** The first region of the blur a region shares (itself when it blurs alone). */
    val group = IntArray(MAX_REGIONS)
    /** The region draws its lane's passes (pre-downsample, horizontal, vertical) for its whole group. */
    val blurs = BooleanArray(MAX_REGIONS)
    val laneUsed = BooleanArray(LANES)
    val laneFrosted = BooleanArray(LANES)
    val laneStep = IntArray(LANES)
    /** The lane's pre-downsample factor (1: none, else 2 or 4); [laneStep] is a multiple of it. */
    val lanePre = IntArray(LANES) { 1 }
    /** The lane's passes sample on texel boundaries (an even source step): taps without a centre tap. */
    val laneHalf = BooleanArray(LANES)
    val lanePairs = IntArray(LANES)
    val laneCenter = FloatArray(LANES)
    /** The lane's kernel sigma, in pre-downsampled px. */
    val laneSigma = FloatArray(LANES)
    val laneRadius = IntArray(LANES)
    /** Pairs (offset px, weight) per lane, [GlassBlur.MAX_PAIRS] pairs a lane. */
    val taps = FloatArray(LANES * GlassBlur.MAX_PAIRS * 2)
    /** Incremented for a lane whenever its [taps] or [laneCenter] values change. */
    val laneTapVersion = IntArray(LANES)
    private val tapSigma = FloatArray(LANES) { -1f }
    private val tapRadius = IntArray(LANES) { -1 }
    private val tapHalf = BooleanArray(LANES)

    val capture = IntArray(MAX_REGIONS * 4)
    /** Merged framebuffer copy rectangles (x0, y0, x1, y1 end-exclusive, GL viewport px) for capture. */
    var blitCount = 0
        private set

    val blits = IntArray(MAX_REGIONS * 4)
    val down = IntArray(MAX_REGIONS * 4)
    val rows = IntArray(MAX_REGIONS * 4)
    val frost = IntArray(MAX_REGIONS * 4)
    /** The pre-downsample pass of each blurring region: its quad in the small texture (clip space)... */
    val preQuad = FloatArray(MAX_REGIONS * 4)
    /** ...and the capture texels it may read, min x, min y, max x, max y (inclusive). */
    val preBox = IntArray(MAX_REGIONS * 4)

    /** Capture texel (0, 0) is this viewport pixel; the texture must be at least [areaWidth] × [areaHeight]. */
    var originX = 0
        private set

    var originY = 0
        private set

    var areaWidth = 0
        private set

    var areaHeight = 0
        private set

    /** [GlassShaders.COMPOSITE_VECTORS] for each region, vec4 after vec4. */
    val composite = FloatArray(MAX_REGIONS * COMPOSITE * 4)
    /** Tight surface quad (+1 px AA margin, clip space x0, y0, x1, y1) per region for the surface pass. */
    val surfaceQuad = FloatArray(MAX_REGIONS * 4)
    /** Inscribed opaque inner box (clip space x0, y0, x1, y1) skipped by the hollow shadow ring. */
    val shadowInner = FloatArray(MAX_REGIONS * 4)
    /** True when region k has a visible drop/contact shadow outside its surface. */
    val hasShadow = BooleanArray(MAX_REGIONS)
    /** [GlassShaders.BLUR_VECTORS] for the horizontal then the vertical pass of each region. */
    val passes = FloatArray(MAX_REGIONS * 2 * BLUR * 4)

    private var style: GlassStyle? = null
    private var bar = GlassMaterial.DARK_BAR
    private var sheet = GlassMaterial.DARK_SHEET

    /** Cached input signature for [plan]: identical frames skip all geometry, shadow-reach, and uniform math. */
    private var hasPlan = false
    private var lastVpX = 0
    private var lastVpY = 0
    private var lastVpW = 0
    private var lastVpH = 0
    private var lastStyle: GlassStyle? = null
    private var lastMsaa = false
    private val lastRegions = ArrayList<GlassRegion>(MAX_REGIONS)
    /** Incremented whenever [plan] recomputes (invalidates [bind] cache; inspected by tests). */
    var planGeneration = 0
        private set

    private var boundGen = -1
    private var boundCapW = -1
    private var boundCapH = -1
    private var boundOx = 0
    private var boundOy = 0

    /** Cached shadow-tail reach (side, up, below) per lane, keyed by `(dp, fade)` and reset when [style] changes. */
    private val shadowDp = FloatArray(LANES) { -1f }
    private val shadowFade = FloatArray(LANES) { -1f }
    private val shadowSide = FloatArray(LANES)
    private val shadowUp = FloatArray(LANES)
    private val shadowBelow = FloatArray(LANES)

    fun smallWidth(l: Int) = ceilDiv(viewportWidth, lanePre[l])

    fun smallHeight(l: Int) = ceilDiv(viewportHeight, lanePre[l])

    fun tmpWidth(l: Int) = ceilDiv(viewportWidth, laneStep[l])

    fun tmpHeight(l: Int) = smallHeight(l)

    fun frostWidth(l: Int) = ceilDiv(viewportWidth, laneStep[l])

    fun frostHeight(l: Int) = ceilDiv(viewportHeight, laneStep[l])

    fun material(kind: GlassKind): GlassMaterial = if (kind == GlassKind.CARD) sheet else bar

    /**
     * Lays out [regions] (drawn in list order, later ones on top) for MapLibre's viewport. [msaa]: the framebuffer is
     * multisampled, so every copy must keep its rectangle (the capture texture then starts at the framebuffer's
     * origin). At most [MAX_REGIONS] regions; empty, invisible and off-screen ones are left out ([plannedMask] says
     * which were kept).
     */
    fun plan(regions: List<GlassRegion>, vpX: Int, vpY: Int, vpW: Int, vpH: Int, style: GlassStyle, msaa: Boolean) {
        if (sameInput(regions, vpX, vpY, vpW, vpH, style, msaa)) return
        planGeneration++
        boundGen = -1
        count = 0
        blitCount = 0
        viewportX = vpX
        viewportY = vpY
        viewportWidth = vpW
        viewportHeight = vpH
        for (l in 0 until LANES) laneUsed[l] = false
        areaWidth = 0
        areaHeight = 0
        if (vpW <= 0 || vpH <= 0) {
            hasPlan = false
            lastRegions.clear()
            return
        }
        recordInput(regions, vpX, vpY, vpW, vpH, style, msaa)
        if (style != this.style) {
            this.style = style
            bar = GlassMaterial.of(GlassKind.BAR, style)
            sheet = GlassMaterial.of(GlassKind.CARD, style)
            for (l in 0 until LANES) {
                shadowDp[l] = -1f
                shadowFade[l] = -1f
            }
        }
        var ax0 = Int.MAX_VALUE
        var ay0 = Int.MAX_VALUE
        var ax1 = Int.MIN_VALUE
        var ay1 = Int.MIN_VALUE
        for (i in 0 until regions.size) {
            if (count == MAX_REGIONS) break
            val g = regions[i]
            if (!accept(g, vpW, vpH)) continue
            val m = material(g.kind)
            val dp = if (g.density > 0f && g.density.isFinite()) g.density else 1f
            val l = if (g.kind == GlassKind.CARD) 1 else 0
            if (!laneUsed[l]) openLane(l, m.blur * dp)
            val step = laneStep[l]
            val mirrorReach = mirrorReach(g.height, dp, m.mirrorStrength)

            // What the composite reads: the region, the local average reach, and the bounded mirror-rim surround
            // (bends point inwards). Half a step + 1 px keeps the reach inside the clamped readable box.
            val adaptMargin = 0.6f * m.adapt * dp + 2f * step + 2f
            val mirrorMargin = if (mirrorReach > 0f) mirrorReach + 0.5f * step + 1f else 0f
            val margin = max(adaptMargin, mirrorMargin)
            val bx0 = floor(g.left - margin).toInt().coerceIn(0, vpW)
            val bx1 = ceil(g.left + g.width + margin).toInt().coerceIn(0, vpW)
            val by0 = floor(vpH - (g.top + g.height) - margin).toInt().coerceIn(0, vpH)
            val by1 = ceil(vpH - g.top + margin).toInt().coerceIn(0, vpH)
            if (bx1 <= bx0 || by1 <= by0) continue
            val k = count
            val c = k * 4
            if (laneFrosted[l]) {
                set(
                    frost,
                    c,
                    bx0 / step,
                    by0 / step,
                    min(ceilDiv(bx1, step), frostWidth(l)),
                    min(ceilDiv(by1, step), frostHeight(l)),
                )
            } else {
                set(frost, c, 0, 0, 0, 0)
                set(rows, c, 0, 0, 0, 0)
                set(down, c, 0, 0, 0, 0)
                set(capture, c, bx0, by0, bx1, by1)
            }
            lane[k] = l
            source[k] = i
            group[k] = k
            fillComposite(k, l, g, m, dp, vpW, vpH, laneFrosted[l], mirrorReach)
            count++
        }
        if (count == 0) return
        merge()
        for (k in 0 until count) {
            val c = k * 4
            val l = lane[k]
            blurs[k] = laneFrosted[l] && group[k] == k
            if (laneFrosted[l]) {
                val gc = group[k] * 4
                if (gc != c) for (j in 0 until 4) frost[c + j] = frost[gc + j]
                expand(c, l, vpW, vpH)
            }
            ax0 = min(ax0, capture[c])
            ay0 = min(ay0, capture[c + 1])
            ax1 = max(ax1, capture[c + 2])
            ay1 = max(ay1, capture[c + 3])
        }
        mergeBlits()
        originX = if (msaa) -vpX else ax0
        originY = if (msaa) -vpY else ay0
        areaWidth = ax1 - originX
        areaHeight = ay1 - originY
    }

    private fun sameInput(
        regions: List<GlassRegion>,
        vpX: Int,
        vpY: Int,
        vpW: Int,
        vpH: Int,
        style: GlassStyle,
        msaa: Boolean,
    ): Boolean {
        if (!hasPlan) return false
        if (vpX != lastVpX || vpY != lastVpY || vpW != lastVpW || vpH != lastVpH || msaa != lastMsaa) return false
        if (style !== lastStyle && style != lastStyle) return false
        val n = regions.size
        if (n != lastRegions.size) return false
        for (i in 0 until n) {
            val a = lastRegions[i]
            val b = regions[i]
            if (a !== b && a != b) return false
        }
        return true
    }

    private fun recordInput(
        regions: List<GlassRegion>,
        vpX: Int,
        vpY: Int,
        vpW: Int,
        vpH: Int,
        style: GlassStyle,
        msaa: Boolean,
    ) {
        hasPlan = true
        lastVpX = vpX
        lastVpY = vpY
        lastVpW = vpW
        lastVpH = vpH
        lastStyle = style
        lastMsaa = msaa
        lastRegions.clear()
        for (i in 0 until regions.size) lastRegions.add(regions[i])
    }

    /**
     * The regions of the last [plan] as a bit set over the list handed to it: bit i is set when regions[i] is drawn.
     * Indices from 64 on are drawn but never reported (their surfaces keep their fallback).
     */
    fun plannedMask(): Long {
        var mask = 0L
        for (k in 0 until count) {
            val i = source[k]
            if (i < Long.SIZE_BITS) mask = mask or (1L shl i)
        }
        return mask
    }

    private fun accept(g: GlassRegion, vpW: Int, vpH: Int): Boolean {
        if (!(g.width >= 1f && g.height >= 1f && g.alpha > 0.004f)) return false
        if (!(g.left.isFinite() && g.top.isFinite() && g.width.isFinite() && g.height.isFinite())) return false
        return g.left < vpW && g.top < vpH && g.left + g.width > 0f && g.top + g.height > 0f
    }

    private fun openLane(l: Int, sigma: Float) {
        laneUsed[l] = true
        val frosted = GlassBlur.enabled(sigma)
        laneFrosted[l] = frosted
        if (!frosted) {
            laneStep[l] = 1
            lanePre[l] = 1
            laneHalf[l] = false
            laneSigma[l] = 0f
            laneRadius[l] = 0
            lanePairs[l] = 0
            laneCenter[l] = 1f
            tapSigma[l] = -1f // the taps are written again when the lane frosts again
            return
        }
        val pre = GlassBlur.pre(sigma)
        val step = GlassBlur.laneStep(sigma, pre)
        val kernel = GlassBlur.kernelSigma(sigma, pre, step)
        val radius = GlassBlur.radius(kernel)
        val half = GlassBlur.halfPhase(step, pre)
        laneStep[l] = step
        lanePre[l] = pre
        laneHalf[l] = half
        laneSigma[l] = kernel
        laneRadius[l] = radius
        lanePairs[l] = GlassBlur.pairs(radius)
        if (tapSigma[l] != kernel || tapRadius[l] != radius || tapHalf[l] != half) {
            tapSigma[l] = kernel
            tapRadius[l] = radius
            tapHalf[l] = half
            laneCenter[l] = GlassBlur.taps(kernel, radius, taps, l * GlassBlur.MAX_PAIRS * 2, half)
            laneTapVersion[l]++
        }
    }

    /**
     * Merges overlapping or abutting capture rectangles across all lanes whenever their bounding box costs no more
     * pixels than copying both apart. Never adds pixels, subsumes containment, and reduces glBlitFramebuffer calls.
     */
    private fun mergeBlits() {
        blitCount = count
        for (i in 0 until count * 4) blits[i] = capture[i]
        var changed = true
        while (changed) {
            changed = false
            var a = 0
            while (a < blitCount) {
                val ca = a * 4
                var b = a + 1
                while (b < blitCount) {
                    val cb = b * 4
                    val x0 = min(blits[ca], blits[cb])
                    val y0 = min(blits[ca + 1], blits[cb + 1])
                    val x1 = max(blits[ca + 2], blits[cb + 2])
                    val y1 = max(blits[ca + 3], blits[cb + 3])
                    if (area(x0, y0, x1, y1) <= area(blits, ca) + area(blits, cb)) {
                        set(blits, ca, x0, y0, x1, y1)
                        val last = (blitCount - 1) * 4
                        if (cb != last) {
                            blits[cb] = blits[last]
                            blits[cb + 1] = blits[last + 1]
                            blits[cb + 2] = blits[last + 2]
                            blits[cb + 3] = blits[last + 3]
                        }
                        blitCount--
                        changed = true
                    } else {
                        b++
                    }
                }
                a++
            }
        }
    }

    /**
     * Blurs regions of one lane once as their bounding frosted rectangle when it is no larger than the two apart
     * (overlapping or touching padded backdrops), until no pair merges. The group's first region keeps the rectangle.
     */
    private fun merge() {
        var changed = true
        while (changed) {
            changed = false
            for (a in 0 until count) {
                if (group[a] != a || !laneFrosted[lane[a]]) continue
                for (b in a + 1 until count) {
                    if (group[b] != b || lane[b] != lane[a]) continue
                    val ca = a * 4
                    val cb = b * 4
                    val x0 = min(frost[ca], frost[cb])
                    val y0 = min(frost[ca + 1], frost[cb + 1])
                    val x1 = max(frost[ca + 2], frost[cb + 2])
                    val y1 = max(frost[ca + 3], frost[cb + 3])
                    if (area(x0, y0, x1, y1) > area(frost, ca) + area(frost, cb)) continue
                    set(frost, ca, x0, y0, x1, y1)
                    for (m in 0 until count) if (group[m] == b) group[m] = a
                    changed = true
                }
            }
        }
    }

    /**
     * From the (group's) frosted rectangle at [c], what each earlier pass must write: the vertical pass reads tmp rows
     * around (j + 0.5) · step / pre, the horizontal pass small columns around (i + 0.5) · step / pre, the
     * pre-downsample pre × pre capture pixels per small texel. One kernel radius + 2 texels reach.
     */
    private fun expand(c: Int, l: Int, vpW: Int, vpH: Int) {
        val pre = lanePre[l]
        val ratio = laneStep[l] / pre
        val reach = laneRadius[l] + 2
        val sw = smallWidth(l)
        val sh = smallHeight(l)
        val ry0 = max(0, frost[c + 1] * ratio - reach)
        val ry1 = min(sh, frost[c + 3] * ratio + reach)
        set(rows, c, frost[c], ry0, frost[c + 2], ry1)
        set(down, c, max(0, frost[c] * ratio - reach), ry0, min(sw, frost[c + 2] * ratio + reach), ry1)
        set(capture, c, down[c] * pre, down[c + 1] * pre, min(vpW, down[c + 2] * pre), min(vpH, down[c + 3] * pre))
    }

    private fun fillComposite(
        k: Int,
        l: Int,
        g: GlassRegion,
        m: GlassMaterial,
        dp: Float,
        vpW: Int,
        vpH: Int,
        frosted: Boolean,
        mirrorReach: Float,
    ) {
        val small = min(g.width, g.height) * 0.5f
        val radius = if (g.radius > 0f) min(g.radius, small) else 0f
        var bevel = m.bevel * dp
        var refraction = m.refraction * dp
        // A surface too small for the bevel keeps its slope (curve * refraction / bevel) as both shrink.
        val most = small * 0.9f
        if (bevel > most) {
            val f = most / bevel
            bevel *= f
            refraction *= f
        }
        val press = g.press.coerceIn(0f, 1f)
        val local = g.kind != GlassKind.CARD
        val pressX = if (local) pressHalfWidth(g.kind, g.width, g.height, dp) else 0f
        val pressY = if (local) pressHalfHeight(g.height, dp) else 0f
        // The wider the light of a press lies, the fainter it is: over its dome, or over a whole card.
        val pressRadius = if (local) pressX else max(0.5f * max(g.width, g.height), 1f)
        val pressLight = 0.16f + (0.30f - 0.16f) * (48f * dp / pressRadius).coerceIn(0f, 1f)
        val shadowSigma = 0.5f * m.shadowBlur * dp
        val contactSigma = 0.5f * m.contactBlur * dp
        val shadowOffset = m.shadowOffset * dp
        val contactOffset = m.contactOffset * dp
        val fade = g.alpha.coerceIn(0f, 1f)
        // The quad: the surface (+1 px for its edge) and the combined drop + contact shadow out to where its faded
        // alpha falls below SHADOW_CUTOFF, offset downwards like each shadow (most of a quad is shadow: no pixel is
        // drawn past the tail, and none above a shadow pushed down). Cached per lane for (style, dp, fade).
        val side: Float
        val up: Float
        val below: Float
        if (shadowDp[l] == dp && shadowFade[l] == fade) {
            side = shadowSide[l]
            up = shadowUp[l]
            below = shadowBelow[l]
        } else {
            val sideTail = combinedShadowReach(m.shadowAlpha, shadowSigma, 0f, m.contactAlpha, contactSigma, 0f, fade)
            val upTail =
                combinedShadowReach(
                    m.shadowAlpha,
                    shadowSigma,
                    -shadowOffset,
                    m.contactAlpha,
                    contactSigma,
                    -contactOffset,
                    fade,
                )
            val belowTail =
                combinedShadowReach(
                    m.shadowAlpha,
                    shadowSigma,
                    shadowOffset,
                    m.contactAlpha,
                    contactSigma,
                    contactOffset,
                    fade,
                )
            side = if (sideTail > 0f) sideTail + 1f else 1f
            up = if (upTail > 0f) upTail + 1f else 1f
            below = if (belowTail > 0f) belowTail + 1f else 1f
            shadowDp[l] = dp
            shadowFade[l] = fade
            shadowSide[l] = side
            shadowUp[l] = up
            shadowBelow[l] = below
        }
        val tint = m.tint
        val v = k * COMPOSITE * 4
        put(v, V_RECT, g.left, g.top, g.width, g.height)
        put(v, V_SHAPE, radius, bevel, m.pressSharp, if (m.sheet) 1f else 0f)
        put(v, V_LENS, refraction, m.curve, m.dispersion, press)
        put(v, V_TONE, m.saturation, m.lumLimit, m.lumKnee, if (m.light) 1f else 0f)
        put(v, V_TONE2, m.lumPeak, m.lumPeakKnee, m.edgeClear, m.tone)
        put(v, V_MIX, m.edgeSharp, m.adapt * dp, g.alpha.coerceIn(0f, 1f), if (frosted) 1f else 0f)
        put(
            v,
            V_TINT,
            ((tint shr 16) and 0xFF) / 255f,
            ((tint shr 8) and 0xFF) / 255f,
            (tint and 0xFF) / 255f,
            m.tintAlpha,
        )
        put(v, V_RIM, m.rimLit, m.rimBack, m.rimBase, m.rimWidth * dp)
        put(v, V_RIM2, m.rimFocus, m.hairline * dp, m.edgeAlpha, pressLight)
        put(v, V_GLOW, m.glow, m.glowWidth * dp, m.innerShadow, m.innerShadowWidth * dp)
        put(v, V_SHEEN, m.sheen, m.sheenHeight * dp, mirrorReach, m.mirrorStrength.coerceIn(0f, 1f))
        put(v, V_SHADOW, m.shadowAlpha, shadowSigma, shadowOffset, 0f)
        put(v, V_CONTACT, m.contactAlpha, contactSigma, contactOffset, m.detail)
        val left = g.left - side
        val right = g.left + g.width + side
        val top = g.top - up
        val bottom = g.top + g.height + below
        put(v, V_QUAD, 2f * left / vpW - 1f, 1f - 2f * bottom / vpH, 2f * right / vpW - 1f, 1f - 2f * top / vpH)
        val q4 = k * 4
        hasShadow[k] = side > 1f || up > 1f || below > 1f
        surfaceQuad[q4] = 2f * (g.left - 1f) / vpW - 1f
        surfaceQuad[q4 + 1] = 1f - 2f * (g.top + g.height + 1f) / vpH
        surfaceQuad[q4 + 2] = 2f * (g.left + g.width + 1f) / vpW - 1f
        surfaceQuad[q4 + 3] = 1f - 2f * (g.top - 1f) / vpH
        // Every point inside this box has signed distance <= -1.5 px (strictly opaque surface interior, skipped by
        // shadow).
        val cin = radius * (1f - INV_SQRT2) + 1.5f
        var il = g.left + cin
        var ir = g.left + g.width - cin
        var it = g.top + cin
        var ib = g.top + g.height - cin
        if (il >= ir || it >= ib) {
            il = g.left + g.width * 0.5f
            ir = il
            it = g.top + g.height * 0.5f
            ib = it
        }
        shadowInner[q4] = 2f * il / vpW - 1f
        shadowInner[q4 + 1] = 1f - 2f * ib / vpH
        shadowInner[q4 + 2] = 2f * ir / vpW - 1f
        shadowInner[q4 + 3] = 1f - 2f * it / vpH
        put(
            v,
            V_PRESS,
            g.left + g.width * unitOrHalf(g.focusX),
            g.top + g.height * unitOrHalf(g.focusY),
            if (local) 1f / pressX else 0f,
            if (local) 1f / pressY else 0f,
        )
    }

    /**
     * The end of the run of regions from [start] on whose shadows can all be drawn before their surfaces: it stops at
     * the first region whose shadow falls on the surface of an earlier one of the run, since that one has to be there
     * first. Shadows that only meet each other don't mind. The programs change twice per run instead of twice per
     * region.
     */
    fun runEnd(start: Int): Int {
        var end = start + 1
        while (end < count && !shadowFallsOn(end, start)) end++
        return min(end, count)
    }

    /** Whether region [k]'s shadow reaches the surface of one of the regions from [first] up to it. */
    private fun shadowFallsOn(k: Int, first: Int): Boolean {
        if (!hasShadow[k]) return false
        val q = (k * COMPOSITE + V_QUAD) * 4
        for (a in first until k) {
            val s = a * 4
            if (
                surfaceQuad[s] < composite[q + 2] &&
                    surfaceQuad[s + 2] > composite[q] &&
                    surfaceQuad[s + 1] < composite[q + 3] &&
                    surfaceQuad[s + 3] > composite[q + 1]
            ) {
                return true
            }
        }
        return false
    }

    /**
     * Fills the texture maps once the capture texture is [captureWidth] × [captureHeight] (at least the area), anchored
     * at viewport pixel ([ox], [oy]) (defaults to this plan's [originX], [originY]).
     */
    fun bind(captureWidth: Int, captureHeight: Int, ox: Int = originX, oy: Int = originY) {
        if (
            boundGen == planGeneration &&
                boundCapW == captureWidth &&
                boundCapH == captureHeight &&
                boundOx == ox &&
                boundOy == oy
        ) {
            return
        }
        boundGen = planGeneration
        boundCapW = captureWidth
        boundCapH = captureHeight
        boundOx = ox
        boundOy = oy
        val cw = captureWidth.toFloat()
        val ch = captureHeight.toFloat()
        val vpH = viewportHeight.toFloat()
        for (k in 0 until count) {
            val c = k * 4
            val l = lane[k]
            val step = laneStep[l].toFloat()
            val v = k * COMPOSITE * 4
            // screen (y down) -> capture uv: ((x - ox) / cw, (vpH - y - oy) / ch)
            put(v, V_SHARP_MAP, 1f / cw, -1f / ch, -ox / cw, (vpH - oy) / ch)
            putClamp(
                v,
                V_SHARP_CLAMP,
                capture[c] + 0.5f,
                vpH - capture[c + 3] + 0.5f,
                capture[c + 2] - 0.5f,
                vpH - capture[c + 1] - 0.5f,
            )
            val pv = k * 2 * BLUR * 4
            if (laneFrosted[l]) {
                val fw = frostWidth(l).toFloat()
                val fh = frostHeight(l).toFloat()
                val tw = tmpWidth(l).toFloat()
                val th = tmpHeight(l).toFloat()
                val pre = lanePre[l]
                val ratio = (laneStep[l] / pre).toFloat()
                put(v, V_BLUR_MAP, 1f / (step * fw), -1f / (step * fh), 0f, vpH / (step * fh))
                putClamp(
                    v,
                    V_BLUR_CLAMP,
                    (frost[c] + 0.5f) * step,
                    vpH - (frost[c + 3] - 0.5f) * step,
                    (frost[c + 2] - 0.5f) * step,
                    vpH - (frost[c + 1] + 0.5f) * step,
                )
                putPass(
                    pv,
                    P_QUAD,
                    ndc(frost[c], tw),
                    ndc(rows[c + 1], th),
                    ndc(frost[c + 2], tw),
                    ndc(rows[c + 3], th),
                )
                if (pre > 1) {
                    // Pre-downsample: small texel (a, b) averages capture texels (a·pre, b·pre) - origin .. + pre - 1.
                    val sw = smallWidth(l).toFloat()
                    val sh = smallHeight(l).toFloat()
                    val q = k * 4
                    preQuad[q] = ndc(down[c], sw)
                    preQuad[q + 1] = ndc(down[c + 1], sh)
                    preQuad[q + 2] = ndc(down[c + 2], sw)
                    preQuad[q + 3] = ndc(down[c + 3], sh)
                    preBox[q] = capture[c] - ox
                    preBox[q + 1] = capture[c + 1] - oy
                    preBox[q + 2] = capture[c + 2] - ox - 1
                    preBox[q + 3] = capture[c + 3] - oy - 1
                    // Horizontal: tmp texel (i, r) is the small point ((i + 0.5) * step / pre, r + 0.5), read in
                    // linear light (the small texture is sRGB8: decoded before it is filtered).
                    putPass(pv, P_MAP, ratio / sw, 1f / sh, 0f, 0f)
                    putPassClamp(
                        pv,
                        P_CLAMP,
                        (down[c] + 0.5f) / sw,
                        (down[c + 1] + 0.5f) / sh,
                        (down[c + 2] - 0.5f) / sw,
                        (down[c + 3] - 0.5f) / sh,
                    )
                    putPass(pv, P_DIR, 1f / sw, 0f, 0f, 0f)
                } else {
                    // Horizontal: tmp texel (i, j) is the full-resolution point ((i + 0.5) * step, j + 0.5).
                    putPass(pv, P_MAP, step / cw, 1f / ch, -ox / cw, -oy / ch)
                    putPassClamp(
                        pv,
                        P_CLAMP,
                        (capture[c] - ox + 0.5f) / cw,
                        (capture[c + 1] - oy + 0.5f) / ch,
                        (capture[c + 2] - ox - 0.5f) / cw,
                        (capture[c + 3] - oy - 0.5f) / ch,
                    )
                    putPass(pv, P_DIR, 1f / cw, 0f, 0f, 0f)
                }
                // Vertical: frosted texel (i, j) is tmp's column i at the small row (j + 0.5) * step / pre.
                val vv = pv + BLUR * 4
                putPass(
                    vv,
                    P_QUAD,
                    ndc(frost[c], fw),
                    ndc(frost[c + 1], fh),
                    ndc(frost[c + 2], fw),
                    ndc(frost[c + 3], fh),
                )
                putPass(vv, P_MAP, 1f / tw, ratio / th, 0f, 0f)
                putPassClamp(
                    vv,
                    P_CLAMP,
                    (frost[c] + 0.5f) / tw,
                    (rows[c + 1] + 0.5f) / th,
                    (frost[c + 2] - 0.5f) / tw,
                    (rows[c + 3] - 0.5f) / th,
                )
                putPass(vv, P_DIR, 0f, 1f / th, 0f, 0f)
            } else {
                // No frost: the composite reads only the capture.
                for (j in 0 until 4) composite[v + V_BLUR_MAP * 4 + j] = composite[v + V_SHARP_MAP * 4 + j]
                for (j in 0 until 4) composite[v + V_BLUR_CLAMP * 4 + j] = composite[v + V_SHARP_CLAMP * 4 + j]
            }
        }
    }

    /** Where a screen point (y down) reads the capture texture, in capture texels (for tests). */
    fun captureTexel(k: Int, sx: Float, sy: Float, captureWidth: Int, captureHeight: Int, out: FloatArray) {
        val v = k * COMPOSITE * 4 + V_SHARP_MAP * 4
        out[0] = (sx * composite[v] + composite[v + 2]) * captureWidth
        out[1] = (sy * composite[v + 1] + composite[v + 3]) * captureHeight
    }

    private fun put(v: Int, index: Int, a: Float, b: Float, c: Float, d: Float) {
        val at = v + index * 4
        composite[at] = a
        composite[at + 1] = b
        composite[at + 2] = c
        composite[at + 3] = d
    }

    /** A clamp box whose maximum is never below its minimum (a degenerate box clamps to its middle). */
    private fun putClamp(v: Int, index: Int, x0: Float, y0: Float, x1: Float, y1: Float) {
        val mx = if (x1 >= x0) 0f else (x0 + x1) * 0.5f
        val my = if (y1 >= y0) 0f else (y0 + y1) * 0.5f
        put(
            v,
            index,
            if (x1 >= x0) x0 else mx,
            if (y1 >= y0) y0 else my,
            if (x1 >= x0) x1 else mx,
            if (y1 >= y0) y1 else my,
        )
    }

    private fun putPass(v: Int, index: Int, a: Float, b: Float, c: Float, d: Float) {
        val at = v + index * 4
        passes[at] = a
        passes[at + 1] = b
        passes[at + 2] = c
        passes[at + 3] = d
    }

    private fun putPassClamp(v: Int, index: Int, x0: Float, y0: Float, x1: Float, y1: Float) {
        val cx0 = if (x1 >= x0) x0 else (x0 + x1) * 0.5f
        val cx1 = if (x1 >= x0) x1 else cx0
        val cy0 = if (y1 >= y0) y0 else (y0 + y1) * 0.5f
        val cy1 = if (y1 >= y0) y1 else cy0
        putPass(v, index, cx0, cy0, cx1, cy1)
    }

    private fun set(a: IntArray, at: Int, x0: Int, y0: Int, x1: Int, y1: Int) {
        a[at] = x0
        a[at + 1] = y0
        a[at + 2] = x1
        a[at + 3] = y1
    }

    private fun area(a: IntArray, at: Int): Long = area(a[at], a[at + 1], a[at + 2], a[at + 3])

    companion object {
        /** The most regions one frame draws. The layout's cap is this one, so every placed surface can be drawn. */
        const val MAX_REGIONS = 8
        const val LANES = 2
        /**
         * Spec mirror_rim reach floor (24 dp) and mobile-bounded cap (48 dp: exact for bars/pills, lean for tall
         * cards).
         */
        const val MIN_MIRROR_REACH_DP = 24f
        const val MAX_MIRROR_REACH_DP = 48f

        fun mirrorReach(heightPx: Float, dp: Float, mirrorStrength: Float): Float {
            if (mirrorStrength <= 0f || heightPx <= 0f || dp <= 0f) return 0f
            return (0.55f * heightPx).coerceIn(MIN_MIRROR_REACH_DP * dp, MAX_MIRROR_REACH_DP * dp)
        }

        /**
         * Half axes (px) of the dome a press raises, which has faded to nothing there (to half at 0.54 of them). A
         * bar's is a little wider than half of one of its three tabs, so it lies under the selection droplet and leaves
         * the next tab alone. A pill's shows on both sides of a fingertip; the caps keep it that size on a pill that
         * grows into a panel.
         */
        fun pressHalfWidth(kind: GlassKind, width: Float, height: Float, dp: Float): Float =
            max(if (kind == GlassKind.BAR) 0.62f * width / 3f else min(1.4f * height, 84f * dp), 1f)

        fun pressHalfHeight(height: Float, dp: Float): Float = max(min(0.8f * height, 48f * dp), 1f)

        const val V_RECT = 0
        const val V_SHAPE = 1
        const val V_LENS = 2
        const val V_TONE = 3
        const val V_TONE2 = 4
        const val V_MIX = 5
        const val V_TINT = 6
        const val V_RIM = 7
        const val V_RIM2 = 8
        const val V_GLOW = 9
        const val V_SHEEN = 10
        const val V_SHADOW = 11
        const val V_CONTACT = 12
        const val V_SHARP_MAP = 13
        const val V_BLUR_MAP = 14
        const val V_SHARP_CLAMP = 15
        const val V_BLUR_CLAMP = 16
        const val V_QUAD = 17
        const val V_PRESS = 18
        const val COMPOSITE = 19

        const val P_QUAD = 0
        const val P_MAP = 1
        const val P_CLAMP = 2
        const val P_DIR = 3
        const val BLUR = 4

        /** A shadow pixel whose alpha stays below this (half an 8-bit step) is not drawn: the quad ends there. */
        const val SHADOW_CUTOFF = 0.5f / 255f
        /** The composite shader's own cut: a shadow farther than this many sigmas is zero. */
        const val SHADOW_TAIL_SIGMAS = 3.5f
        private const val INV_SQRT2 = 0.70710678f

        /**
         * How far (px) outside its box a shadow of [alpha] and [sigma] still reaches [SHADOW_CUTOFF], with the shader's
         * erf; 0 when not even its edge (half coverage) does.
         */
        fun shadowReach(alpha: Float, sigma: Float): Float {
            if (!(alpha > 0f) || !sigma.isFinite()) return 0f
            val s = max(sigma, 0.3f)
            if (0.5f * alpha <= SHADOW_CUTOFF) return 0f
            var lo = 0f
            var hi = SHADOW_TAIL_SIGMAS
            if (cover(hi) * alpha >= SHADOW_CUTOFF) return hi * s
            repeat(24) {
                val mid = 0.5f * (lo + hi)
                if (cover(mid) * alpha >= SHADOW_CUTOFF) lo = mid else hi = mid
            }
            return hi * s
        }

        /**
         * How far (px) outside one side of the surface the combined drop + contact shadow (shifted outward along that
         * side by [sShift] and [cShift]) still reaches [SHADOW_CUTOFF] after [fade]; 0 when already below at the edge.
         */
        private fun combinedShadowReach(
            sAlpha: Float,
            sSigma: Float,
            sShift: Float,
            cAlpha: Float,
            cSigma: Float,
            cShift: Float,
            fade: Float,
        ): Float {
            if (!(fade > 0f)) return 0f
            val sa = if (sAlpha > 0f && sSigma.isFinite()) sAlpha else 0f
            val ca = if (cAlpha > 0f && cSigma.isFinite()) cAlpha else 0f
            if (sa <= 0f && ca <= 0f) return 0f
            val ss = max(sSigma, 0.3f)
            val cs = max(cSigma, 0.3f)
            fun alphaAt(m: Float): Float {
                val s = if (sa > 0f) sa * coverAt(m - sShift, ss) else 0f
                val c = if (ca > 0f) ca * coverAt(m - cShift, cs) else 0f
                return (1f - (1f - s) * (1f - c)) * fade
            }
            val hi =
                max(
                    if (sa > 0f) SHADOW_TAIL_SIGMAS * ss + sShift else 0f,
                    if (ca > 0f) SHADOW_TAIL_SIGMAS * cs + cShift else 0f,
                )
            if (hi <= 0f || alphaAt(0f) < SHADOW_CUTOFF) return 0f
            var lo = 0f
            var top = hi
            if (alphaAt(top) >= SHADOW_CUTOFF) return top
            repeat(24) {
                val mid = 0.5f * (lo + top)
                if (alphaAt(mid) >= SHADOW_CUTOFF) lo = mid else top = mid
            }
            return top
        }

        private fun coverAt(d: Float, s: Float): Float {
            val x = d / s
            if (x >= SHADOW_TAIL_SIGMAS) return 0f
            if (x <= -SHADOW_TAIL_SIGMAS) return 1f
            return cover(x)
        }

        /** The shader's shadow coverage at [x] sigmas outside the box. */
        private fun cover(x: Float) = 0.5f * (1f - GlassOptics.erf(x / 1.41421356f))

        private fun area(x0: Int, y0: Int, x1: Int, y1: Int): Long =
            if (x1 <= x0 || y1 <= y0) 0L else (x1 - x0).toLong() * (y1 - y0).toLong()

        fun ceilDiv(a: Int, b: Int): Int = if (b <= 0) 0 else (a + b - 1) / b

        private fun ndc(texel: Int, size: Float) = 2f * texel / size - 1f
    }
}
