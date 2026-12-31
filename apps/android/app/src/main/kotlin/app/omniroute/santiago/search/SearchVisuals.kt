package app.omniroute.santiago.search

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.community.communityPinStyle
import app.omniroute.santiago.isStation
import app.omniroute.santiago.journeys.VIA_ROLE
import app.omniroute.santiago.places.KindAndAddress
import app.omniroute.santiago.places.OpenState
import app.omniroute.santiago.places.kindAndAddress
import app.omniroute.santiago.places.localizedPlaceDetail
import app.omniroute.santiago.places.localizedPlaceKind
import app.omniroute.santiago.places.localizedPlaceTitle
import app.omniroute.santiago.places.openState
import app.omniroute.santiago.places.placeDistance
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.ui.GlassNightColors
import app.omniroute.santiago.ui.glass.GlassDayColors
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import java.time.LocalDateTime
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind

// Exact Santiago web palette, stroked 24×24 glyphs (index.html, apps/web/src/app/search.ts, apps/web/src/map-layers.ts,
// apps/web/src/app/search-places.ts, apps/web/src/app/categories.ts, apps/web/src/app/saved-places-ui.ts,
// apps/web/src/app/search-history-ui.ts)
// and off-main-thread row preparation so Compose list rendering never parses opening hours or regexes on UI frames.

@Immutable
internal data class SearchPalette(
    val dark: Boolean,
    val pageBg: Color,
    val barBg: Color,
    val barText: Color,
    val barSecondary: Color,
    val pressed: Color,
    val clearBg: Color,
    val hair: Color,
    val accentInk: Color,
    val alert: Color,
    val openGreen: Color,
    val navy: Long,
    val rose: Long,
    val sun: Long,
    val onSun: Long,
    val tang: Long,
    val you: Long,
    val sheetSurface: Color,
    val sheetTonal: Color,
    val sheetTonal2: Color,
    val sheetInk: Color,
    val sheetInk2: Color,
    val sheetInk3: Color,
    val sheetLine: Color,
    /** Dark Liquid Glass: washes under text shade the glass, as white ones bleach it. */
    val nightGlass: Boolean = false,
    /** A chip at rest. */
    val chip: Color = pressed,
)

// The alphas of the washes they stand in for, so no layer covers more of the map than before.
private val NightGlassPressed = Color(0x40000000)
private val NightGlassOpenShade = Color(0xFF042B0E)
private val NightGlassAlertShade = Color(0xFF3D0712)

/** 9 % ink: still a chip, and clearly less than a pressed one. */
private val DayGlassChip = GlassDayColors.Ink.copy(alpha = 0.09f)

/** Outline of a pressed row on dark glass: the touch response that the shade alone would make faint. */
internal val NightGlassPressEdge = Color(0x73FFFFFF)

/** Outline of a chip at rest, or none: on dark glass its shade alone is hardly darker than the card. */
internal val SearchPalette.chipEdge: Color?
    get() = if (nightGlass) hair else null

/** Where a row will be. No text stands on it, so on dark glass it can be light and seen. */
internal val SearchPalette.skeleton: Color
    get() = if (nightGlass) LiquidGlassTokens.Selected else pressed

/** The light that runs over [skeleton]. */
internal val SearchPalette.skeletonGlint: Color
    get() = if (nightGlass) LiquidGlassTokens.Pressed else hair.copy(alpha = 0.35f)

/** Fill behind the "Open" chip. */
internal val SearchPalette.openWash: Color
    get() = (if (nightGlass) NightGlassOpenShade else openGreen).copy(alpha = if (dark) 0.18f else 0.12f)

/** Fill behind the outage banner. */
internal val SearchPalette.alertWash: Color
    get() = (if (nightGlass) NightGlassAlertShade else alert).copy(alpha = if (dark) 0.16f else 0.08f)

/** Fill behind the outage banner's shield. */
internal val SearchPalette.alertDiscWash: Color
    get() = (if (nightGlass) NightGlassAlertShade else alert).copy(alpha = 0.16f)

