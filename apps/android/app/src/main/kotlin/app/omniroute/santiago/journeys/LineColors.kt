package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.LineWire
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.util.concurrent.ConcurrentHashMap
import kante.v1.Line
import org.json.JSONArray
import org.json.JSONObject

/** Badge background, text, then the line on a light and a dark ground, as #RRGGBB. */
data class LineColors(
    val bg: String,
    val fg: String,
    val line: String,
    val dline: String,
    val edge: String? = null,
    val darkEdge: String? = null,
)

internal typealias ShownLine = LineWire.Shown

internal fun Line.lineRequest() =
    JSONObject().put("mode", modeValue).put("name", name).put("category", category).put("operator", operator)

private fun ask(what: String, data: JSONObject) = Rules.ask(RuleName.LINE, JSONObject().put(what, data)) as JSONObject

/** A vehicle map asks for the same lines on each frame. Cache the Rust reply for subsequent draws. */
private val shown = ConcurrentHashMap<Pair<Line, String?>, ShownLine>()
private val colours = ConcurrentHashMap<Pair<Line, String>, LineColors>()

internal fun shownLine(line: Line, board: String? = null): ShownLine {
    val key = line to board
    shown[key]?.let {
        return it
    }
    val value = ShownLine.read(ask("show", line.lineRequest().put("board", board)))
    if (shown.size >= 2000) shown.clear()
    shown[key] = value
    return value
}

fun lineLabel(line: Line): String = shownLine(line).label

private fun palette(input: JSONObject): LineColors {
    val c = LineWire.Palette.read(ask("paint", input))
    fun hex(value: Int) = "#" + value.toString(16).padStart(6, '0').uppercase()
    return LineColors(hex(c.bg), hex(c.fg), hex(c.line), hex(c.darkLine), c.edge?.let(::hex), c.darkEdge?.let(::hex))
}

internal fun colorsOf(bg: Int, text: Int? = null): LineColors = palette(JSONObject().put("bg", bg).put("text", text))

internal fun colorsFor(line: Line, headsign: String, table: Map<String, Map<String, String>>): LineColors =
    palette(line.lineRequest().put("to", headsign).put("table", JSONObject(table)))

fun lineColors(line: Line, headsign: String = ""): LineColors {
    val key = line to headsign
    colours[key]?.let {
        return it
    }
    val value = palette(line.lineRequest().put("to", headsign))
    if (colours.size >= 2000) colours.clear()
    colours[key] = value
    return value
}

private val ratios = ConcurrentHashMap<Pair<Int, Int>, Double>()

internal fun lineContrast(a: Int, b: Int): Double {
    val key = (a and 0xffffff) to (b and 0xffffff)
    ratios[key]?.let {
        return it
    }
    val input = JSONObject().put("contrast", JSONArray().put(key.first).put(key.second))
    val ratio = (Rules.ask(RuleName.LINE, input) as Number).toDouble()
    if (ratios.size >= 2000) ratios.clear()
    ratios[key] = ratio
    return ratio
}
