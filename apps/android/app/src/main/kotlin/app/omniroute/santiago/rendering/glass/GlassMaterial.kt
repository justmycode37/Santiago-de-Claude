package app.omniroute.santiago.rendering.glass

import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * One glass material, in dp. Colours are sRGB (0xRRGGBB), alphas 0..1. [shadowBlur] and [contactBlur] are CSS blur
 * lengths (twice the Gaussian sigma), [blur] is the backdrop sigma.
 *
 * - The lens: within [bevel] of the edge the backdrop is read [refraction] · (1 - u / bevel)^[curve] further in. [fold]
 *   is that curve's steepest slope: below 1 the picture only stretches towards the edge, from 1 on it folds back and
 *   shows the same label twice.
 * - The light zone: everything that shines or shades the edge ([rimLit], [glow], [innerShadow], [edgeSharp],
 *   [edgeClear]) ends [glowWidth] from the edge, in front of the content's inset.
 * - Legibility: [lumLimit] is where the local average goes, [lumPeak] what no single pixel passes. Night glass: upper
 *   limits in linear light. Day glass: lower limits of the sRGB-encoded luma, whose linear luminance is never lower
 *   than the decoded limit (the decode is convex).
 */
internal data class GlassMaterial(
    val sheet: Boolean,
    val light: Boolean,
    val bevel: Float,
    val refraction: Float,
    val curve: Float,
    val dispersion: Float,
    val blur: Float,
    val saturation: Float,
    val edgeSharp: Float,
    val edgeClear: Float,
    val tone: Float,
    val lumLimit: Float,
    val lumKnee: Float,
    val adapt: Float,
    val lumPeak: Float,
    val lumPeakKnee: Float,
    val tint: Int,
    val tintAlpha: Float,
    val rimLit: Float,
    val rimBack: Float,
    val rimBase: Float,
    val rimWidth: Float,
    val rimFocus: Float,
    val glow: Float,
    val glowWidth: Float,
    val innerShadow: Float,
    val innerShadowWidth: Float,
    val sheen: Float,
    val sheenHeight: Float,
    val edgeAlpha: Float,
    val hairline: Float,
    val shadowAlpha: Float,
    val shadowBlur: Float,
    val shadowOffset: Float,
    val contactAlpha: Float,
    val contactBlur: Float,
    val contactOffset: Float,
    val mirrorStrength: Float = 1f,
    /** How much of the map's own contrast comes back where the legibility toning flattens it (0: none). */
    val detail: Float = 0f,
    /** [pressSharp] where a press does not focus on [edgeSharp], the resting edge (null: it does). */
    val focusSharp: Float? = null,
) {
    /** The crisp share a press on a bar or pill draws the map towards, half of the way at a full press. */
    val pressSharp: Float
        get() = focusSharp ?: edgeSharp

    /** The anti-"barcode" slope k = curve * refraction / bevel. The spec keeps it at 3 or more (a folding lens). */
    val antiBarcode: Float
        get() = curve * refraction / bevel

    /** The lens's steepest slope, its colour fringes included. The live glass keeps it below 1: nothing shows twice. */
    val fold: Float
        get() = antiBarcode * (1f + DISPERSION_SPREAD * dispersion)

    /**
     * The spec's scaling (params.rs:340-360): blur scales the frost, tint scales the tint and, below 1, the toning and
     * the saturation. Lens, light and shadows never change.
     */
    fun scaled(blurScale: Float, tintScale: Float): GlassMaterial {
        val b = if (blurScale > 0f) blurScale else 0f
        val t = if (tintScale > 0f) tintScale else 0f
        val tintByte = (tintAlpha * 255f).roundToInt()
        return copy(
            blur = blur * b,
            tintAlpha = (tintByte * t).roundToInt().coerceIn(0, 255) / 255f,
            tone = if (t < 1f) (tone * t).coerceIn(0f, 1f) else tone,
            saturation = if (t < 1f) 1f + (saturation - 1f) * t else saturation,
        )
    }

    companion object {
        /** How far the red and blue reads stand off the green one, in shares of dispersion · bend (the shader's). */
        const val DISPERSION_SPREAD = 0.7778f
        /** The content's inset: from here inwards text may stand, so no light, shade or clear edge reaches it. */
        const val CONTENT_INSET = 11f

        // The BetterTaskbar spec's `Preset::Mix` (params.rs), number for number: the reference, not what the map draws.
        // (The light pair's limits are linear in the spec. Read as encoded luma, as here, they are a little lower.)
        val DARK_BAR =
            GlassMaterial(
                sheet = false,
                light = false,
                bevel = 12f,
                refraction = 20f,
                curve = 2.8f,
                dispersion = 0.04f,
                blur = 3.5f,
                saturation = 1.6f,
                edgeSharp = 0.68f,
                edgeClear = 0.28f,
                tone = 1f,
                lumLimit = 0.085f,
                lumKnee = 0.40f,
                adapt = 12f,
                lumPeak = 0.160f,
                lumPeakKnee = 0.60f,
                tint = 0x30333A,
                tintAlpha = 0.24f,
                rimLit = 0.90f,
                rimBack = 0.45f,
                rimBase = 0.09f,
                rimWidth = 1f,
                rimFocus = 5f,
                glow = 0.04f,
                glowWidth = 5f,
                innerShadow = 0.06f,
                innerShadowWidth = 4f,
                sheen = 0.06f,
                sheenHeight = 22f,
                edgeAlpha = 0.22f,
                hairline = 1f,
                shadowAlpha = 0.20f,
                shadowBlur = 22f,
                shadowOffset = 8f,
                contactAlpha = 0.12f,
                contactBlur = 3f,
                contactOffset = 1.5f,
                mirrorStrength = 1f,
            )
        val DARK_SHEET =
            DARK_BAR.copy(
                sheet = true,
                curve = 3.0f,
                blur = 8f,
                saturation = 1.4f,
                edgeSharp = 0.58f,
                edgeClear = 0.25f,
                lumLimit = 0.080f,
                lumPeak = 0.145f,
                tintAlpha = 0.34f,
                glowWidth = 6f,
                innerShadowWidth = 5f,
                sheenHeight = 48f,
                shadowAlpha = 0.26f,
                shadowBlur = 30f,
                shadowOffset = 10f,
                contactAlpha = 0.14f,
            )
        val LIGHT_BAR =
            DARK_BAR.copy(
                light = true,
                blur = 4.5f,
                saturation = 1.5f,
                edgeClear = 0.40f,
                lumLimit = 0.520f,
                lumKnee = 0.50f,
                lumPeak = 0.390f,
                tint = 0xF6F8FB,
                tintAlpha = 0.25f,
                rimLit = 0.95f,
                rimBack = 0.62f,
                rimBase = 0.20f,
                glow = 0.07f,
                innerShadow = 0.03f,
                sheen = 0.05f,
                edgeAlpha = 0.12f,
                shadowAlpha = 0.12f,
                contactAlpha = 0.08f,
            )
        val LIGHT_SHEET =
            DARK_SHEET.copy(
                light = true,
                blur = 7f,
                saturation = 1.5f,
                edgeClear = 0.35f,
                lumLimit = 0.550f,
                lumKnee = 0.50f,
                lumPeak = 0.400f,
                tint = 0xF8FAFC,
                tintAlpha = 0.36f,
                rimLit = 0.95f,
                rimBack = 0.62f,
                rimBase = 0.20f,
                glow = 0.07f,
                innerShadow = 0.03f,
                sheen = 0.05f,
                edgeAlpha = 0.15f,
                shadowAlpha = 0.19f,
                shadowOffset = 11f,
                contactAlpha = 0.08f,
            )

        fun base(kind: GlassKind, light: Boolean): GlassMaterial =
            when (kind) {
                GlassKind.CARD -> if (light) LIGHT_SHEET else DARK_SHEET
                GlassKind.BAR,
                GlassKind.PILL -> if (light) LIGHT_BAR else DARK_BAR
            }

        /**
         * The live glass. Its sliders each run one physical property (0.5 is the designed look):
         * - [GlassTuning.frost]: the blur's sigma, and with it how much of the crisp map is left at the very edge.
         * - [GlassTuning.tint]: the alpha of the glass's own colour, a deep blue slate at night, a warm pearl by day.
         * - [GlassTuning.depth]: the thickness. A thicker edge is wider, bends more steeply (never to a fold), splits
         *   colours a little more, shades itself and catches more light. The legibility limits are the same at every
         *   setting.
         *
         * Bars and pills are the clear glass: little frost, a strong lens and a crisp edge, so the map is seen bent
         * instead of milky. Their thin day tint is made up for by higher day limits, which hardly touch a bright map.
         * Their resting edge is quiet, with little of the crisp map and hardly a colour fringe at the designed depth; a
         * press focuses well past it ([pressSharp]). Cards carry long text and stay frosted.
         *
         * The bar's 2 dp is as narrow as the cheap blur goes: from 5.18 px (1.98 dp at 420 dpi) on, [GlassBlur.pre]
         * reduces 4 x 4 first. Just below, at 1.9 dp, it falls back to 2 x 2 and reads half as much again.
         */
        fun liquid(kind: GlassKind, light: Boolean, tuning: GlassTuning): GlassMaterial {
            val card = kind == GlassKind.CARD
            val f = tuning.frost
            val t = tuning.tint
            val d = tuning.depth
            val bevel = if (card) ramp(d, 10f, 20f, 28f) else ramp(d, 9f, 18f, 26f)
            val curve = ramp(d, 1.5f, 1.7f, 2f)
            val shine = ramp(d, 0.30f, 1f, 1.7f)
            val night = !light
            return GlassMaterial(
                sheet = card,
                light = light,
                bevel = bevel,
                refraction = ramp(d, 0.28f, if (card) 0.66f else 0.76f, 0.92f) * bevel / curve,
                curve = curve,
                dispersion = ramp(d, 0.01f, if (card) 0.035f else 0.015f, 0.06f),
                blur = if (card) ramp(f, 1.4f, 6f, 14f) else ramp(f, 0.6f, 2f, 8f),
                saturation = if (night) 1.35f else 1.45f,
                edgeSharp = if (card) ramp(f, 0.50f, 0.24f, 0.05f) else ramp(f, 0.80f, 0.25f, 0.08f),
                edgeClear = if (night) 0.45f else 0.30f,
                tone = 1f,
                lumLimit = if (night) 0.085f else if (card) 0.78f else 0.80f,
                lumKnee = if (night) 0.55f else 0.50f,
                adapt = 12f,
                lumPeak = if (night) 0.098f else if (card) 0.705f else 0.745f,
                lumPeakKnee = if (night) 0.62f else 0.70f,
                tint = if (night) 0x24324A else 0xFFFBF4,
                tintAlpha =
                    when {
                        night -> ramp(t, 0.03f, 0.16f, 0.60f)
                        card -> ramp(t, 0.03f, 0.20f, 0.66f)
                        else -> ramp(t, 0.02f, 0.10f, 0.66f)
                    },
                rimLit = (if (night) 0.80f else 0.95f) * shine.coerceAtMost(1.2f),
                rimBack = (if (night) 0.50f else if (card) 0.55f else 0.75f) * shine.coerceAtMost(1.2f),
                rimBase = 0.03f,
                rimWidth = 1f,
                rimFocus = 1.6f,
                glow = if (night) ramp(d, 0.09f, 0.30f, 0.50f) else ramp(d, 0.03f, 0.08f, 0.13f),
                glowWidth = 9f,
                innerShadow = (if (night) 0.10f else 0.11f) * shine,
                innerShadowWidth = 5f,
                sheen = (if (night) 0.016f else 0.08f) * shine,
                sheenHeight = if (card) 72f else 40f,
                edgeAlpha = (if (night) 0.16f else 0.10f),
                hairline = 1f,
                shadowAlpha = if (night) 0.22f else if (card) 0.15f else 0.12f,
                shadowBlur = if (card) 30f else 22f,
                shadowOffset = if (card) 9f else 6f,
                contactAlpha = if (night) 0.12f else 0.07f,
                contactBlur = 3f,
                contactOffset = 1f,
                mirrorStrength = (0.6f * shine).coerceAtMost(1f),
                detail = if (night) 0.9f else 1.6f,
                focusSharp = if (card) null else ramp(f, 0.80f, 0.55f, 0.08f),
            )
        }

        /** [t] = 0, 0.5, 1 give [low], [mid], [high], on one smooth curve that never turns back. */
        private fun ramp(t: Float, low: Float, mid: Float, high: Float): Float {
            val x = t.coerceIn(0f, 1f)
            val gamma = ln((mid - low) / (high - low)) / ln(0.5f)
            return low + (high - low) * x.pow(gamma)
        }

        /** The material of [kind] in [style]; [GlassStyle.keepTone] keeps the base's full toning under any tint. */
        fun of(kind: GlassKind, style: GlassStyle): GlassMaterial {
            style.tuning?.let {
                return liquid(kind, style.light, it)
            }
            val base = base(kind, style.light)
            val m = base.scaled(style.blurScale, style.tintScale)
            return if (style.keepTone && m.tone < base.tone) m.copy(tone = base.tone) else m
        }
    }
}

