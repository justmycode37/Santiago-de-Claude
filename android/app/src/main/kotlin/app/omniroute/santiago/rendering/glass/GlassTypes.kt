package app.omniroute.santiago.rendering.glass

/** What a glass surface is. It picks the optics: BAR and PILL bend at the edge like the bar, CARD bends like a sheet. */
internal enum class GlassKind { BAR, CARD, PILL }

/**
 * One glass surface for one frame, as an immutable snapshot handed to [GlassRenderer] on the render thread.
 *
 * [left] and [top] are physical pixels from the MapView viewport's top-left corner (y grows down), [width], [height]
 * and [radius] are physical pixels too, [density] is physical pixels per dp (the material's dp sizes are multiplied by
 * it). [alpha] fades the whole surface with its shadow, [press] (0..1) is the pressed-state light of the surface.
 * The renderer draws exactly this rectangle: the geometry is the caller's, only the corner radius is limited to half
 * the shorter side.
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
)

/**
 * Theme and the two optical multipliers of the spec (`[glass] blur` and `[glass] tint`). [light] picks the light
 * material (for dark ink), otherwise the dark one (for white ink). The defaults are the spec's `Preset::Mix`, the
 * darker, fully toned variant that keeps 78% white text at about 6:1 even over a white map.
 *
 * [keepTone] keeps the material's full legibility toning when [tintScale] is below 1 (the spec scales it down with
 * the tint). The toning is adaptive: it does nothing below its knee, so a dark map stays as clear as the scaled tint
 * makes it and only bright tiles are brought down to the readable range.
 */
internal data class GlassStyle(
    val light: Boolean = false,
    val blurScale: Float = 1f,
    val tintScale: Float = 1f,
    val keepTone: Boolean = false,
) {
    companion object {
        val DARK = GlassStyle()
        val LIGHT = GlassStyle(light = true)
        /** The spec's "Live Desktop Clear-Dark": crisper and more transparent, toned at 0.75 as the spec scales it. */
        val CLEAR_DARK = GlassStyle(blurScale = 0.4f, tintScale = 0.75f)
        /**
         * What the map draws: Clear-Dark's blur (1.4 dp bars and pills, 3.2 dp cards), tint and saturation, with the
         * full adaptive toning. Plain 0.75 toning lets white tiles through to about 2.9:1 for 78% white text; full
         * toning keeps about 6:1 over any tile and leaves dark ones alone.
         */
        val LIVE = GlassStyle(blurScale = 0.4f, tintScale = 0.75f, keepTone = true)
    }
}