internal fun searchPalette(dark: Boolean): SearchPalette =
    if (!dark) {
        SearchPalette(
            dark = false,
            pageBg = Color(0xFFF6F6F8),
            barBg = Color(0xFFFFFFFF),
            barText = Color(0xFF1C1C1E),
            barSecondary = Color(0xFF6C6C70),
            pressed = Color(0xFFF2F2F7),
            clearBg = Color(0xFFC7C7CC),
            hair = Color(0x1F3C3C43),
            accentInk = Color(0xFF344D77),
            alert = Color(0xFFA8456B),
            openGreen = Color(0xFF188038),
            navy = 0xFF344D77L,
            rose = 0xFFC55A82L,
            sun = 0xFFFFD34BL,
            onSun = 0xFF344D77L,
            tang = 0xFFFF7241L,
            you = 0xFF0A84FFL,
            sheetSurface = Color(0xFFFFFFFF),
            sheetTonal = Color(0xFFECEEF1),
            sheetTonal2 = Color(0xFFDFE2E7),
            sheetInk = Color(0xFF14161A),
            sheetInk2 = Color(0xFF4A515C),
            sheetInk3 = Color(0xFF68707D),
            sheetLine = Color(0xFFE3E5E9),
        )
    } else {
        SearchPalette(
            dark = true,
            pageBg = Color(0xFF131619),
            barBg = Color(0xFF2C2C2E),
            barText = Color(0xFFFFFFFF),
            barSecondary = Color(0xFFAEAEB2),
            pressed = Color(0xFF3A3A3C),
            clearBg = Color(0xFF636366),
            hair = Color(0x1AFFFFFF),
            accentInk = Color(0xFF9DB4DD),
            alert = Color(0xFFE28CAD),
            openGreen = Color(0xFF81C995),
            navy = 0xFF4A6AA3L,
            rose = 0xFFC55A82L,
            sun = 0xFFFFD34BL,
            onSun = 0xFF344D77L,
            tang = 0xFFFF7241L,
            you = 0xFF0A84FFL,
            sheetSurface = Color(0xFF16191E),
            sheetTonal = Color(0xFF262A31),
            sheetTonal2 = Color(0xFF333842),
            sheetInk = Color(0xFFF2F3F5),
            sheetInk2 = Color(0xFFBCC2CC),
            sheetInk3 = Color(0xFF9299A5),
            sheetLine = Color(0xFF2C3139),
        )
    }

/**
 * Ink-protecting palette for the active Search header while opt-in Liquid Glass is enabled, matching
 * `liquidGlassChromePalette`. Defaults to dark glass (`light = false`) with white ink and dark-surface pin assets;
 * `light = true` supplies crisp navy ink (`#1A1D21`), secondary `#3F434B`, accessible accents/clear icon, and
 * light-surface pin assets (`dark = false`) so live GL and frosted fallback stay legible over dark, busy, and bright
 * maps alike.
 */
internal fun liquidGlassSearchPalette(
    base: SearchPalette,
    light: Boolean = false,
): SearchPalette =
    if (light) {
        base.copy(
            dark = false,
            nightGlass = false,
            barBg = GlassDayColors.Surface,
            barText = GlassDayColors.Ink,
            barSecondary = GlassDayColors.InkSecondary,
            pressed = GlassDayColors.Pressed,
            chip = DayGlassChip,
            clearBg = GlassDayColors.ControlMuted,
            hair = GlassDayColors.Hairline,
            accentInk = GlassDayColors.AccentInk,
            alert = GlassDayColors.Alert,
            openGreen = GlassDayColors.Open,
            navy = GlassDayColors.Navy.toArgb().toLong() and 0xFFFFFFFFL,
            you = GlassDayColors.You.toArgb().toLong() and 0xFFFFFFFFL,
        )
    } else {
        base.copy(
            dark = true,
            nightGlass = true,
            barBg = LiquidGlassTokens.BarSolid,
            barText = LiquidGlassTokens.TextPrimary,
            barSecondary = LiquidGlassTokens.TextSecondary,
            pressed = NightGlassPressed,
            chip = NightGlassPressed,
            clearBg = Color(0x8CFFFFFF),
            hair = LiquidGlassTokens.Separator,
            accentInk = GlassNightColors.AccentText,
            alert = GlassNightColors.AlertText,
            openGreen = GlassNightColors.GoodText,
            navy = 0xFF4A6AA3L,
            you = 0xFF4DA6FFL,
        )
    }

@Immutable internal data class SearchBadgeSpec(val fill: Long, val ink: Long = 0xFFFFFFFFL, val path: String)

