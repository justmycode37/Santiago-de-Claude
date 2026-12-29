package app.omniroute.santiago.rendering.glass

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * The composite shader's maths on the CPU, line for line, so its legibility and shape can be checked without a GPU: the
 * lens and the glass where content stands. The light zone at the edge is not mirrored here. Colours are linear light
 * unless a name says sRGB.
 */
internal object GlassOptics {
    const val LR = 0.2126f
    const val LG = 0.7152f
    const val LB = 0.0722f

    fun luma(r: Float, g: Float, b: Float) = LR * r + LG * g + LB * b

    /** The factor [limit] multiplies a colour of luminance [lum] by (the shader's limitLum keeps chromaticity). */
    fun limitGain(lum: Float, cap: Float, knee: Float): Float {
        val k = cap * knee
        if (lum <= k) return 1f
        val span = max(cap - k, 1e-4f)
        val ln = k + span * (1f - exp(-(lum - k) / span))
        return ln / max(lum, 1e-5f)
    }

    fun limit(lum: Float, cap: Float, knee: Float) = lum * limitGain(lum, cap, knee)

    fun toSrgb(c: Float): Float {
        val x = c.coerceIn(0f, 1f)
        return if (x <= 0.0031308f) x * 12.92f else 1.055f * x.pow(1f / 2.4f) - 0.055f
    }

    fun toLinear(c: Float): Float {
        val x = c.coerceIn(0f, 1f)
        return if (x <= 0.04045f) x / 12.92f else ((x + 0.055f) / 1.055f).pow(2.4f)
    }

    /** The cheap decode both shaders use for the captured (sRGB-encoded) map. */
    fun fastLinear(c: Float) = c * (c * (c * 0.305306011f + 0.682171111f) + 0.012522878f)

    /** Abramowitz-Stegun style erf, as erf_approx. */
    fun erf(x: Float): Float {
        val x2 = x * x
        val e = sqrt(1f - exp(-x2 * (1.27323954f + 0.147f * x2) / (1f + 0.147f * x2)))
        return if (x < 0f) -e else e
    }

    /** Signed distance to a rounded box of half extents ([bx], [by]) and radius [r]; the outward normal into [n]. */
    fun sdBox(px: Float, py: Float, bx: Float, by: Float, r: Float, n: FloatArray): Float {
        val sx = if (px < 0f) -1f else 1f
        val sy = if (py < 0f) -1f else 1f
        val qx = abs(px) - bx + r
        val qy = abs(py) - by + r
        if (qx > 0f && qy > 0f) {
            val l = sqrt(qx * qx + qy * qy)
            n[0] = qx / l * sx
            n[1] = qy / l * sy
        } else if (qx > qy) {
            n[0] = sx
            n[1] = 0f
        } else {
            n[0] = 0f
            n[1] = sy
        }
        val mx = max(qx, 0f)
        val my = max(qy, 0f)
        return sqrt(mx * mx + my * my) + min(max(qx, qy), 0f) - r
    }

    /** How far inside the edge the lens reads the backdrop for a pixel [u] inside it (all in one unit). */
    fun lensRead(u: Float, bevel: Float, refraction: Float, curve: Float): Float =
        if (u < bevel) u + refraction * (1f - u / bevel).pow(curve) else u

    /**
     * The narrowest colour fringe the shader reads, in physical pixels: below, red and blue stand on the green read.
     */
    const val FRINGE_FROM = 0.2f

    /**
     * The bend (px) over which a fringe then grows from nothing to its full width, per unit of its share of the bend: 3
     * px at the designed depth of a bar. A stronger fringe comes with a steeper lens and needs the longer way.
     */
    const val FRINGE_GROWTH = 250f

    /**
     * How far the red and blue reads stand off the green one, along the edge's normal, where the lens bends by [bend]
     * px (the shader's `spread`). It has no step: one would throw those reads back and show the same map line twice.
     * While it grows it steepens the lens by [FRINGE_FROM] / ([FRINGE_GROWTH] * share) at most, little enough never to
     * fold it.
     */
    fun fringe(bend: Float, dispersion: Float): Float {
        val share = dispersion * GlassMaterial.DISPERSION_SPREAD
        val full = bend * share
        if (full < FRINGE_FROM) return 0f
        return full * min((1f - FRINGE_FROM / full) * (1f + FRINGE_FROM / (FRINGE_GROWTH * share * share)), 1f)
    }

    /** How much a pressed bar or pill magnifies at the contact: the read there moves this share towards the focus. */
    const val PRESS_BULGE = 0.18f

    /** The press left [t] half axes from its focus (the shader's `touch`): full there, gone smoothly at 1. */
    fun pressTouch(t: Float, press: Float): Float {
        val dome = max(1f - t * t, 0f)
        return press * dome * dome
    }

    /** Where a point [t] half axes from the focus reads the backdrop, in the same unit, along the same ray. */
    fun pressRead(t: Float, press: Float): Float = t * (1f - PRESS_BULGE * pressTouch(t, press))

    /** The share of the crisp map mixed into the frosted one [u] dp inside the edge (the shader's `sharp`). */
    fun edgeSharp(u: Float, m: GlassMaterial): Float {
        val e = 1f - (u / m.glowWidth).coerceIn(0f, 1f)
        return m.edgeSharp * if (m.sheet) e * e else e
    }

