package app.omniroute.santiago.journeys

import androidx.compose.ui.graphics.Color
import java.util.Locale
import kante.v1.Line
import kante.v1.Mode

/** Badge background, text, then the line on a light and a dark ground, as #RRGGBB. */
data class LineColors(val bg: String, val fg: String, val line: String, val dline: String, val edge: String = "", val dedge: String = "")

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

internal data class LineChoice(val color: LineColors, val ends: List<String> = emptyList())

internal typealias LineTable = Map<String, Map<String, List<LineChoice>>>

// Available even before the asset has loaded.
private val sbb = LineColors("#EB0000", "#FFFFFF", "#EB0000", "#EB0000")
private val plain = LineColors("#5B6370", "#FFFFFF", "#5B6370", "#5B6370")

internal fun parseRgb(hex: String): Int = hex.removePrefix("#").toIntOrNull(16) ?: 0x5B6370

internal fun badgeEdgeColor(colors: LineColors, dark: Boolean): Color? =
    (if (dark) colors.dedge else colors.edge).takeIf { it.isNotEmpty() }?.let { Color(0xFF000000L or parseRgb(it).toLong()) }

internal fun colorsFor(line: Line, headsign: String, table: LineTable): LineColors {
    val (category, name) = lineParts(line)
    val long = category in longDistance
    val hasNumber = numbered.containsMatchIn(name)
    val fallback = if (long || category in fastRegional || category in railway && !hasNumber) sbb else plain
    val entries = table[line.operator.trim().lowercase(Locale.ROOT)] ?: return fallback
    fun entry(ref: String) = entries[ref.replace(spaces, "").uppercase(Locale.ROOT).replace(leadingZero, "")]
    val candidate = if (long || !hasNumber) null else entry(category + name) ?: entry(name)
    val matched = candidate?.firstOrNull { choice ->
        choice.ends.isEmpty() || headsign.split(" | ").any { it in choice.ends }
    }
    return matched?.color ?: entries["*"]?.firstOrNull()?.color ?: fallback
}

fun lineColors(line: Line, headsign: String = ""): LineColors = colorsFor(line, headsign, JourneyData.colors)