/** Web 24×24 stroked SVG paths, pure `<path d="...">` syntax so Compose [PathParser] decodes every one once. */
internal object SearchGlyphs {
    const val PIN =
        "M12 21s-6.5-6-6.5-11a6.5 6.5 0 0 1 13 0c0 5-6.5 11-6.5 11zM9.7 10a2.3 2.3 0 1 0 4.6 0a2.3 2.3 0 1 0 -4.6 0"
    const val CITY = "M3 21h18M5 21V11l5-3v13M10 21V5l9 4v12M14 10h2M14 14h2M14 18h2"
    const val POSTCODE = "M4 6h16v12H4zM4 7l8 6 8-6"
    const val MOUNTAIN = "M2.5 19.5l6.5-12 4 7 2.5-3.5 6 8.5z"
    const val WATER = "M3 9.5c2-2 4-2 6 0s4 2 6 0 4-2 6 0M3 15.5c2-2 4-2 6 0s4 2 6 0 4-2 6 0"
    const val BUILDING = "M5 21V4h14v17M3 21h18M9 8h2M13 8h2M9 12h2M13 12h2M10 21v-4h4v4"
    const val CIVIC = "M3 20h18M5 20V10M9.5 20V10M14.5 20V10M19 20V10M3 10h18L12 4z"
    const val TRAIN =
        "M7 3h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3zM4 10h16M8 17l-2 4M16 17l2 4"
    const val TRAM =
        "M7.5 6h9a2.5 2.5 0 0 1 2.5 2.5v7a2.5 2.5 0 0 1-2.5 2.5h-9A2.5 2.5 0 0 1 5 15.5v-7A2.5 2.5 0 0 1 7.5 6zM5 12h14M12 6V3M8.5 3h7M9 21l1.5-3M15 21l-1.5-3"
    const val BUS =
        "M6.5 4h11A2.5 2.5 0 0 1 20 6.5v9a2.5 2.5 0 0 1-2.5 2.5h-11A2.5 2.5 0 0 1 4 15.5v-9A2.5 2.5 0 0 1 6.5 4zM4 11h16M7.5 18v2.5M16.5 18v2.5"
    const val BOAT =
        "M3 18c1.5 1.2 3 1.2 4.5 0s3-1.2 4.5 0 3 1.2 4.5 0 3-1.2 4.5 0M5 14.5L4 10h16l-1 4.5M8 10V6.5h8V10M12 6.5V3.5"
    const val CABLE =
        "M3 4l18 4M12 6v4M7.5 10h9a2.5 2.5 0 0 1 2.5 2.5v5a2.5 2.5 0 0 1-2.5 2.5h-9A2.5 2.5 0 0 1 5 17.5v-5A2.5 2.5 0 0 1 7.5 10zM5 15h14"
    const val NATURE = "M12 3l6 8.5h-3.5L19 17H5l4.5-5.5H6zM12 17v4"
    const val FOOD = "M7 3v7a2 2 0 0 0 2 2v9M11 3v7a2 2 0 0 1-2 2M9 3v5M17 21V3c-2 1-3 4-3 8h3"
    const val CAFE =
        "M5 9h11v5a5 5 0 0 1-5 5h-1a5 5 0 0 1-5-5zM16 10h1.5a2.5 2.5 0 0 1 0 5H16M8 3c0 1.5 1 1.5 1 3M12 3c0 1.5 1 1.5 1 3"
    const val BREAD = "M5 11a7 4.5 0 0 1 14 0v8H5zM9 9.5v3M12 9v3M15 9.5v3"
    const val ICECREAM = "M7.5 10a4.5 4.5 0 0 1 9 0zM7.5 10L12 21l4.5-11"
    const val BAR = "M5 4h14l-7 8zM12 12v8M8 20h8"
    const val SHOP = "M5 8h14l-1 13H6zM9 8V6a3 3 0 0 1 6 0v2"
    const val CART = "M3 4h2.5l2.2 10.5h10.6L20 7.5H6.5M9.4 19.5h.2M16.9 19.5h.2"
    const val HEALTH = "M9.5 4h5v5.5H20v5h-5.5V20h-5v-5.5H4v-5h5.5z"
    const val HOSPITAL = "M7 5v14M17 5v14M7 12h10"
    const val TOOTH =
        "M7.5 4.5c-2.5 0-3.5 2.2-3 4.5.6 2.6 1.5 4 1.9 7 .3 2.3 1.1 3.5 2 3.5 1.4 0 1.3-4.5 3.6-4.5s2.2 4.5 3.6 4.5c.9 0 1.7-1.2 2-3.5.4-3 1.3-4.4 1.9-7 .5-2.3-.5-4.5-3-4.5-1.9 0-2.6 1.1-4.5 1.1S9.4 4.5 7.5 4.5z"
    const val MONEY =
        "M5 6h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2zM9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0 -5 0M6.5 9.5v5M17.5 9.5v5"
    const val TOILET =
        "M5.9 5a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0 -3.2 0M14.9 5a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0 -3.2 0M5.5 21v-6H4.5l1.5-6h3l1.5 6h-1v6M14.5 21V9h4v12M12 3v18"
    const val DRINK = "M12 3s6 6.5 6 11a6 6 0 0 1-12 0c0-4.5 6-11 6-11z"
    const val BED = "M3 19V6M3 15h18v4M21 15v-3a3 3 0 0 0-3-3h-7v6M5 11a2 2 0 1 0 4 0a2 2 0 1 0 -4 0"
    const val SPORT = "M6.5 7v10M17.5 7v10M3.5 10v4M20.5 10v4M6.5 12h11"
    const val SWIM =
        "M3 17c1.5 1.2 3 1.2 4.5 0s3-1.2 4.5 0 3 1.2 4.5 0 3-1.2 4.5 0M8 14V5.5a2 2 0 0 1 4 0M16 14V5.5a2 2 0 0 0-2-2M8 8.5h8M8 11.5h8"
    const val SWING = "M3 20L7 4h10l4 16M9.5 4v9M14.5 4v9M8 13h3M13 13h3"
    const val BOOK =
        "M3 6h6a3 3 0 0 1 3 3v11a2.5 2.5 0 0 0-2.5-2.5H3zM21 6h-6a3 3 0 0 0-3 3v11a2.5 2.5 0 0 1 2.5-2.5H21z"
    const val SCHOOL = "M2.5 9.5L12 5l9.5 4.5L12 14zM6.5 11.5V16c3 2.5 8 2.5 11 0v-4.5M21.5 9.5v5"
    const val WORSHIP = "M12 3l5 5v13M12 3L7 8v13M4 21h16M10.5 21v-4a1.5 1.5 0 0 1 3 0v4M11.9 11h.2"
    const val SHIELD = "M12 3l7 3v5c0 4.5-3 8.2-7 10-4-1.8-7-5.5-7-10V6z"
    const val SCISSORS =
        "M3.5 6a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M3.5 18a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M8 7.5L20 18M8 16.5L20 6"
    const val MASK = "M4 5h16v7a8 8 0 0 1-16 0zM8.4 10h.2M15.4 10h.2M9 14.5a4 4 0 0 0 6 0"
    const val PLANE =
        "M10.5 4.5a1.5 1.5 0 0 1 3 0V9l7.5 4.5v2L13.5 13v4.5l2 1.5v1.5L12 19.5l-3.5 1V19l2-1.5V13L3 15.5v-2L10.5 9z"
    const val PARKING =
        "M5 3.5h14a1.5 1.5 0 0 1 1.5 1.5v14a1.5 1.5 0 0 1-1.5 1.5H5A1.5 1.5 0 0 1 3.5 19V5A1.5 1.5 0 0 1 5 3.5zM9.5 17V7h3.5a3 3 0 0 1 0 6H9.5"
    const val BOLT = "M13 3L5 13.5h6L10 21l8-10.5h-6z"
    const val CAR = "M5 16v-4l2-5h10l2 5v4zM3.5 16h17M7.5 16v2.5M16.5 16v2.5M7.4 12.5h.2M16.4 12.5h.2"
    const val BIKE =
        "M2 16.5a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16.5a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16.5L9 9h6.5l3 7.5M12 16.5L9 9M7.5 6h3M15.5 9l-1-3h2"
    const val STAR = "M12 4l2.4 5 5.3.6-4 3.7 1.1 5.3L12 16l-4.8 2.6 1.1-5.3-4-3.7 5.3-.6z"
    const val HOME = "M4 11.5L12 5l8 6.5M6.5 9.5V19h11V9.5M10 19v-5h4v5"
    const val WORK =
        "M5.5 7.5h13a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2zM9 7.5V5.5h6v2M3.5 12.5h17"
    const val BOOKMARK = "M7 4h10v16l-5-3.8L7 20z"
    const val TRIP_ROUTE =
        "M3.8 18a2.2 2.2 0 1 0 4.4 0a2.2 2.2 0 1 0 -4.4 0M15.8 6a2.2 2.2 0 1 0 4.4 0a2.2 2.2 0 1 0 -4.4 0M8.2 18H15a3 3 0 0 0 0-6H9a3 3 0 0 1 0-6h6.8"
    const val CLOCK = "M3.5 12a8.5 8.5 0 1 0 17 0a8.5 8.5 0 1 0 -17 0M12 7.5V12l3 2"
    const val DEPARTURES_BOARD =
        "M5.5 5h13a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2zM7 9h4M7 13h7M15 9h2M9 21h6M12 17v4"
    const val HIKER =
        "M11.2 4a1.8 1.8 0 1 0 3.6 0a1.8 1.8 0 1 0 -3.6 0M12.5 8L10 13.5l3.5 3V21M10 13.5L7 21M12.5 8l3 3.5 3 .5M12.5 8L9 9.5 7.5 12.5"
    const val SPEECH = "M5 5h14a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8l-4 3.5V17H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z"
    const val CALENDAR =
        "M6.5 5h11a3 3 0 0 1 3 3v9.5a3 3 0 0 1-3 3h-11a3 3 0 0 1-3-3V8a3 3 0 0 1 3-3zM3.5 10h17M8 3v4M16 3v4"
    const val LOCATE = "M19.5 4.5L4.5 11l6.6 1.9L13 19.5z"
    const val FOLDED_MAP = "M9 4L3 6.5v13.5l6-2.5 6 2.5 6-2.5V4l-6 2.5zM9 4v13.5M15 6.5V20"
    const val FILL_ARROW = "M17 17L7.5 7.5M7 15V7h8"
    const val PLAN_TURN = "M5.5 20v-6.5a4 4 0 0 1 4-4h9M14.5 5.5l4 4-4 4"
    const val SWAP = "M8 20V5M4.5 8.5L8 5l3.5 3.5M16 4v15M12.5 15.5L16 19l3.5-3.5"
    const val BACK = "M15 5l-7 7 7 7"
    const val CLOSE = "M7 7l10 10M17 7L7 17"
    const val SEARCH = "M4.5 10.5a6 6 0 1 0 12 0a6 6 0 1 0 -12 0M15 15l4.5 4.5"

