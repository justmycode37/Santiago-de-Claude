package app.omniroute.santiago.journeys

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.rememberReducedMotion
import kante.v1.Mode
import kotlin.math.pow
import kotlin.math.roundToInt

// Exact mobile web .kj sheet palette, easing curves and KICON glyphs (index.html, apps/web/src/app/sheet.ts).

internal val KjEase: Easing = CubicBezierEasing(0.2f, 0.8f, 0.2f, 1f)
internal val KjSpring: Easing = CubicBezierEasing(0.32f, 0.72f, 0f, 1f)

@Immutable
internal data class KjColors(
    val dark: Boolean,
    val surface: Color,
    val card: Color,
    val tonal: Color,
    val tonal2: Color,
    val ink: Color,
    val ink2: Color,
    val ink3: Color,
    val line: Color,
    val dot: Color,
    val brand: Color,
    val onBrand: Color,
    val brandTint: Color,
    val navy: Color,
    val accentInk: Color,
    val alarm: Color,
    val alarmBg: Color,
    val warn: Color,
    val warnBg: Color,
    val ok: Color,
    val okBg: Color,
    val out: Color,
    val outInk: Color,
)

private val KjLight =
    KjColors(
        dark = false,
        surface = Color(0xFFFFFFFF),
        card = Color(0xFFF4F5F7),
        tonal = Color(0xFFECEEF2),
        tonal2 = Color(0xFFDFE2E8),
        ink = Color(0xFF14161A),
        ink2 = Color(0xFF4A515C),
        ink3 = Color(0xFF68707D),
        line = Color(0xFFE0E3E9),
        dot = Color(0xFFA3A9B4),
        brand = Color(0xFFFFD34B),
        onBrand = Color(0xFF344D77),
        brandTint = Color(0xFFFFF2C9),
        navy = Color(0xFF344D77),
        accentInk = Color(0xFF344D77),
        alarm = Color(0xFFA8456B),
        alarmBg = Color(0xFFF7EAEF),
        warn = Color(0xFFA64826),
        warnBg = Color(0xFFFFEAE3),
        ok = Color(0xFF344D77),
        okBg = Color(0xFFE9EBF0),
        out = Color(0xFF86A9D6),
        outInk = Color(0xFF344D77),
    )

private val KjDark =
    KjColors(
        dark = true,
        surface = Color(0xFF16191E),
        card = Color(0xFF252932),
        tonal = Color(0xFF2E333E),
        tonal2 = Color(0xFF3A404D),
        ink = Color(0xFFF2F3F5),
        ink2 = Color(0xFFC0C6D0),
        ink3 = Color(0xFF969DA9),
        line = Color(0xFF333945),
        dot = Color(0xFF68707D),
        brand = Color(0xFFFFD34B),
        onBrand = Color(0xFF24395C),
        brandTint = Color(0xFF4E4629),
        navy = Color(0xFF4A6AA3),
        accentInk = Color(0xFFA6BCE3),
        alarm = Color(0xFFE691B2),
        alarmBg = Color(0xFF442836),
        warn = Color(0xFFFF7D50),
        warnBg = Color(0xFF472C24),
        ok = Color(0xFFA6BCE3),
        okBg = Color(0xFF2A3952),
        out = Color(0xFF6F8FC0),
        outInk = Color(0xFFA6BCE3),
    )

/**
 * Uses the host sheet's surface so there is never a seam below the shell handle, while matching every `.kj` card, tonal
 * control, ink, border and Swiss accent token verbatim.
 */
@Composable
internal fun kjColors(): KjColors {
    val hostSurface = MaterialTheme.colorScheme.surface
    val dark = hostSurface.luminance() < 0.4f
    val base = if (dark) KjDark else KjLight
    return remember(dark, hostSurface) { base.copy(surface = hostSurface) }
}

/** Honors both Compose `LocalReducedMotion` and Android's "Remove animations" setting. */
@Composable internal fun reduceJourneyMotion(): Boolean = LocalInspectionMode.current || rememberReducedMotion()

// ---- Badge edge contrast matching apps/web/src/line-colors.ts (`--le` / `--lde`) ----

private const val EDGE_WHITE = 0xFFFFFF
private const val EDGE_NIGHT = 0x16191E

private fun parseRgb(hex: String): Int = hex.removePrefix("#").toIntOrNull(16) ?: 0x5B6370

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

