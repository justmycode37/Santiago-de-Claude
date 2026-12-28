package app.omniroute.santiago.board

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.journeys.LineColors
import app.omniroute.santiago.journeys.lineColors
import kante.v1.Line
import kante.v1.Mode
import kotlin.math.pow
import kotlin.math.roundToInt

// Exact 24×24 stroke glyphs and line-contrast helpers mirrored from
// apps/web/src/app/platforms.ts (GO_SVG, pf-pl-ic), src/app/board-widget.ts (ICON),
// apps/web/src/app/sheet.ts (KICON), and apps/web/src/line-colors.ts (edge / dedge / line / dline).

private const val EDGE_LIGHT_BG = 0xFFFFFF
private const val EDGE_DARK_BG = 0x16191E

private fun parseHexRgb(hex: String): Int = hex.removePrefix("#").toIntOrNull(16) ?: 0x5B6370

internal fun parseHexColor(hex: String): Color = Color(0xFF000000L or parseHexRgb(hex).toLong())

private fun rgbLuminance(rgb: Int): Double {
    fun linear(shift: Int): Double {
        val x = ((rgb shr shift) and 0xFF) / 255.0
        return if (x <= 0.03928) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)
    }
    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
}

private fun rgbContrast(a: Int, b: Int): Double {
    val la = rgbLuminance(a)
    val lb = rgbLuminance(b)
    return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
}

private fun mixHexRgb(a: Int, b: Int, fraction: Double): Color {
    fun ch(shift: Int): Int {
        val va = (a shr shift) and 0xFF
        val vb = (b shr shift) and 0xFF
        return (va + (vb - va) * fraction).roundToInt().coerceIn(0, 255)
    }
    return Color(ch(16), ch(8), ch(0))
}

/**
 * Matches `edge` / `dedge` in `apps/web/src/line-colors.ts`: returns an inset 1dp outline color only when a badge's
 * background would otherwise blend into the sheet surface (e.g. Zürich's white bus badges on light, or near-black
 * badges on dark).
 */
internal fun boardBadgeEdgeColor(colors: LineColors, isDark: Boolean): Color? {
    val bg = parseHexRgb(colors.bg)
    val fg = parseHexRgb(colors.fg)
    val needsEdge =
        if (isDark) {
            rgbContrast(bg, EDGE_DARK_BG) < 1.6
        } else {
            rgbContrast(bg, EDGE_LIGHT_BG) < 1.25
        }
    return if (needsEdge) mixHexRgb(bg, fg, 0.45) else null
}

/**
 * Matches `--Lbar` (`--ll` / `--ldl`) in `index.html` and `apps/web/src/line-colors.ts`: contrast-adjusted stroke color
 * for drawing a line's rail on light or dark sheets.
 */
internal fun boardLineStrokeColor(line: Line?, headsign: String, isDark: Boolean): Color {
    val colors = lineColors(line ?: Line.getDefaultInstance(), headsign)
    return parseHexColor(if (isDark) colors.dline else colors.line)
}

/**
 * Matches `chainIcon()` in `apps/web/src/app/sheet.ts`: named rail categories (`IC 8`, `S3`, `IR 15`) identify
 * themselves as trains; bare numbers (`9`, `12`, `31`) keep their mode icon when requested.
 */
internal fun showBoardModeIcon(line: Line?, label: String): Boolean {
    if (line == null) return false
    val isTrain = line.mode == Mode.MODE_RAIL || line.mode == Mode.MODE_RACK
    return !(isTrain && label.any { it.isLetter() })
}

internal object BoardIcons {
    private val ink = SolidColor(Color.Black)

    private fun strokeIcon(
        name: String,
        autoMirror: Boolean = false,
        build: ImageVector.Builder.() -> Unit,
    ): ImageVector =
        ImageVector.Builder(
                name = name,
                defaultWidth = 24.dp,
                defaultHeight = 24.dp,
                viewportWidth = 24f,
                viewportHeight = 24f,
                autoMirror = autoMirror,
            )
            .apply(build)
            .build()

    private fun ImageVector.Builder.strokePath(
        width: Float = 2f,
        block: PathBuilder.() -> Unit,
    ) {
        path(
            stroke = ink,
            strokeLineWidth = width,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
            pathBuilder = block,
        )
    }

