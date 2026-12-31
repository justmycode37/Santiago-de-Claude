package app.omniroute.santiago.map

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Mode
import kotlin.math.max
import org.json.JSONObject

/**
 * Vehicle mode pictograms matching src/app/sprites.ts (VEHICLE_GLYPH & vehicleGlyph()). Every glyph lives on the web's
 * 24×24 coordinate grid so a train stands on a rail, a bus on wheels, and a tram hangs from its pantograph—distinct
 * even at 12 dp.
 */
internal enum class VehicleGlyph {
    RAIL,
    TRAM,
    BUS,
    BOAT,
    CABLE,
    FUNICULAR,
}

internal fun vehicleGlyph(mode: Mode): VehicleGlyph =
    when (mode) {
        Mode.MODE_RAIL,
        Mode.MODE_RACK -> VehicleGlyph.RAIL
        Mode.MODE_TRAM,
        Mode.MODE_METRO -> VehicleGlyph.TRAM
        Mode.MODE_BOAT -> VehicleGlyph.BOAT
        Mode.MODE_CABLEWAY,
        Mode.MODE_LIFT -> VehicleGlyph.CABLE
        Mode.MODE_FUNICULAR -> VehicleGlyph.FUNICULAR
        else -> VehicleGlyph.BUS
    }

internal data class VehicleBadgeKey(
    val glyph: VehicleGlyph,
    val bg: Int,
    val fg: Int,
    val label: String,
    val extra: Boolean,
    val dark: Boolean,
)

/** The badge's measures. */
internal object VehicleGlyphMetrics {
    const val BADGE_HEIGHT_DP = 26f
    const val GLYPH_SIZE_DP = 18f
    const val BADGE_MARGIN_DP = 4f
    const val RIM_NORMAL_DP = 1.5f
    const val RIM_EXTRA_DP = 2.2f
    const val LABEL_FONT_DP = 14f

    const val SHADOW_COLOR = 0x59080a0e // rgba(8,10,14,.35)
    const val SHADOW_BLUR_DP = 3f
    const val SHADOW_OFFSET_Y_DP = 1f

    fun rimColor(bg: Int, fg: Int, extra: Boolean, dark: Boolean): Int {
        val input =
            JSONObject().put("bg", bg and 0xffffff).put("fg", fg and 0xffffff).put("extra", extra).put("dark", dark)
        return (Rules.ask(RuleName.LINE, JSONObject().put("rim", input)) as Number).toInt() or 0xff000000.toInt()
    }

    fun rimWidthDp(extra: Boolean): Float = if (extra) RIM_EXTRA_DP else RIM_NORMAL_DP

    /** Pill width in dp (excluding outer margin), matching src/app/sprites.ts line 74. */
    fun badgeWidthDp(labelWidthDp: Float, hasLabel: Boolean): Float =
        if (hasLabel) max(BADGE_HEIGHT_DP, 5f + GLYPH_SIZE_DP + 4f + labelWidthDp + 9f) else BADGE_HEIGHT_DP
}

/**
 * Prebuilt 24×24 paths matching src/app/sprites.ts VEHICLE_GLYPH. Must be read only while holding [VehicleGlyphCache]'s
 * raster lock so Skia's internal path caches are never accessed concurrently across threads.
 */
internal object VehicleGlyphPaths {
    private val railMain =
        Path().apply {
            // M8 2.5h8a4 4 0 0 1 4 4V15a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6.5a4 4 0 0 1 4-4z
            moveTo(8f, 2.5f)
            lineTo(16f, 2.5f)
            arcTo(12f, 2.5f, 20f, 10.5f, -90f, 90f, false)
            lineTo(20f, 15f)
            arcTo(16f, 13f, 20f, 17f, 0f, 90f, false)
            lineTo(6f, 17f)
            arcTo(4f, 13f, 8f, 17f, 90f, 90f, false)
            lineTo(4f, 6.5f)
            arcTo(4f, 2.5f, 12f, 10.5f, 180f, 90f, false)
            close()
            // M4 10h16M8 17l-2 3M16 17l2 3
            moveTo(4f, 10f)
            lineTo(20f, 10f)
            moveTo(8f, 17f)
            lineTo(6f, 20f)
            moveTo(16f, 17f)
            lineTo(18f, 20f)
        }
    private val railTrack =
        Path().apply {
            // M3 21h18 (stroke-width 2.4)
            moveTo(3f, 21f)
            lineTo(21f, 21f)
        }

    private val tramMain =
        Path().apply {
            // <rect x="6" y="5.5" width="12" height="11.5" rx="3"/>
            addRoundRect(6f, 5.5f, 18f, 17f, 3f, 3f, Path.Direction.CW)
            // M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6
            moveTo(6f, 11.5f)
            lineTo(18f, 11.5f)
            moveTo(9.5f, 20.5f)
            lineTo(10.5f, 17f)
            moveTo(14.5f, 20.5f)
            lineTo(13.5f, 17f)
            moveTo(12f, 5.5f)
            lineTo(12f, 3f)
            moveTo(9f, 3f)
            lineTo(15f, 3f)
        }