private fun mixRgb(a: Int, b: Int, fraction: Double): Color {
    fun ch(shift: Int): Int {
        val va = (a shr shift) and 0xFF
        val vb = (b shr shift) and 0xFF
        return (va + (vb - va) * fraction).roundToInt().coerceIn(0, 255)
    }
    return Color(ch(16), ch(8), ch(0))
}

/**
 * Matches `edge` / `dedge` in `apps/web/src/line-colors.ts`: returns an inset outline only when a badge's background
 * would otherwise blend into the sheet surface (e.g. Zürich's white bus badges on light, or near-black badges on dark).
 */
internal fun badgeEdgeColor(colors: LineColors, dark: Boolean): Color? {
    val bg = parseRgb(colors.bg)
    val fg = parseRgb(colors.fg)
    val needsEdge = if (dark) rgbContrast(bg, EDGE_NIGHT) < 1.6 else rgbContrast(bg, EDGE_WHITE) < 1.25
    return if (needsEdge) mixRgb(bg, fg, 0.45) else null
}

/**
 * Matches `chainIcon()` in `apps/web/src/app/sheet.ts`: named train categories (`IC 8`, `S3`, `IR 15`) already identify
 * themselves as trains; bare numbers (`9`, `12`, `M2`) keep their mode glyph.
 */
internal fun showChainModeIcon(line: kante.v1.Line, label: String): Boolean {
    val isTrain = line.mode == Mode.MODE_RAIL || line.mode == Mode.MODE_RACK
    return !(isTrain && label.any { it.isLetter() })
}

// ---- Exact KICON 24×24 vector set from apps/web/src/app/sheet.ts ----

internal object KIcons {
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

    val Back: ImageVector by lazy {
        strokeIcon("k_back", autoMirror = true) {
            strokePath {
                moveTo(19f, 12f)
                horizontalLineTo(5f)
                moveTo(11f, 6f)
                lineTo(5f, 12f)
                lineTo(11f, 18f)
            }
        }
    }

    val Close: ImageVector by lazy {
        strokeIcon("k_close") {
            strokePath {
                moveTo(6f, 6f)
                lineTo(18f, 18f)
                moveTo(18f, 6f)
                lineTo(6f, 18f)
            }
        }
    }

    val Nav: ImageVector by lazy {
        strokeIcon("k_nav") {
            fillStrokePath {
                moveTo(12f, 3f)
                lineTo(19f, 20f)
                lineTo(12f, 16f)
                lineTo(5f, 20f)
                close()
            }
        }
    }

    val Clock: ImageVector by lazy {
        strokeIcon("k_clock") {
            strokePath {
                circle(12f, 12f, 8.5f)
                moveTo(12f, 7.5f)
                verticalLineTo(12f)
                lineTo(15f, 14f)
            }
        }
    }

    val Walk: ImageVector by lazy {
        strokeIcon("k_walk", autoMirror = true) {
            fillStrokePath(width = 1.2f) { circle(13f, 4.5f, 1.7f) }
            strokePath {
                moveTo(9.5f, 21f)
                lineTo(11.7f, 14.8f)
                lineTo(9.3f, 12.2f)
                lineTo(10.6f, 8f)
                lineTo(13.6f, 11f)
                lineTo(16.6f, 11.8f)
                moveTo(10.6f, 8f)
                lineTo(7.8f, 9.4f)
                lineTo(7f, 12.6f)
                moveTo(11.7f, 14.8f)
                lineTo(14.9f, 17.2f)
                lineTo(15.8f, 21f)
            }
        }
    }

    val Tram: ImageVector by lazy {
        strokeIcon("k_tram") {
            strokePath {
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
                lineTo(9.51f, 14.2f)
                moveTo(14.5f, 14.2f)
                lineTo(14.51f, 14.2f)
            }
        }
    }

    val Bus: ImageVector by lazy {
        strokeIcon("k_bus") {
            strokePath {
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
                lineTo(8.61f, 14f)
                moveTo(15.4f, 14f)
                lineTo(15.41f, 14f)
            }
        }
    }

    val Rail: ImageVector by lazy {
        strokeIcon("k_rail") {
            strokePath {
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
                lineTo(9.51f, 13.8f)
                moveTo(14.5f, 13.8f)
                lineTo(14.51f, 13.8f)
            }
        }
    }

