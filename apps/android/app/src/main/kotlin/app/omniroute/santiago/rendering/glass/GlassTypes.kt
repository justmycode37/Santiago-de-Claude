package app.omniroute.santiago.rendering.glass

/**
 * What a glass surface is. It picks the optics: BAR and PILL bend at the edge like the bar, CARD bends like a sheet.
 */
internal enum class GlassKind {
    BAR,
    CARD,
    PILL,
}

/**
 * One glass surface for one frame, as an immutable snapshot handed to [GlassRenderer] on the render thread.
 *
 * [left] and [top] are physical pixels from the MapView viewport's top-left corner (y grows down), [width], [height]
 * and [radius] are physical pixels too, [density] is physical pixels per dp (the material's dp sizes are multiplied by
 * it). [alpha] fades the whole surface with its shadow, [press] (0..1) is how far the surface is pressed: a card lights
 * up as a whole, a bar or pill bulges and lights up around the contact at [focusX], [focusY], shares (0..1) of its
 * width from the left and of its height from the top. The renderer draws exactly this rectangle: the geometry is the
 * caller's, only the corner radius is limited to half the shorter side.
 */
internal data class GlassRegion(
    val left: Float,
    val top: Float,
    val width: Float,
    val height: Float,
    val radius: Float,
    val density: Float,
    val kind: GlassKind,
    val alpha: Float = 1f,
    val press: Float = 0f,
    val focusX: Float = 0.5f,
    val focusY: Float = 0.5f,
)

/** [v] within 0..1, or the middle when it is not finite. */
internal fun unitOrHalf(v: Float) = if (v.isFinite()) v.coerceIn(0f, 1f) else 0.5f

/**
 * The three sliders of the live glass, each 0..1 with 0.5 as the designed look (see [GlassMaterial.liquid]). [frost]:
 * how soft the map behind the glass is, from nearly clear to a deep blur. [tint]: how much of its own colour the glass
 * has. [depth]: how thick it is, which sets the lens, the shading and the light on its edge together.
 */
internal data class GlassTuning(val frost: Float = 0.5f, val tint: Float = 0.5f, val depth: Float = 0.5f)

/**
 * What the glass is made of. [light] is the pearl day glass for dark ink, otherwise the clear night glass for white
 * ink. With a [tuning] the material is the live one, [GlassMaterial.liquid]; every surface the map draws has one.
 *
 * Without a [tuning] it is the BetterTaskbar spec's `Preset::Mix` scaled by its two multipliers ([blurScale] and
 * [tintScale]), kept as the reference the live glass is measured against. [keepTone] then keeps the full legibility
 * toning when [tintScale] is below 1 (the spec scales it down with the tint).
 */
internal data class GlassStyle(
    val light: Boolean = false,
    val blurScale: Float = 1f,
    val tintScale: Float = 1f,
    val keepTone: Boolean = false,
    val tuning: GlassTuning? = null,
) {
    companion object {
        val DARK = GlassStyle()
        val LIGHT = GlassStyle(light = true)
        /** The spec's "Live Desktop Clear-Dark": crisper and more transparent, toned at 0.75 as the spec scales it. */
        val CLEAR_DARK = GlassStyle(blurScale = 0.4f, tintScale = 0.75f)

        /** The live glass with the user's sliders. Out-of-range values are clamped, a non-finite one counts as 0.5. */
        fun adjusted(light: Boolean, frost: Float = 0.5f, tint: Float = 0.5f, depth: Float = 0.5f): GlassStyle =
            GlassStyle(light = light, tuning = GlassTuning(unitOrHalf(frost), unitOrHalf(tint), unitOrHalf(depth)))

        /** The live night glass as designed: what the map draws unless it is told otherwise. */
        val LIVE = adjusted(light = false)
        /** The live day glass as designed. */
        val LIVE_LIGHT = adjusted(light = true)
    }
}