    private val busMain =
        Path().apply {
            // <rect x="5" y="3.5" width="14" height="13.5" rx="2.5"/>
            addRoundRect(5f, 3.5f, 19f, 17f, 2.5f, 2.5f, Path.Direction.CW)
            // M5 10.5h14M3 6v3.5M21 6v3.5
            moveTo(5f, 10.5f)
            lineTo(19f, 10.5f)
            moveTo(3f, 6f)
            lineTo(3f, 9.5f)
            moveTo(21f, 6f)
            lineTo(21f, 9.5f)
        }

    private val boatMain =
        Path().apply {
            // M3 18.5c1.5 1.4 3 1.4 4.5 0s3-1.4 4.5 0 3 1.4 4.5 0 3-1.4 4.5 0
            moveTo(3f, 18.5f)
            rCubicTo(1.5f, 1.4f, 3f, 1.4f, 4.5f, 0f)
            rCubicTo(1.5f, -1.4f, 3f, -1.4f, 4.5f, 0f)
            rCubicTo(1.5f, 1.4f, 3f, 1.4f, 4.5f, 0f)
            rCubicTo(1.5f, -1.4f, 3f, -1.4f, 4.5f, 0f)
            // M5.2 15l-1-4h15.6l-1 4M8 11V6.5h8V11M12 6.5V4
            moveTo(5.2f, 15f)
            lineTo(4.2f, 11f)
            lineTo(19.8f, 11f)
            lineTo(18.8f, 15f)
            moveTo(8f, 11f)
            lineTo(8f, 6.5f)
            lineTo(16f, 6.5f)
            lineTo(16f, 11f)
            moveTo(12f, 6.5f)
            lineTo(12f, 4f)
        }

    private val cableMain =
        Path().apply {
            // M3 5.5l18-2.5M12 4.3V8
            moveTo(3f, 5.5f)
            lineTo(21f, 3f)
            moveTo(12f, 4.3f)
            lineTo(12f, 8f)
            // <rect x="7" y="8" width="10" height="10.5" rx="2.5"/>
            addRoundRect(7f, 8f, 17f, 18.5f, 2.5f, 2.5f, Path.Direction.CW)
            // M7 13h10
            moveTo(7f, 13f)
            lineTo(17f, 13f)
        }

    private val funicularMain =
        Path().apply {
            // M3 20.5L21 9.5
            moveTo(3f, 20.5f)
            lineTo(21f, 9.5f)
            // M6.5 16.6V11l9-5.5v5.6
            moveTo(6.5f, 16.6f)
            lineTo(6.5f, 11f)
            lineTo(15.5f, 5.5f)
            lineTo(15.5f, 11.1f)
            // M6.5 13.4l9-5.5
            moveTo(6.5f, 13.4f)
            lineTo(15.5f, 7.9f)
        }

    /** Draw [glyph] on the current 24×24 canvas transform using reused [stroke] and [fill] paints. */
    fun draw(canvas: Canvas, glyph: VehicleGlyph, fg: Int, stroke: Paint, fill: Paint) {
        stroke.style = Paint.Style.STROKE
        stroke.color = fg
        stroke.strokeCap = Paint.Cap.ROUND
        stroke.strokeJoin = Paint.Join.ROUND
        stroke.strokeWidth = 2.2f
        fill.style = Paint.Style.FILL
        fill.color = fg
        when (glyph) {
            VehicleGlyph.RAIL -> {
                canvas.drawPath(railMain, stroke)
                stroke.strokeWidth = 2.4f
                canvas.drawPath(railTrack, stroke)
                canvas.drawCircle(8.6f, 13.6f, 1.3f, fill)
                canvas.drawCircle(15.4f, 13.6f, 1.3f, fill)
            }
            VehicleGlyph.TRAM -> {
                canvas.drawPath(tramMain, stroke)
                canvas.drawCircle(9.5f, 14.2f, 1.3f, fill)
                canvas.drawCircle(14.5f, 14.2f, 1.3f, fill)
            }
            VehicleGlyph.BUS -> {
                canvas.drawPath(busMain, stroke)
                canvas.drawCircle(8.2f, 19f, 1.9f, fill)
                canvas.drawCircle(15.8f, 19f, 1.9f, fill)
                canvas.drawCircle(8.6f, 13.8f, 1.3f, fill)
                canvas.drawCircle(15.4f, 13.8f, 1.3f, fill)
            }
            VehicleGlyph.BOAT -> canvas.drawPath(boatMain, stroke)
            VehicleGlyph.CABLE -> canvas.drawPath(cableMain, stroke)
            VehicleGlyph.FUNICULAR -> canvas.drawPath(funicularMain, stroke)
        }
    }
}