    val Boat: ImageVector by lazy {
        strokeIcon("k_boat") {
            strokePath {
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

    val Cable: ImageVector by lazy {
        strokeIcon("k_cable") {
            strokePath {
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

    val StairsUp: ImageVector by lazy {
        strokeIcon("k_stairs_up", autoMirror = true) {
            strokePath {
                moveTo(4f, 20f)
                horizontalLineTo(8f)
                verticalLineTo(16f)
                horizontalLineTo(12f)
                verticalLineTo(12f)
                horizontalLineTo(16f)
                verticalLineTo(8f)
                horizontalLineTo(20f)
                moveTo(5f, 10f)
                lineTo(10f, 5f)
                moveTo(10f, 5f)
                horizontalLineTo(6.5f)
                moveTo(10f, 5f)
                verticalLineTo(8.5f)
            }
        }
    }

    val StairsDown: ImageVector by lazy {
        strokeIcon("k_stairs_down", autoMirror = true) {
            strokePath {
                moveTo(4f, 20f)
                horizontalLineTo(8f)
                verticalLineTo(16f)
                horizontalLineTo(12f)
                verticalLineTo(12f)
                horizontalLineTo(16f)
                verticalLineTo(8f)
                horizontalLineTo(20f)
                moveTo(5f, 4f)
                lineTo(10f, 9f)
                moveTo(10f, 9f)
                horizontalLineTo(6.5f)
                moveTo(10f, 9f)
                verticalLineTo(5.5f)
            }
        }
    }

    val Flag: ImageVector by lazy {
        strokeIcon("k_flag", autoMirror = true) {
            strokePath {
                moveTo(5f, 21f)
                verticalLineTo(4f)
                moveTo(5f, 4.5f)
                horizontalLineTo(17f)
                lineTo(14.5f, 8.5f)
                lineTo(17f, 12.5f)
                horizontalLineTo(5f)
            }
        }
    }

    val Right: ImageVector by lazy {
        strokeIcon("k_right", autoMirror = true) {
            strokePath {
                moveTo(9f, 5f)
                lineTo(16f, 12f)
                lineTo(9f, 19f)
            }
        }
    }

    val Down: ImageVector by lazy {
        strokeIcon("k_down") {
            strokePath {
                moveTo(5f, 9f)
                lineTo(12f, 16f)
                lineTo(19f, 9f)
            }
        }
    }

    val Up: ImageVector by lazy {
        strokeIcon("k_up") {
            strokePath {
                moveTo(5f, 15f)
                lineTo(12f, 8f)
                lineTo(19f, 15f)
            }
        }
    }

    val Stay: ImageVector by lazy {
        strokeIcon("k_stay") {
            strokePath {
                moveTo(12f, 4.5f)
                verticalLineTo(19.5f)
                moveTo(6f, 13.5f)
                lineTo(12f, 19.5f)
                lineTo(18f, 13.5f)
            }
        }
    }

    val Go: ImageVector by lazy {
        strokeIcon("k_go", autoMirror = true) {
            strokePath {
                moveTo(5f, 12f)
                horizontalLineTo(19f)
                moveTo(13f, 6f)
                lineTo(19f, 12f)
                lineTo(13f, 18f)
            }
        }
    }

    val Map: ImageVector by lazy {
        strokeIcon("k_map") {
            strokePath {
                moveTo(9f, 4f)
                lineTo(3f, 6.2f)
                verticalLineTo(20f)
                lineTo(9f, 17.8f)
                lineTo(15f, 20f)
                lineTo(21f, 17.8f)
                verticalLineTo(4f)
                lineTo(15f, 6.2f)
                lineTo(9f, 4f)
                moveTo(9f, 4f)
                verticalLineTo(17.8f)
                moveTo(15f, 6.2f)
                verticalLineTo(20f)
            }
        }
    }

    val Alert: ImageVector by lazy {
        strokeIcon("k_alert") {
            strokePath {
                moveTo(12f, 4f)
                lineTo(21.3f, 20f)
                horizontalLineTo(2.7f)
                close()
                moveTo(12f, 10f)
                verticalLineTo(14.5f)
            }
            strokePath(width = 2.6f) {
                moveTo(12f, 17.3f)
                lineTo(12.01f, 17.3f)
            }
        }
    }

    val Info: ImageVector by lazy {
        strokeIcon("k_info") {
            strokePath {
                circle(12f, 12f, 8.5f)
                moveTo(12f, 11f)
                verticalLineTo(16.5f)
            }
            strokePath(width = 2.6f) {
                moveTo(12f, 7.7f)
                lineTo(12.01f, 7.7f)
            }
        }
    }

    val Share: ImageVector by lazy {
        strokeIcon("k_share") {
            strokePath {
                moveTo(12f, 15f)
                verticalLineTo(3.5f)
                moveTo(12f, 3.5f)
                lineTo(8f, 7.5f)
                moveTo(12f, 3.5f)
                lineTo(16f, 7.5f)
                moveTo(5f, 12.5f)
                verticalLineTo(20f)
                horizontalLineTo(19f)
                verticalLineTo(12.5f)
            }
        }
    }

    val Bookmark: ImageVector by lazy {
        strokeIcon("k_bookmark") {
            strokePath {
                moveTo(7f, 4f)
                horizontalLineTo(17f)
                verticalLineTo(20f)
                lineTo(12f, 16.2f)
                lineTo(7f, 20f)
                close()
            }
        }
    }

    val BookmarkFilled: ImageVector by lazy {
        strokeIcon("k_bookmark_filled") {
            fillStrokePath {
                moveTo(7f, 4f)
                horizontalLineTo(17f)
                verticalLineTo(20f)
                lineTo(12f, 16.2f)
                lineTo(7f, 20f)
                close()
            }
        }
    }

    val Ticket: ImageVector by lazy {
        strokeIcon("k_ticket") {
            strokePath {
                moveTo(4f, 7f)
                horizontalLineTo(20f)
                verticalLineTo(10f)
                arcTo(2f, 2f, 0f, false, false, 20f, 14f)
                verticalLineTo(17f)
                horizontalLineTo(4f)
                verticalLineTo(14f)
                arcTo(2f, 2f, 0f, false, false, 4f, 10f)
                close()
                moveTo(15f, 7.5f)
                verticalLineTo(9f)
                moveTo(15f, 11.25f)
                verticalLineTo(12.75f)
                moveTo(15f, 15f)
                verticalLineTo(16.5f)
            }
        }
    }

    val Check: ImageVector by lazy {
        strokeIcon("k_check") {
            strokePath {
                moveTo(5f, 12.5f)
                lineTo(9.5f, 17f)
                lineTo(19f, 7f)
            }
        }
    }

    val Arrow: ImageVector by lazy {
        strokeIcon("k_arrow") {
            fillStrokePath {
                moveTo(12f, 3.5f)
                lineTo(17.5f, 18.5f)
                lineTo(12f, 15.2f)
                lineTo(6.5f, 18.5f)
                close()
            }
        }
    }

    val Cube: ImageVector by lazy {
        strokeIcon("k_cube") {
            strokePath {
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

    val Temp: ImageVector by lazy {
        strokeIcon("k_temp") {
            strokePath {
                moveTo(10f, 13.8f)
                verticalLineTo(5.5f)
                arcTo(2f, 2f, 0f, false, true, 14f, 5.5f)
                verticalLineTo(13.8f)
                arcTo(4f, 4f, 0f, true, true, 10f, 13.8f)
                close()
                moveTo(12f, 16.5f)
                verticalLineTo(9f)
            }
        }
    }

    val Shelter: ImageVector by lazy {
        strokeIcon("k_shelter") {
            strokePath {
                moveTo(3f, 10.5f)
                lineTo(12f, 4f)
                lineTo(21f, 10.5f)
                moveTo(6f, 9f)
                verticalLineTo(20f)
                horizontalLineTo(18f)
                verticalLineTo(9f)
            }
        }
    }

    val Bell: ImageVector by lazy {
        strokeIcon("k_bell") {
            strokePath {
                moveTo(6f, 16.5f)
                verticalLineTo(11f)
                arcTo(6f, 6f, 0f, false, true, 18f, 11f)
                verticalLineTo(16.5f)
                lineTo(19.5f, 18.5f)
                horizontalLineTo(4.5f)
                close()
                moveTo(10f, 20.5f)
                arcTo(2f, 2f, 0f, false, false, 14f, 20.5f)
            }
        }
    }

    fun forMode(mode: Mode): ImageVector =
        when (mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> Rail
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> Tram
            Mode.MODE_BOAT -> Boat
            Mode.MODE_FUNICULAR,
            Mode.MODE_CABLEWAY,
            Mode.MODE_LIFT -> Cable
            else -> Bus
        }
}