/**
 * The separable Gaussian of the spec (gpu.rs, ps_blur): the output is downsampled by [step] along each axis after its
 * pass, the kernel is narrowed for the variance bilinear reconstruction adds, and neighbouring taps are paired into one
 * bilinear read.
 *
 * For a wide sigma the backdrop is first reduced by a [pre] × [pre] box in linear light (2 or 4), so both passes run on
 * 1/pre² of the pixels with a kernel pre times narrower. The lane's step is then rounded up to a multiple of pre (every
 * output sits on the same phase of the small grid) and the kernel is narrowed by the box's variance too: (pre² - 1) /
 * 12 + pre² · kernel² + (step² - 1) / 6 = sigma² (full-resolution px²).
 */
internal object GlassBlur {
    const val MAX_STEP = 8
    /** Tap pairs the shader holds; a radius of up to twice this many pixels. */
    const val MAX_PAIRS = 40
    /** At or below this sigma (px) both passes are skipped and the sharp picture is the backdrop. */
    const val MIN_SIGMA = 0.001f
    /** The narrowest kernel (in pre-downsampled px) a pre-downsample may leave, so the result stays a Gaussian. */
    const val MIN_PRE_KERNEL = 1.2f
    /** Pre-downsample factors, largest first. */
    val PRE_FACTORS = intArrayOf(4, 2)

