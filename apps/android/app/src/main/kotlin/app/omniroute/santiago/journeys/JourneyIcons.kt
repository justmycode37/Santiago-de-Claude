package app.omniroute.santiago.journeys

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalInspectionMode
import app.omniroute.santiago.ui.ModeIcons
import app.omniroute.santiago.ui.SheetPaths
import app.omniroute.santiago.ui.rememberReducedMotion
import app.omniroute.santiago.ui.sheetIcon
import kante.v1.Mode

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

/**
 * Matches `chainIcon()` in `apps/web/src/app/sheet.ts`: named train categories (`IC 8`, `S3`, `IR 15`) already identify
 * themselves as trains; bare numbers (`9`, `12`, `M2`) keep their mode glyph.
 */
internal fun showChainModeIcon(line: kante.v1.Line, label: String): Boolean {
    val isTrain = line.mode == Mode.MODE_RAIL || line.mode == Mode.MODE_RACK
    return !(isTrain && label.any { it.isLetter() })
}

internal object KIcons : ModeIcons {
    val Back by sheetIcon("k_back", "M19 12H5M11 6L5 12L11 18", mirror = true)
    val Close by sheetIcon("k_close", SheetPaths.Close)
    val Nav by sheetIcon("k_nav", "M12 3L19 20L12 16L5 20Z", filled = true)
    val Clock by sheetIcon("k_clock", SheetPaths.Clock)
    val Walk by
        sheetIcon(
            "k_walk",
            "M11.3 4.5A1.7 1.7 0 1 1 14.7 4.5A1.7 1.7 0 1 1 11.3 4.5Z",
            width = 1.2f,
            mirror = true,
            filled = true,
            detail =
                "M9.5 21L11.7 14.8L9.3 12.2L10.6 8L13.6 11L16.6 11.8M10.6 8L7.8 9.4L7 12.6M11.7 14.8L14.9 17.2L15.8 21",
            detailWidth = 2.0f,
        )
    override val Tram by sheetIcon("k_tram", SheetPaths.Tram, detail = "M9.5 14.2L9.51 14.2M14.5 14.2L14.51 14.2")
    override val Bus by sheetIcon("k_bus", SheetPaths.Bus, detail = "M8.6 14L8.61 14M15.4 14L15.41 14")
    override val Rail by sheetIcon("k_rail", SheetPaths.Rail, detail = "M9.5 13.8L9.51 13.8M14.5 13.8L14.51 13.8")
    override val Boat by sheetIcon("k_boat", SheetPaths.Boat)
    override val Cable by sheetIcon("k_cable", SheetPaths.Cable)
    val StairsUp by sheetIcon("k_stairs_up", "M4 20H8V16H12V12H16V8H20M5 10L10 5M10 5H6.5M10 5V8.5", mirror = true)
    val StairsDown by sheetIcon("k_stairs_down", "M4 20H8V16H12V12H16V8H20M5 4L10 9M10 9H6.5M10 9V5.5", mirror = true)
    val Flag by sheetIcon("k_flag", "M5 21V4M5 4.5H17L14.5 8.5L17 12.5H5", mirror = true)
    val Right by sheetIcon("k_right", SheetPaths.Right, mirror = true)
    val Down by sheetIcon("k_down", "M5 9L12 16L19 9")
    val Up by sheetIcon("k_up", "M5 15L12 8L19 15")
    val Stay by sheetIcon("k_stay", "M12 4.5V19.5M6 13.5L12 19.5L18 13.5")
    val Go by sheetIcon("k_go", "M5 12H19M13 6L19 12L13 18", mirror = true)
    val Map by sheetIcon("k_map", "M9 4L3 6.2V20L9 17.8L15 20L21 17.8V4L15 6.2L9 4M9 4V17.8M15 6.2V20")
    val Alert by sheetIcon("k_alert", SheetPaths.Alert, detail = "M12 17.3L12.01 17.3")
    val Info by sheetIcon("k_info", SheetPaths.Info, detail = "M12 7.7L12.01 7.7")
    val Share by sheetIcon("k_share", "M12 15V3.5M12 3.5L8 7.5M12 3.5L16 7.5M5 12.5V20H19V12.5")
    val Bookmark by sheetIcon("k_bookmark", SheetPaths.Bookmark)
    val BookmarkFilled by sheetIcon("k_bookmark_filled", SheetPaths.Bookmark, filled = true)
    val Ticket by
        sheetIcon("k_ticket", "M4 7H20V10A2 2 0 0 0 20 14V17H4V14A2 2 0 0 0 4 10ZM15 7.5V9M15 11.25V12.75M15 15V16.5")
    val Check by sheetIcon("k_check", SheetPaths.Check)
    val Arrow by sheetIcon("k_arrow", "M12 3.5L17.5 18.5L12 15.2L6.5 18.5Z", filled = true)
    val Cube by sheetIcon("k_cube", SheetPaths.Cube)
    val Temp by sheetIcon("k_temp", "M10 13.8V5.5A2 2 0 0 1 14 5.5V13.8A4 4 0 1 1 10 13.8ZM12 16.5V9")
    val Shelter by sheetIcon("k_shelter", "M3 10.5L12 4L21 10.5M6 9V20H18V9")
    val Bell by sheetIcon("k_bell", "M6 16.5V11A6 6 0 0 1 18 11V16.5L19.5 18.5H4.5ZM10 20.5A2 2 0 0 0 14 20.5")
}