    private fun ImageVector.Builder.fillStrokePath(
        width: Float = 2f,
        block: PathBuilder.() -> Unit,
    ) {
        path(
            fill = ink,
            stroke = ink,
            strokeLineWidth = width,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round,
            pathFillType = PathFillType.NonZero,
            pathBuilder = block,
        )
    }

    private fun PathBuilder.roundedRect(x: Float, y: Float, w: Float, h: Float, r: Float) {
        val rx = minOf(r, w / 2f, h / 2f)
        moveTo(x + rx, y)
        horizontalLineTo(x + w - rx)
        arcTo(rx, rx, 0f, false, true, x + w, y + rx)
        verticalLineTo(y + h - rx)
        arcTo(rx, rx, 0f, false, true, x + w - rx, y + h)
        horizontalLineTo(x + rx)
        arcTo(rx, rx, 0f, false, true, x, y + h - rx)
        verticalLineTo(y + rx)
        arcTo(rx, rx, 0f, false, true, x + rx, y)
        close()
    }

    private fun PathBuilder.circle(cx: Float, cy: Float, r: Float) {
        moveTo(cx - r, cy)
        arcTo(r, r, 0f, true, true, cx + r, cy)
        arcTo(r, r, 0f, true, true, cx - r, cy)
        close()
    }

    /** Matches `GO_SVG` in `apps/web/src/app/platforms.ts` (the turn-right directions arrow). */
    val Directions: ImageVector by lazy {
        strokeIcon("board_directions", autoMirror = true) {
            strokePath(width = 2.3f) {
                moveTo(5.5f, 20f)
                verticalLineTo(13.5f)
                arcTo(4f, 4f, 0f, false, true, 9.5f, 9.5f)
                horizontalLineTo(18.5f)
                moveTo(14.5f, 5.5f)
                lineTo(18.5f, 9.5f)
                lineTo(14.5f, 13.5f)
            }
        }
    }

    /** Matches `ICON` in `src/app/board-widget.ts` (3 widget tiles + plus). */
    val Widget: ImageVector by lazy {
        strokeIcon("board_widget") {
            strokePath(width = 2f) {
                roundedRect(3.5f, 3.5f, 7f, 7f, 1.5f)
                roundedRect(13.5f, 3.5f, 7f, 7f, 1.5f)
                roundedRect(3.5f, 13.5f, 7f, 7f, 1.5f)
                moveTo(17f, 13.5f)
                verticalLineTo(20.5f)
                moveTo(13.5f, 17f)
                horizontalLineTo(20.5f)
            }
        }
    }

    /** Matches `KICON.cube` in `apps/web/src/app/sheet.ts` (3D station / platform view). */
    val Cube: ImageVector by lazy {
        strokeIcon("board_cube") {
            strokePath(width = 2f) {
                moveTo(12f, 3f)
                lineTo(20f, 7.5f)
                verticalLineTo(16.5f)
                lineTo(12f, 21f)
                lineTo(4f, 16.5f)
                verticalLineTo(7.5f)
                close()
                moveTo(4f, 7.5f)
                lineTo(12f, 12f)
                lineTo(20f, 7.5f)
                moveTo(12f, 12f)
                verticalLineTo(21f)
            }
        }
    }

    /** Matches `.pf-pl-ic` / `KICON.alert` (warning triangle with exclamation dot). */
    val Alert: ImageVector by lazy {
        strokeIcon("board_alert") {
            strokePath(width = 2.1f) {
                moveTo(12f, 4f)
                lineTo(21.3f, 20f)
                horizontalLineTo(2.7f)
                close()
                moveTo(12f, 10f)
                verticalLineTo(14.5f)
            }
            strokePath(width = 2.6f) {
                moveTo(12f, 17.3f)
                horizontalLineTo(12.01f)
            }
        }
    }

    /** Matches `KICON.refresh` in `apps/web/src/app/sheet.ts`. */
    val Refresh: ImageVector by lazy {
        strokeIcon("board_refresh") {
            strokePath(width = 2f) {
                moveTo(19.5f, 12f)
                arcTo(7.5f, 7.5f, 0f, true, true, 17.1f, 6.5f)
                moveTo(19.5f, 4.5f)
                verticalLineTo(8.5f)
                horizontalLineTo(15.5f)
            }
        }
    }

