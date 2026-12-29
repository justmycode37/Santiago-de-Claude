package app.omniroute.santiago.journeys

import androidx.compose.ui.graphics.Color
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kante.v1.Line
import kante.v1.Mode
import kotlin.math.pow
import kotlin.math.roundToInt

/** Badge background, text, then the line on a light and a dark ground, as #RRGGBB. */
data class LineColors(val bg: String, val fg: String, val line: String, val dline: String)

private val longDistance =
    setOf("IC", "ICE", "ICN", "EC", "IR", "RJ", "RJX", "TGV", "NJ", "EN", "PE", "GEX", "BEX", "VAE", "EXT")
private val fastRegional = setOf("RE", "IRE", "RB", "TER")
private val railway = longDistance + fastRegional + setOf("S", "SN", "R")
private val tram = setOf("T", "TRAM", "M")
private val boat = setOf("BAT", "FAE", "BAV")
private val cable = setOf("FUN", "PB", "GB", "SL", "LB", "ASC")
private val unprefixed = setOf("T", "TRAM", "B", "BUS")
private val leadingZero = Regex("^0+(?=\\d)")
private val spaces = Regex("\\s+")
private val numbered = Regex("[A-Za-z0-9]")

// The same mode/category fallback as engine-journey.ts. Some lines have a category of another
// mode or a repeated category (name IC61, category IC), and a bus may be numbered "000063".
private fun lineParts(line: Line): Pair<String, String> {
    val category = line.category.uppercase(Locale.ROOT)
    val name = line.name.trim()
    val fallback =
        when (line.mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> if (category !in railway) "R" else null
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> if (category !in tram) "T" else null
            Mode.MODE_BOAT -> if (category !in boat) "BAT" else null
            Mode.MODE_CABLEWAY,
            Mode.MODE_FUNICULAR,
            Mode.MODE_LIFT -> if (category !in cable) "FUN" else null
            else -> if (category in railway || category in tram || category in boat || category in cable) "B" else null
        }
    val number =
        if (fallback == null && name.startsWith(category, ignoreCase = true)) name.drop(category.length).trim()
        else name
    return (fallback ?: category) to number
}

fun lineLabel(line: Line): String {
    val (category, name) = lineParts(line)
    val number = name.replace(leadingZero, "")
    return when {
        !numbered.containsMatchIn(number) -> category.ifEmpty { "B" }
        category in unprefixed || category.isEmpty() -> number
        category == "S" || category == "SN" -> category + number
        else -> "$category $number"
    }
}

private const val WHITE = 0xffffff
private const val INK = 0x14161a
private const val NIGHT = 0x16191e

private fun Int.channel(shift: Int) = (this shr shift) and 255

private fun Int.hex() = "#" + toString(16).padStart(6, '0').uppercase(Locale.ROOT)

private fun Int.luminance(): Double {
    fun linear(shift: Int): Double {
        val x = channel(shift) / 255.0
        return if (x <= .03928) x / 12.92 else ((x + .055) / 1.055).pow(2.4)
    }
    return .2126 * linear(16) + .7152 * linear(8) + .0722 * linear(0)
}

private fun contrast(a: Int, b: Int): Double {
    val x = a.luminance()
    val y = b.luminance()
    return (maxOf(x, y) + .05) / (minOf(x, y) + .05)
}

internal fun parseRgb(hex: String): Int = hex.removePrefix("#").toIntOrNull(16) ?: 0x5B6370

/** Outline a badge only when it blends into the sheet. Same thresholds as the web line colours. */
internal fun badgeEdgeColor(colors: LineColors, dark: Boolean): Color? {
    val bg = parseRgb(colors.bg)
    if (contrast(bg, if (dark) NIGHT else WHITE) >= (if (dark) 1.6 else 1.25)) return null
    val fg = parseRgb(colors.fg)
    fun mix(shift: Int): Int {
        val from = bg.channel(shift)
        return (from + (fg.channel(shift) - from) * 0.45).roundToInt()
    }
    return Color(mix(16), mix(8), mix(0))
}

private fun onGround(bg: Int, fg: Int, ground: Int, to: Int, enough: Double, target: Double): Int {
    if (contrast(bg, ground) >= enough) return bg
    val r = bg.channel(16)
    val g = bg.channel(8)
    val b = bg.channel(0)
    if (maxOf(r, g, b) - minOf(r, g, b) < 30) return if (contrast(fg, ground) >= 3) fg else to
    for (fraction in 1..9) {
        fun mix(shift: Int): Int {
            val from = bg.channel(shift)
            return (from + (to.channel(shift) - from) * fraction / 10.0).roundToInt() shl shift
        }
        val mixed = mix(16) or mix(8) or mix(0)
        if (contrast(mixed, ground) >= target) return mixed
    }
    return to
}

internal fun colorsOf(bg: Int, text: Int? = null): LineColors {
    val fg =
        when {
            text != null && contrast(bg, text) >= 3 -> text
            contrast(bg, WHITE) >= 3 -> WHITE
            else -> INK
        }
    return LineColors(
        bg.hex(),
        fg.hex(),
        onGround(bg, fg, WHITE, INK, 1.25, 1.45).hex(),
        onGround(bg, fg, NIGHT, 0xf2f3f5, 2.0, 2.6).hex(),
    )
}

private val sbb = colorsOf(0xEB0000)
private val plain = colorsOf(0x5B6370)
private val known = ConcurrentHashMap<String, LineColors>()

/** Same operator + number + direction matching as apps/web/src/line-colors.ts, including split trains. */
internal fun colorsFor(line: Line, headsign: String, table: Map<String, Map<String, String>>): LineColors {
    val (category, name) = lineParts(line)
    val long = category in longDistance
    val hasNumber = numbered.containsMatchIn(name)
    val fallback = if (long || category in fastRegional || category in railway && !hasNumber) sbb else plain
    val entries = table[line.operator.trim().lowercase(Locale.ROOT)] ?: return fallback
    fun entry(ref: String) = entries[ref.replace(spaces, "").uppercase(Locale.ROOT).replace(leadingZero, "")]
    val candidate = if (long || !hasNumber) null else entry(category + name) ?: entry(name)
    val matched =
        if (candidate != null && '@' in candidate) {
            val ends = headsign.split(" | ")
            candidate
                .split('|')
                .firstOrNull { row ->
                    row.substringAfter('@').split(';').any { it in ends }
                }
                ?.substringBefore('@')
        } else candidate
    val color = matched ?: entries["*"] ?: return fallback
    return known.getOrPut(color) {
        val bg = color.substringBefore(' ').toIntOrNull(16) ?: return fallback
        colorsOf(bg, color.substringAfter(' ', "").toIntOrNull(16))
    }
}

fun lineColors(line: Line, headsign: String = ""): LineColors = colorsFor(line, headsign, JourneyData.colors)