    fun enabled(sigma: Float) = sigma > MIN_SIGMA

    /** step = clamp(round(sigma / 1.35), 1, 8). */
    fun step(sigma: Float): Int = if (!enabled(sigma)) 1 else (sigma / 1.35f).roundToInt().coerceIn(1, MAX_STEP)

    /** kernel sigma = sqrt(sigma² - (step² - 1) / 6) for step > 1. */
    fun kernelSigma(sigma: Float, step: Int): Float {
        if (step <= 1) return sigma
        val v = sigma * sigma - (step * step - 1) / 6f
        return sqrt(if (v > 0.25f) v else 0.25f)
    }

    /**
     * The kernel sigma in pre-downsampled px after a [pre] box and before a [step] reconstruction (pre 1:
     * [kernelSigma]).
     */
    fun kernelSigma(sigma: Float, pre: Int, step: Int): Float {
        if (pre <= 1) return kernelSigma(sigma, step)
        val v = preVariance(sigma, pre, step)
        return sqrt(if (v > 0.25f) v else 0.25f)
    }

    private fun preVariance(sigma: Float, pre: Int, step: Int): Float =
        (sigma * sigma - (pre * pre - 1) / 12f - (step * step - 1) / 6f) / (pre * pre)

    /** [step] rounded up to a multiple of [pre]. */
    fun roundStep(step: Int, pre: Int): Int = if (pre <= 1) step else (step + pre - 1) / pre * pre