    /**
     * The crisp share under a press ([touch]) where it was [sharp] at rest: half the way to [GlassMaterial.pressSharp].
     */
    fun pressSharp(sharp: Float, m: GlassMaterial, touch: Float): Float = sharp + (m.pressSharp - sharp) * 0.5f * touch

    /** The most a press on night glass brightens a dark neighbourhood, as a share: nothing once it is toned. */
    const val PRESS_ROOM = 0.3f

    /** How far a press on night glass drives a pixel from its surroundings: by this share at most, up or down. */
    const val PRESS_DETAIL = 0.6f

    /**
     * What a press ([lift] = its touch) multiplies a pixel of a night bar or pill by, ahead of the peak limit: [l0] is
     * the pixel's luminance, [lm] its surroundings', [gain] the local toning. Always positive and rising with [l0].
     */
    fun pressLift(l0: Float, lm: Float, gain: Float, m: GlassMaterial, lift: Float): Float {
        val room = max(1f - lm * gain / m.lumLimit, 0f)
        return 1f + lift * (PRESS_ROOM * room * room + PRESS_DETAIL * (l0 - lm) / (l0 + lm + 1e-4f))
    }

    /**
     * The share of the press light the edge shows where the press is [touch] (night bars and pills: [lift] = [touch]).
     */
    fun edgePress(touch: Float, lift: Float): Float = touch + lift * (1f - touch)

    /**
     * The most the broad highlight and a full press add before the limits (the shader's `high`) for [m]. A night bar or
     * pill adds nothing for its press: [pressLift] takes its place.
     */
    fun mostHighlight(m: GlassMaterial, pressLight: Float): Float =
        m.sheen * 1.3f + pressLight * if (m.light) 0.35f else if (m.sheet) 0.12f else 0f

    /** [interiorSrgb] over a uniform backdrop, which is its own local average, without highlight or press. */
    fun interiorSrgb(rgb: FloatArray, m: GlassMaterial, out: FloatArray) =
        interiorSrgb(rgb, luma(rgb[0], rgb[1], rgb[2]), m, 0f, 0f, out)

    /**
     * The glass from the content's inset inwards (past the light zone): a backdrop pixel of linear colour [rgb] whose
     * surroundings have the linear luminance [lm]. Saturation, [high] (broad highlight and press), the local gain with
     * the detail it gives back, the press's [lift] (night bars and pills), the pixel limit, then the glass's own colour
     * at [sweep]. Returns sRGB into [out].
     */
    fun interiorSrgb(
        rgb: FloatArray,
        lm: Float,
        m: GlassMaterial,
        high: Float,
        sweep: Float,
        out: FloatArray,
        lift: Float = 0f,
    ) {
        val l0 = luma(rgb[0], rgb[1], rgb[2])
        val c = FloatArray(3) { max(l0 + (rgb[it] - l0) * m.saturation, 0f) }
        if (!m.light) {
            val gain = limitGain(lm, m.lumLimit, m.lumKnee)
            val back = 1f + m.detail * (1f - gain)
            val press = pressLift(l0, lm, gain, m, lift)
            val k = FloatArray(3) { max(lm + (c[it] - lm) * back, 0f) * gain * press + high }
            val peak = limitGain(luma(k[0], k[1], k[2]), m.lumPeak, m.lumPeakKnee)
            for (i in 0..2) out[i] = toSrgb(c[i] + (k[i] * peak - c[i]) * m.tone)
        } else {
            val im = 1f - toSrgb(lm)
            val gain = limitGain(im, 1f - m.lumLimit, m.lumKnee)
            val back = 1f + m.detail * (1f - gain)
            val k = FloatArray(3) { max(im + (1f - toSrgb(c[it]) - im) * back, 0f) * gain * (1f - high) }
            val peak = limitGain(luma(k[0], k[1], k[2]), 1f - m.lumPeak, m.lumPeakKnee)
            for (i in 0..2) {
                val raw = toSrgb(c[i])
                out[i] = raw + (1f - k[i] * peak - raw) * m.tone
            }
        }
        val lean = floatArrayOf(0.012f, 0.002f, -0.014f)
        for (i in 0..2) {
            val body = (((m.tint shr (16 - 8 * i)) and 0xFF) / 255f + sweep * lean[i]).coerceIn(0f, 1f)
            out[i] = (out[i] + (body - out[i]) * m.tintAlpha).coerceIn(0f, 1f)
        }
    }

    /** Relative luminance of an sRGB colour (WCAG). */
    fun relativeLuminance(srgb: FloatArray) = luma(toLinear(srgb[0]), toLinear(srgb[1]), toLinear(srgb[2]))

    /** WCAG contrast of ink [inkSrgb] at [inkAlpha] laid over the surface [surfaceSrgb]. */
    fun contrast(inkSrgb: FloatArray, inkAlpha: Float, surfaceSrgb: FloatArray): Float {
        val ink = FloatArray(3) { inkSrgb[it] * inkAlpha + surfaceSrgb[it] * (1f - inkAlpha) }
        val a = relativeLuminance(ink) + 0.05f
        val b = relativeLuminance(surfaceSrgb) + 0.05f
        return max(a, b) / min(a, b)
    }
}