    /** Matches `KICON.close` in `apps/web/src/app/sheet.ts`. */
    val Close: ImageVector by lazy {
        strokeIcon("board_close") {
            strokePath(width = 2.1f) {
                moveTo(6f, 6f)
                lineTo(18f, 18f)
                moveTo(18f, 6f)
                lineTo(6f, 18f)
            }
        }
    }

    /** Matches `KICON.check` in `apps/web/src/app/sheet.ts`. */
    val Check: ImageVector by lazy {
        strokeIcon("board_check") {
            strokePath(width = 2.3f) {
                moveTo(5f, 12.5f)
                lineTo(9.5f, 17f)
                lineTo(19f, 7f)
            }
        }
    }

    /** Matches `KICON.right` in `apps/web/src/app/sheet.ts`. */
    val Right: ImageVector by lazy {
        strokeIcon("board_right", autoMirror = true) {
            strokePath(width = 2.1f) {
                moveTo(9f, 5f)
                lineTo(16f, 12f)
                lineTo(9f, 19f)
            }
        }
    }

    /** Matches `KICON.clock` in `apps/web/src/app/sheet.ts`. */
    val Clock: ImageVector by lazy {
        strokeIcon("board_clock") {
            strokePath(width = 2f) {
                circle(12f, 12f, 8.5f)
                moveTo(12f, 7.5f)
                verticalLineTo(12f)
                lineTo(15f, 14f)
            }
        }
    }

    /** Matches `KICON.info` in `apps/web/src/app/sheet.ts`. */
    val Info: ImageVector by lazy {
        strokeIcon("board_info") {
            strokePath(width = 2f) {
                circle(12f, 12f, 8.5f)
                moveTo(12f, 11f)
                verticalLineTo(16.5f)
            }
            strokePath(width = 2.6f) {
                moveTo(12f, 7.7f)
                horizontalLineTo(12.01f)
            }
        }
    }

    /** Matches `KICON.bookmark` (outline). */
    val Bookmark: ImageVector by lazy {
        strokeIcon("board_bookmark") {
            strokePath(width = 2f) {
                moveTo(7f, 4f)
                horizontalLineTo(17f)
                verticalLineTo(20f)
                lineTo(12f, 16.2f)
                lineTo(7f, 20f)
                close()
            }
        }
    }

    /** Matches `.save-journey.on svg` (filled bookmark). */
    val BookmarkFilled: ImageVector by lazy {
        strokeIcon("board_bookmark_filled") {
            fillStrokePath(width = 2f) {
                moveTo(7f, 4f)
                horizontalLineTo(17f)
                verticalLineTo(20f)
                lineTo(12f, 16.2f)
                lineTo(7f, 20f)
                close()
            }
        }
    }

    /** Matches `KICON.rail` in `apps/web/src/app/sheet.ts`. */
    val Rail: ImageVector by lazy {
        strokeIcon("board_rail") {
            strokePath(width = 2f) {
                roundedRect(6f, 3f, 12f, 14f, 3.5f)
                moveTo(6f, 10.5f)
                horizontalLineTo(18f)
                moveTo(9f, 21f)
                lineTo(11f, 17f)
                moveTo(15f, 21f)
                lineTo(13f, 17f)
            }
            strokePath(width = 2.6f) {
                moveTo(9.5f, 13.8f)
                horizontalLineTo(9.51f)
                moveTo(14.5f, 13.8f)
                horizontalLineTo(14.51f)
            }
        }
    }

    /** Matches `KICON.tram` in `apps/web/src/app/sheet.ts`. */
    val Tram: ImageVector by lazy {
        strokeIcon("board_tram") {
            strokePath(width = 2f) {
                roundedRect(6f, 5.5f, 12f, 11.5f, 3f)
                moveTo(6f, 11.5f)
                horizontalLineTo(18f)
                moveTo(9.5f, 20.5f)
                lineTo(10.5f, 17f)
                moveTo(14.5f, 20.5f)
                lineTo(13.5f, 17f)
                moveTo(12f, 5.5f)
                verticalLineTo(3f)
                moveTo(9f, 3f)
                horizontalLineTo(15f)
            }
            strokePath(width = 2.6f) {
                moveTo(9.5f, 14.2f)
                horizontalLineTo(9.51f)
                moveTo(14.5f, 14.2f)
                horizontalLineTo(14.51f)
            }
        }
    }