    val ALL_CONSTANTS: List<String> =
        listOf(
            PIN,
            CITY,
            POSTCODE,
            MOUNTAIN,
            WATER,
            BUILDING,
            CIVIC,
            TRAIN,
            TRAM,
            BUS,
            BOAT,
            CABLE,
            NATURE,
            FOOD,
            CAFE,
            BREAD,
            ICECREAM,
            BAR,
            SHOP,
            CART,
            HEALTH,
            HOSPITAL,
            TOOTH,
            MONEY,
            TOILET,
            DRINK,
            BED,
            SPORT,
            SWIM,
            SWING,
            BOOK,
            SCHOOL,
            WORSHIP,
            SHIELD,
            SCISSORS,
            MASK,
            PLANE,
            PARKING,
            BOLT,
            CAR,
            BIKE,
            STAR,
            HOME,
            WORK,
            BOOKMARK,
            TRIP_ROUTE,
            CLOCK,
            DEPARTURES_BOARD,
            HIKER,
            SPEECH,
            CALENDAR,
            LOCATE,
            FOLDED_MAP,
            FILL_ARROW,
            PLAN_TURN,
            SWAP,
            BACK,
            CLOSE,
            SEARCH,
        )
}

private val parsedPaths = ConcurrentHashMap<String, Path>(96)

