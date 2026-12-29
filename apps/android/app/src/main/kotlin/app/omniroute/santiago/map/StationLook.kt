package app.omniroute.santiago.map

import kotlin.math.roundToInt

internal fun ramp(value: Double, low: Double, high: Double): Float {
    val x = ((value - low) / (high - low)).coerceIn(0.0, 1.0)
    return (x * x * (3.0 - 2.0 * x)).toFloat()
}

/** Smooth arrival fade-in (260 ms) for stations loaded while already tilted; instant when animators are off. */
internal fun arrivalFade(elapsedMs: Long, animate: Boolean): Float {
    if (!animate) return 1f
    if (elapsedMs <= 0L) return 0f
    val t = (elapsedMs.toDouble() / STATION_ARRIVAL_MS).coerceIn(0.0, 1.0)
    return (t * t * (3.0 - 2.0 * t)).toFloat()
}

internal const val STATION_ARRIVAL_MS = 260.0

/**
 * Per-frame tilt and zoom fades matching `src/app/ghost-layer.ts`: shell/glass lead (5..20°), then floors (14..30°),
 * links (18..36°), rooms (24..42°), and columns (26..44°). Fine interior kinds are gated by `FINE_ZOOM` (15.5..16.5),
 * and all glass strokes thin out at lower zoom so outlines stay separated on mobile screens.
 */
internal class StationFades {
    var shell = 0f
        private set

    var ridge = 0f
        private set

    var floor = 0f
        private set

    var link = 0f
        private set

    var room = 0f
        private set

    var column = 0f
        private set

    var thin = 1f
        private set

    fun update(zoom: Double, pitch: Double, hasRoute: Boolean, arrival: Float = 1f) {
        val blend = ramp(zoom, 14.3, 15.3) * arrival.coerceIn(0f, 1f) * if (hasRoute) 0.62f else 1f
        val zoomDetail = ramp(zoom, 15.0, 16.5)
        val fineZoom = ramp(zoom, 15.5, 16.5)
        shell = ramp(pitch, 5.0, 20.0) * blend
        ridge = shell * (0.4f + 0.6f * zoomDetail)
        floor = ramp(pitch, 14.0, 30.0) * blend
        link = ramp(pitch, 18.0, 36.0) * fineZoom * blend
        room = ramp(pitch, 24.0, 42.0) * fineZoom * blend
        column = ramp(pitch, 26.0, 44.0) * fineZoom * blend
        thin = 0.55f + 0.45f * zoomDetail
    }
}

/** Pure-Kotlin palette and shading constants matching `LOOKS` in `src/app/ghost-layer.ts`. */
internal object StationLook {
    const val SHELL_WIDTH = 1.6f
    const val RIDGE_WIDTH = 0.95f
    const val FLOOR_WIDTH = 0.95f
    const val LINK_WIDTH = 1.35f
    const val ROOM_WIDTH = 0.7f
    const val COLUMN_WIDTH = 0.7f

    class Palette(
        val shellColor: Int,
        val shellAlpha: Float,
        val ridgeColor: Int,
        val ridgeAlpha: Float,
        val floorColor: Int,
        val floorAlpha: Float,
        val linkColor: Int,
        val linkAlpha: Float,
        val roomColor: Int,
        val roomAlpha: Float,
        val columnColor: Int,
        val columnAlpha: Float,
        val plateColor: Int,
        val plateAlpha: Float,
        val maxGlassAlpha: Float,
        val shades: IntArray,
    )

    val darkAbove =
        Palette(
            shellColor = 0xffc8ebff.toInt(),
            shellAlpha = 0.88f,
            ridgeColor = 0xffbee4ff.toInt(),
            ridgeAlpha = 0.54f,
            floorColor = 0xff96c3ff.toInt(),
            floorAlpha = 0.40f,
            linkColor = 0xff78ebdc.toInt(),
            linkAlpha = 0.55f,
            roomColor = 0xffa0c3f0.toInt(),
            roomAlpha = 0.30f,
            columnColor = 0xffaacdfa.toInt(),
            columnAlpha = 0.30f,
            plateColor = 0xff96beff.toInt(),
            plateAlpha = 0.06f,
            maxGlassAlpha = 0.24f,
            shades = buildShades(150, 200, 255, wallAlpha = 0.17, roofAlpha = 0.20, maxGlass = 0.24),
        )

