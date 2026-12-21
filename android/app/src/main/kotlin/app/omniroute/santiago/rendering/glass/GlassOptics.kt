package app.omniroute.santiago.rendering.glass

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * The composite shader's maths on the CPU, line for line, so its legibility and shape can be checked without a GPU.
 * Colours are linear light unless a name says sRGB.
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
            n[0] = qx / l * sx; n[1] = qy / l * sy
        } else if (qx > qy) {
            n[0] = sx; n[1] = 0f
        } else {
            n[0] = 0f; n[1] = sy
        }
        val mx = max(qx, 0f)
        val my = max(qy, 0f)
        return sqrt(mx * mx + my * my) + min(max(qx, qy), 0f) - r
    }

    /**
     * The glass deep inside the bevel (no sharp rim, no clear edge, no rim light) over a uniform backdrop of linear
     * colour [rgb]: saturation, adaptive toning, sRGB encoding, then the tint. Returns sRGB into [out].
     */
    fun interiorSrgb(rgb: FloatArray, m: GlassMaterial, out: FloatArray) {
        val l0 = luma(rgb[0], rgb[1], rgb[2])
        val c = FloatArray(3) { max(l0 + (rgb[it] - l0) * m.saturation, 0f) }
        val raw = c.copyOf()
        if (m.tone > 0.001f) {
            val lm = l0 // a uniform backdrop is its own local average
            if (!m.light) {
                val gain = limitGain(lm, m.lumLimit, m.lumKnee)
                for (i in 0..2) c[i] *= gain
                val peak = limitGain(luma(c[0], c[1], c[2]), m.lumPeak, m.lumPeakKnee)
                for (i in 0..2) c[i] *= peak
            } else {
                val im = 1f - lm
                val gain = limitGain(im, 1f - m.lumLimit, m.lumKnee)
                val inv = FloatArray(3) { (1f - c[it]).coerceIn(0f, 1f) * gain }
                val peak = limitGain(luma(inv[0], inv[1], inv[2]), 1f - m.lumPeak, m.lumPeakKnee)
                for (i in 0..2) c[i] = 1f - inv[i] * peak
            }
            for (i in 0..2) c[i] = raw[i] + (c[i] - raw[i]) * m.tone
        }
        val tint = floatArrayOf(((m.tint shr 16) and 0xFF) / 255f, ((m.tint shr 8) and 0xFF) / 255f, (m.tint and 0xFF) / 255f)
        for (i in 0..2) out[i] = toSrgb(c[i]) * (1f - m.tintAlpha) + tint[i] * m.tintAlpha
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