internal fun cachedGlyphPath(svgPath: String): Path =
    parsedPaths[svgPath]
        ?: runCatching { PathParser().parsePathString(svgPath).toPath() }
            .getOrElse { Path() }
            .also {
                if (parsedPaths.size > 256) parsedPaths.clear()
                parsedPaths[svgPath] = it
            }

@Composable
internal fun StrokedGlyph(
    path: String,
    tint: Color,
    modifier: Modifier = Modifier.size(18.dp),
    strokeWidth: Float = 2.2f,
    filled: Boolean = false,
) {
    val decoded = remember(path) { cachedGlyphPath(path) }
    Canvas(modifier) {
        val scale = size.minDimension / 24f
        withTransform({ scale(scale, scale, pivot = Offset.Zero) }) {
            if (filled) drawPath(decoded, tint, style = Fill)
            drawPath(decoded, tint, style = Stroke(width = strokeWidth, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}

/** Coloured round badge matching `.results .icon` (36.dp), `.cat-icon` (30.dp) and `.ps-thumb-icon` (44.dp). */
@Composable
internal fun SearchDiscBadge(
    spec: SearchBadgeSpec,
    discSize: Dp = 36.dp,
    glyphSize: Dp = 18.dp,
    strokeWidth: Float = 2.2f,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier.size(discSize).clip(CircleShape).background(Color(spec.fill)),
        contentAlignment = Alignment.Center,
    ) {
        StrokedGlyph(spec.path, Color(spec.ink), Modifier.size(glyphSize), strokeWidth = strokeWidth)
    }
}

/** Web `.pin-art` teardrop marker inside `.pin-tok`: start (white + ink outline) or destination (ink + Sun dot). */
@Composable
internal fun TripPinGlyph(start: Boolean, dark: Boolean, modifier: Modifier = Modifier.size(15.dp, 19.dp)) {
    val teardrop = remember {
        cachedGlyphPath("M13 34C10 25 0 20 0 13A13 13 0 0 1 26 13C26 20 16 25 13 34Z")
    }
    val ink = if (dark) Color(0xFFF2F3F5) else Color(0xFF14161A)
    val paper = if (dark) Color(0xFF14161A) else Color(0xFFFFFFFF)
    val sun = Color(0xFFFFD34B)
    Canvas(modifier) {
        val scaleX = size.width / 30f
        val scaleY = size.height / 38f
        val s = minOf(scaleX, scaleY)
        withTransform({
            translate(left = 2f * s, top = 2f * s)
            scale(s, s, pivot = Offset.Zero)
        }) {
            if (start) {
                drawPath(teardrop, paper, style = Fill)
                drawPath(teardrop, ink, style = Stroke(width = 3.5f, join = StrokeJoin.Round))
                drawCircle(ink, radius = 5f, center = Offset(13f, 13f))
            } else {
                drawPath(teardrop, ink, style = Fill)
                drawCircle(if (dark) paper else sun, radius = 5f, center = Offset(13f, 13f))
            }
        }
    }
}

// ---------- Icon resolution matching apps/web/src/app/search.ts, search-places.ts & categories.ts ----------

internal fun savedRoleBadge(role: String, palette: SearchPalette): SearchBadgeSpec =
    when (role) {
        "home" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.HOME)
        "work" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.WORK)
        VIA_ROLE -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.PIN)
        else -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.STAR)
    }

internal fun exploreBadge(item: ExploreItem, palette: SearchPalette): SearchBadgeSpec =
    when (item) {
        is ExploreItem.Addon -> addonBadge(item.id, item.addon, palette)
        is ExploreItem.Places -> categoryBadge(item.category.label, palette)
    }

internal fun addonBadge(id: String, addon: String, palette: SearchPalette): SearchBadgeSpec =
    when {
        id == "hikes" || addon == "hiking" -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.HIKER)
        id == "language" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.SPEECH)
        addon == "events" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.CALENDAR)
        addon == "places" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TOILET)
        addon == "station-3d" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TRAIN)
        else -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.STAR)
    }