    val darkUnder =
        Palette(
            shellColor = 0xffbeafff.toInt(),
            shellAlpha = 0.80f,
            ridgeColor = 0xffb9aaff.toInt(),
            ridgeAlpha = 0.46f,
            floorColor = 0xffaa9bff.toInt(),
            floorAlpha = 0.45f,
            linkColor = 0xff78ebdc.toInt(),
            linkAlpha = 0.50f,
            roomColor = 0xffaaa0fa.toInt(),
            roomAlpha = 0.28f,
            columnColor = 0xffafa5fa.toInt(),
            columnAlpha = 0.28f,
            plateColor = 0xffaa9bff.toInt(),
            plateAlpha = 0.08f,
            maxGlassAlpha = 0.14f,
            shades = buildShades(170, 160, 255, wallAlpha = 0.12, roofAlpha = 0.14, maxGlass = 0.14),
        )

    val lightAbove =
        Palette(
            shellColor = 0xff101014.toInt(),
            shellAlpha = 0.94f,
            ridgeColor = 0xff121218.toInt(),
            ridgeAlpha = 0.70f,
            floorColor = 0xff282830.toInt(),
            floorAlpha = 0.50f,
            linkColor = 0xff1c1c24.toInt(),
            linkAlpha = 0.62f,
            roomColor = 0xff2d2d37.toInt(),
            roomAlpha = 0.40f,
            columnColor = 0xff282832.toInt(),
            columnAlpha = 0.44f,
            plateColor = 0xff1e1e28.toInt(),
            plateAlpha = 0.08f,
            maxGlassAlpha = 0.19f,
            shades = buildShades(20, 20, 26, wallAlpha = 0.12, roofAlpha = 0.16, maxGlass = 0.19),
        )

    val lightUnder =
        Palette(
            shellColor = 0xff464654.toInt(),
            shellAlpha = 0.80f,
            ridgeColor = 0xff464654.toInt(),
            ridgeAlpha = 0.48f,
            floorColor = 0xff50505f.toInt(),
            floorAlpha = 0.55f,
            linkColor = 0xff3c3c4b.toInt(),
            linkAlpha = 0.55f,
            roomColor = 0xff585866.toInt(),
            roomAlpha = 0.36f,
            columnColor = 0xff50505f.toInt(),
            columnAlpha = 0.38f,
            plateColor = 0xff464658.toInt(),
            plateAlpha = 0.10f,
            maxGlassAlpha = 0.12f,
            shades = buildShades(60, 60, 75, wallAlpha = 0.10, roofAlpha = 0.12, maxGlass = 0.12),
        )

    val DARK_VEIL_COLOR = 0xff465276.toInt()
    val LIGHT_VEIL_COLOR = 0xffffffff.toInt()
    // Three concentric softness bands combine to ~0.42 (dark) / ~0.45 (light) inside the veil.
    val DARK_VEIL_BANDS = floatArrayOf(0.12f, 0.16f, 0.22f)
    val LIGHT_VEIL_BANDS = floatArrayOf(0.13f, 0.17f, 0.24f)

    fun palette(dark: Boolean, under: Boolean): Palette =
        when {
            dark && under -> darkUnder
            dark -> darkAbove
            under -> lightUnder
            else -> lightAbove
        }

    private fun packArgb(a: Int, r: Int, g: Int, b: Int): Int =
        ((a and 0xff) shl 24) or ((r and 0xff) shl 16) or ((g and 0xff) shl 8) or (b and 0xff)

    private fun buildShades(
        r: Int,
        g: Int,
        b: Int,
        wallAlpha: Double,
        roofAlpha: Double,
        maxGlass: Double,
    ): IntArray =
        IntArray(512) { code ->
            val light = (code and 255) / 255.0
            val roof = code >= 256
            fun mix(channel: Int) = (channel * (0.55 + 0.10 * light) + 89.25 * light).roundToInt().coerceIn(0, 255)
            val rawAlpha = (if (roof) roofAlpha else wallAlpha) * (0.7 + 0.7 * light)
            val relAlpha = ((rawAlpha / maxGlass).coerceIn(0.0, 1.0) * 255.0).roundToInt()
            packArgb(relAlpha, mix(r), mix(g), mix(b))
        }
}