    /** Matches `KICON.bus` in `apps/web/src/app/sheet.ts`. */
    val Bus: ImageVector by lazy {
        strokeIcon("board_bus") {
            strokePath(width = 2f) {
                roundedRect(5f, 4f, 14f, 13f, 3f)
                moveTo(5f, 11f)
                horizontalLineTo(19f)
                moveTo(8f, 17f)
                verticalLineTo(19.5f)
                moveTo(16f, 17f)
                verticalLineTo(19.5f)
            }
            strokePath(width = 2.6f) {
                moveTo(8.6f, 14f)
                horizontalLineTo(8.61f)
                moveTo(15.4f, 14f)
                horizontalLineTo(15.41f)
            }
        }
    }

    /** Matches `KICON.boat` in `apps/web/src/app/sheet.ts`. */
    val Boat: ImageVector by lazy {
        strokeIcon("board_boat") {
            strokePath(width = 2f) {
                moveTo(3f, 18.5f)
                curveTo(4.5f, 19.9f, 6f, 19.9f, 7.5f, 18.5f)
                curveTo(9f, 17.1f, 10.5f, 17.1f, 12f, 18.5f)
                curveTo(13.5f, 19.9f, 15f, 19.9f, 16.5f, 18.5f)
                curveTo(18f, 17.1f, 19.5f, 17.1f, 21f, 18.5f)
                moveTo(5.2f, 15f)
                lineTo(4.2f, 11f)
                horizontalLineTo(19.8f)
                lineTo(18.8f, 15f)
                moveTo(8f, 11f)
                verticalLineTo(6.5f)
                horizontalLineTo(16f)
                verticalLineTo(11f)
                moveTo(12f, 6.5f)
                verticalLineTo(4f)
            }
        }
    }

    /** Matches `KICON.cable` in `apps/web/src/app/sheet.ts`. */
    val Cable: ImageVector by lazy {
        strokeIcon("board_cable") {
            strokePath(width = 2f) {
                moveTo(3f, 5.5f)
                lineTo(21f, 3f)
                moveTo(12f, 4.3f)
                verticalLineTo(8f)
                roundedRect(7f, 8f, 10f, 10.5f, 2.5f)
                moveTo(7f, 13f)
                horizontalLineTo(17f)
            }
        }
    }

    /** Origin ring glyph for "Start here" (mirrors `.kj .od-ring`). */
    val OriginRing: ImageVector by lazy {
        strokeIcon("board_origin_ring") {
            strokePath(width = 3.2f) {
                circle(12f, 12f, 5.5f)
            }
        }
    }

    /** Navigation pointer for following a vehicle live on the map (mirrors `KICON.nav`). */
    val Follow: ImageVector by lazy {
        strokeIcon("board_follow", autoMirror = true) {
            fillStrokePath(width = 1.9f) {
                moveTo(12f, 3.5f)
                lineTo(18.5f, 19.5f)
                lineTo(12f, 15.8f)
                lineTo(5.5f, 19.5f)
                close()
            }
        }
    }

    /** Disconnected signal glyph for offline departure/trip states. */
    val Offline: ImageVector by lazy {
        strokeIcon("board_offline") {
            strokePath(width = 2f) {
                moveTo(4f, 4f)
                lineTo(20f, 20f)
                moveTo(3.5f, 9f)
                curveTo(6.2f, 6.8f, 9.2f, 5.8f, 12f, 5.8f)
                curveTo(15.2f, 5.8f, 18.2f, 7f, 20.5f, 9f)
                moveTo(6.8f, 12.5f)
                curveTo(8.3f, 11.3f, 10.1f, 10.6f, 12f, 10.6f)
                curveTo(13.9f, 10.6f, 15.7f, 11.3f, 17.2f, 12.5f)
            }
            strokePath(width = 2.6f) {
                moveTo(12f, 17.5f)
                horizontalLineTo(12.01f)
            }
        }
    }

    fun forMode(mode: Mode?): ImageVector =
        when (mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> Rail
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> Tram
            Mode.MODE_BOAT -> Boat
            Mode.MODE_CABLEWAY,
            Mode.MODE_FUNICULAR,
            Mode.MODE_LIFT -> Cable
            else -> Bus
        }
}