internal fun categoryBadge(label: String, palette: SearchPalette): SearchBadgeSpec {
    val l = foldFast(label)
    return when {
        "town hall" in l || "migration" in l || "office" in l ->
            SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BUILDING)
        "restaurant" in l || l == "food" || "fast food" in l || "fast_food" in l ->
            SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.FOOD)
        "cafe" in l -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.CAFE)
        "baker" in l -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.BREAD)
        "ice cream" in l || "ice_cream" in l -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.ICECREAM)
        "bar" in l || "pub" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BAR)
        "supermarket" in l || "grocer" in l || "kiosk" in l || "shop" in l || "cloth" in l || "laundry" in l ->
            SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.SHOP)
        "hairdresser" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.SCISSORS)
        "hospital" in l -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.HOSPITAL)
        "dentist" in l -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.TOOTH)
        "pharmac" in l || "doctor" in l || "health" in l || "clinic" in l ->
            SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.HEALTH)
        "toilet" in l || l == "wc" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TOILET)
        "water" in l || "drink" in l || "fountain" in l ->
            SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.DRINK)
        "cash" in l || "atm" in l || "bank" in l || "money" in l ->
            SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.MONEY)
        "post" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.POSTCODE)
        "police" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.SHIELD)
        "hotel" in l || "hostel" in l || "bed" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BED)
        "museum" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BUILDING)
        "theatre" in l || "cinema" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.MASK)
        "sight" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.STAR)
        "playground" in l -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.SWING)
        "park" in l || "nature" in l -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.NATURE)
        "librar" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOK)
        "school" in l || "universit" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.SCHOOL)
        "church" in l || "worship" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.WORSHIP)
        "swim" in l || "pool" in l -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.SWIM)
        "gym" in l || "sport" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.SPORT)
        "parking" in l -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.PARKING)
        "charging" in l -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.BOLT)
        "petrol" in l || "fuel" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.CAR)
        "bike" in l || "velo" in l -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BIKE)
        else -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.PIN)
    }
}

internal fun placeBadge(place: Place, palette: SearchPalette): SearchBadgeSpec {
    communityPinStyle(place)?.let { style ->
        val fill = if (palette.dark && style.fill == 0xFF344D77L) palette.navy else style.fill
        return SearchBadgeSpec(fill, style.ink, style.glyph)
    }
    if (place.isStation) {
        val glyph =
            when (place.modesList.firstOrNull()) {
                Mode.MODE_TRAM -> SearchGlyphs.TRAM
                Mode.MODE_BUS -> SearchGlyphs.BUS
                Mode.MODE_BOAT -> SearchGlyphs.BOAT
                Mode.MODE_CABLEWAY,
                Mode.MODE_FUNICULAR,
                Mode.MODE_LIFT -> SearchGlyphs.CABLE
                else -> SearchGlyphs.TRAIN
            }
        return SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, glyph)
    }
    if (place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD) {
        return SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.PIN)
    }
    val ic = place.icon.lowercase(Locale.ROOT)
    PlaceCatalog.glyphs[ic]?.let { catalogGlyph ->
        val colorKey = PlaceCatalog.groups.firstOrNull { it.glyph == ic }?.color ?: "navy"
        val (rawFill, ink) = PlaceCatalog.colors[colorKey] ?: (0xFF344D77L to 0xFFFFFFFFL)
        val fill = if (palette.dark && rawFill == 0xFF344D77L) palette.navy else rawFill
        return SearchBadgeSpec(fill, ink, catalogGlyph)
    }
    return when (ic) {
        "address",
        "pin" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.PIN)
        "city",
        "village" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.CITY)
        "postcode" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.POSTCODE)
        "mountain" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.MOUNTAIN)
        "water" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.WATER)
        "nature",
        "park",
        "zoo" -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.NATURE)
        "restaurant",
        "fast_food",
        "food" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.FOOD)
        "cafe" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.CAFE)
        "bakery" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.BREAD)
        "ice_cream" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.ICECREAM)
        "bar" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BAR)
        "grocery" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.CART)
        "mall",
        "shop" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.SHOP)
        "hairdresser" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.SCISSORS)
        "pharmacy",
        "doctor",
        "health" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.HEALTH)
        "hospital" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.HOSPITAL)
        "dentist" -> SearchBadgeSpec(palette.tang, 0xFFFFFFFFL, SearchGlyphs.TOOTH)
        "hotel",
        "hut",
        "camping",
        "bed" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BED)
        "museum",
        "building",
        "castle" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BUILDING)
        "theatre" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.MASK)
        "sight" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.STAR)
        "worship" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.WORSHIP)
        "school" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.SCHOOL)
        "library" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOK)
        "civic",
        "office" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.CIVIC)
        "police" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.SHIELD)
        "post" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.POSTCODE)
        "bank",
        "money",
        "atm" -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.MONEY)
        "toilet",
        "toilets",
        "wc" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TOILET)
        "drink",
        "water_point",
        "drinking_water" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.DRINK)
        "parking" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.PARKING)
        "car",
        "taxi",
        "fuel" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.CAR)
        "bike" -> SearchBadgeSpec(palette.rose, 0xFFFFFFFFL, SearchGlyphs.BIKE)
        "airport" -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.PLANE)
        "sport" -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.SPORT)
        "swim" -> SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.SWIM)
        else -> {
            val hint = place.category.ifBlank { place.detail.substringBefore(" · ") }
            if (hint.isNotBlank()) categoryBadge(hint, palette)
            else SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.PIN)
        }
    }
}