    /** The pre-downsample for [sigma]: the largest factor that leaves at least [MIN_PRE_KERNEL], else 1. */
    fun pre(sigma: Float): Int {
        if (!enabled(sigma)) return 1
        val base = step(sigma)
        for (d in PRE_FACTORS) {
            val s = roundStep(base, d)
            if (s > MAX_STEP) continue
            if (preVariance(sigma, d, s) >= MIN_PRE_KERNEL * MIN_PRE_KERNEL) return d
        }
        return 1
    }

    /** The lane's output step for [sigma] with its [pre]-downsample. */
    fun laneStep(sigma: Float, pre: Int): Int = roundStep(step(sigma), pre)

    /**
     * True when every output of a pass sits on a texel boundary of its source (the source step is even): the taps are
     * then the Gaussian at half-integer offsets, with no centre tap, so the paired reads stay exact.
     */
    fun halfPhase(step: Int, pre: Int): Boolean = (step / pre.coerceAtLeast(1)) % 2 == 0

    /** Taps on each side (px), three sigmas, at most 2 * [MAX_PAIRS]. */
    fun radius(kernelSigma: Float): Int = kotlin.math.ceil(3f * kernelSigma).toInt().coerceIn(1, 2 * MAX_PAIRS)

    fun pairs(radius: Int): Int = (radius + 1) / 2

    /**
     * Writes [pairs] (offset px, weight) pairs into [out] from [at] and returns the centre tap's weight. The weights
     * are normalised: centre + 2 * sum(pair weights) = 1. Offset o = (a·w1 + (a+1)·w2) / (w1 + w2) for the texels at a
     * and a + 1: a = 1, 3, 5... around a texel centre, or ([half]) a = 0.5, 2.5, 4.5... around a texel boundary, where
     * there is no centre tap (it returns 0).
     */
    fun taps(sigma: Float, radius: Int, out: FloatArray, at: Int, half: Boolean = false): Float {
        val k2 = -0.5f / (sigma * sigma)
        val first = if (half) 0.5f else 1f
        var sum = if (half) 0f else 1f
        val n = pairs(radius)
        for (p in 0 until n) {
            val a = first + 2 * p
            val b = a + 1f
            val w1 = exp(k2 * a * a)
            val w2 = exp(k2 * b * b)
            val w = w1 + w2
            out[at + 2 * p] = (a * w1 + b * w2) / w
            out[at + 2 * p + 1] = w
            sum += 2f * w
        }
        for (i in 0 until n) out[at + 2 * i + 1] /= sum
        return if (half) 0f else 1f / sum
    }
}