// ---------- Off-main-thread row preparation ----------

private val MODE_NAMES: Map<Mode, String> =
    mapOf(
        Mode.MODE_RAIL to "Train",
        Mode.MODE_METRO to "Metro",
        Mode.MODE_TRAM to "Tram",
        Mode.MODE_BUS to "Bus",
        Mode.MODE_BOAT to "Boat",
        Mode.MODE_FUNICULAR to "Funicular",
        Mode.MODE_CABLEWAY to "Cable car",
        Mode.MODE_RACK to "Rack railway",
        Mode.MODE_LIFT to "Lift",
    )

internal fun stationModesSummary(place: Place, language: String): String {
    val modes = place.modesList.mapNotNull { MODE_NAMES[it] }.distinct()
    if (modes.isEmpty()) return ""
    return localizedPlaceKind(modes.joinToString(", "), language)
}

internal fun isKindRepeatedInTitle(title: String, rawKind: String, localKind: String): Boolean {
    if (
        localKind.isNotBlank() &&
            (title.equals(localKind, ignoreCase = true) || title.startsWith("$localKind (", ignoreCase = true))
    ) {
        return true
    }
    return rawKind.isNotBlank() &&
        (title.equals(rawKind, ignoreCase = true) || title.startsWith("$rawKind (", ignoreCase = true))
}

/** Localized secondary detail for history/saved rows without repeating the localized kind already in [title]. */
internal fun localizedPlaceSubtitle(place: Place, title: String, language: String): String {
    val detail = localizedPlaceDetail(place.detail, language).trim()
    if (detail.isEmpty()) return ""
    val sep = " · "
    val head = detail.substringBefore(sep).trim()
    val rawHead = place.detail.substringBefore(sep).trim()
    if (isKindRepeatedInTitle(title, rawHead, head)) {
        return if (sep in detail) detail.substringAfter(sep).trim() else ""
    }
    return detail
}

@Immutable
internal data class PreparedPlaceRow(
    val key: String,
    val place: Place,
    /** Display title (localized only for unnamed kind-fallback POIs; actual names stay verbatim). */
    val titleText: String,
    val badge: SearchBadgeSpec,
    val isStation: Boolean,
    val isPlaceDest: Boolean,
    /** Primary subtitle before distance (modes for stations, kind + cuisine + address for POIs/addresses). */
    val subtitleText: String,
    /** Formatted distance ("120 m", "1.4 km"), kept separate so station rows never truncate it before "Departures". */
    val distanceText: String,
    /** Category-sheet line 2: localized kind and cuisine ("Restaurant, Italian", "Public toilet"). */
    val kindLine: String,
    /** Category-sheet address part ("Bahnhofplatz 1"). */
    val addressText: String,
    /** Parsed opening hours state at the current Swiss minute, or null when unknown. */
    val openState: OpenState?,
    /** "home", "work", "fav", or null if not saved. */
    val savedRole: String?,
)

internal fun stablePlaceKey(prefix: String, index: Int, place: Place): String {
    val id = place.id
    if (id.isNotEmpty()) return "$prefix:$id:$index"
    return "$prefix:${place.name}:${place.pos.latE7},${place.pos.lonE7}:$index"
}

@Immutable
private data class PreparsedPoiFacts(
    val minuteKey: Long,
    val split: KindAndAddress,
    val dish: String,
    val open: OpenState?,
)

private val preparsedFacts = ConcurrentHashMap<String, PreparsedPoiFacts>(128)

/** Releases transient Search row fact caches when the UI is hidden. */
internal fun clearSearchVisualCaches() {
    preparsedFacts.clear()
}

private fun factsCacheKey(place: Place): String =
    "${place.id}|${place.name}|${place.category}|${place.detail}|${if (place.hasInfo()) place.info.openingHours else ""}"

private fun minuteKeyOf(now: LocalDateTime): Long =
    (((now.year.toLong() * 400 + now.dayOfYear) * 24 + now.hour) * 60) + now.minute

private fun computePoiFacts(place: Place, now: LocalDateTime, minuteKey: Long, dish: String): PreparsedPoiFacts {
    val key = factsCacheKey(place)
    preparsedFacts[key]
        ?.takeIf { it.minuteKey == minuteKey }
        ?.let {
            return it
        }
    val info = if (place.hasInfo()) place.info else null
    val open = info?.openingHours?.takeIf { it.isNotBlank() }?.let { openState(it, now) }
    val split = kindAndAddress(place.name, place.category, place.detail)
    return PreparsedPoiFacts(minuteKey, split, dish, open).also {
        if (preparsedFacts.size > 512) preparsedFacts.clear()
        preparsedFacts[key] = it
    }
}

/**
 * Pre-warms opening-hours and kind/address splits on [kotlinx.coroutines.Dispatchers.Default] inside [lookup] so the
 * first UI composition frame after `searchReply` arrives has zero opening-hours parsing overhead and zero async delay.
 */
internal fun prewarmPlaceFacts(places: List<Place>, now: LocalDateTime) {
    if (places.isEmpty()) return
    val mKey = minuteKeyOf(now)
    val descriptions = describePlaces(places)
    for ((index, place) in places.withIndex()) {
        if (
            !place.isStation && place.kind != PlaceKind.PLACE_KIND_ADDRESS && place.kind != PlaceKind.PLACE_KIND_COORD
        ) {
            computePoiFacts(place, now, mKey, descriptions[index].getString("serves"))
        }
    }
}

/**
 * Prepares immutable presentation rows (instant on Frame 0 when pre-warmed by [prewarmPlaceFacts]): localizes place
 * kinds, extracts cuisine/diet, attaches parsed OSM opening hours, resolves coloured web badge specs and matches
 * saved-place status.
 */
internal fun preparePlaceRows(
    prefix: String,
    places: List<Place>,
    savedAll: List<SavedPlace>,
    language: String,
    palette: SearchPalette,
    now: LocalDateTime,
): List<PreparedPlaceRow> {
    if (places.isEmpty()) return emptyList()
    val mKey = minuteKeyOf(now)
    val savedById =
        if (savedAll.isEmpty()) emptyMap()
        else
            HashMap<String, String>(savedAll.size * 2).apply {
                for (saved in savedAll) {
                    val id = saved.place.id
                    if (id.isNotBlank() && id !in this) put(id, saved.role)
                }
            }
    val descriptions = describePlaces(places)
    return places.mapIndexed { index, place ->
        val station = place.isStation
        val dest = descriptions[index].getBoolean("place")
        val badge = placeBadge(place, palette)
        val dist = if (place.hasDistM()) placeDistance(place.distM) else ""
        val savedRole =
            if (savedAll.isEmpty()) null
            else {
                place.id.takeIf { it.isNotBlank() }?.let { savedById[it] }
                    ?: savedAll.firstOrNull { sameSearchPlace(it.place, place) }?.role
            }

        if (station) {
            val modeText =
                when {
                    place.detail.isNotBlank() && place.detail != place.name ->
                        localizedPlaceDetail(place.detail, language)
                    else -> stationModesSummary(place, language).ifBlank { localizedPlaceKind("Stop", language) }
                }
            PreparedPlaceRow(
                key = stablePlaceKey(prefix, index, place),
                place = place,
                titleText = place.name,
                badge = badge,
                isStation = true,
                isPlaceDest = false,
                subtitleText = modeText,
                distanceText = dist,
                kindLine = modeText,
                addressText = "",
                openState = null,
                savedRole = savedRole,
            )
        } else if (place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD) {
            val sub =
                if (place.detail.isNotBlank() && place.detail != place.name) {
                    localizedPlaceDetail(place.detail, language)
                } else ""
            val fullSub = listOf(sub, dist).filter { it.isNotBlank() }.joinToString(" \u00b7 ")
            PreparedPlaceRow(
                key = stablePlaceKey(prefix, index, place),
                place = place,
                titleText = place.name,
                badge = badge,
                isStation = false,
                isPlaceDest = false,
                subtitleText = fullSub,
                distanceText = dist,
                kindLine = "",
                addressText = sub,
                openState = null,
                savedRole = savedRole,
            )
        } else {
            val facts = computePoiFacts(place, now, mKey, descriptions[index].getString("serves"))
            val split = facts.split
            val localKind = localizedPlaceKind(split.kind, language)
            val titleText = localizedPlaceTitle(place, language, split.kind)
            val serves =
                facts.dish
                    .takeIf {
                        it.isNotEmpty() && foldFast(it) != foldFast(split.kind) && foldFast(it) != foldFast(localKind)
                    }
                    .orEmpty()
            val kindAlreadyInTitle = isKindRepeatedInTitle(titleText, split.kind, localKind)
            val addressDisplay =
                (if (split.kind.isBlank() && split.address.isNotBlank()) {
                        localizedPlaceDetail(split.address, language)
                    } else {
                        split.address
                    })
                    .takeUnless { it.equals(titleText, ignoreCase = true) }
                    .orEmpty()
            val kindLine =
                listOfNotNull(
                        localKind.takeIf { it.isNotBlank() && !kindAlreadyInTitle },
                        serves.takeIf { it.isNotBlank() },
                    )
                    .joinToString(", ")
            val subParts =
                buildList(4) {
                    if (localKind.isNotBlank() && !kindAlreadyInTitle) add(localKind)
                    if (serves.isNotBlank()) add(serves)
                    if (dist.isNotBlank()) add(dist)
                    if (addressDisplay.isNotBlank()) add(addressDisplay)
                }
            PreparedPlaceRow(
                key = stablePlaceKey(prefix, index, place),
                place = place,
                titleText = titleText,
                badge = badge,
                isStation = false,
                isPlaceDest = dest,
                subtitleText = subParts.joinToString(" \u00b7 "),
                distanceText = dist,
                kindLine = kindLine,
                addressText = addressDisplay,
                openState = facts.open,
                savedRole = savedRole,
            )
        }
    }
}
