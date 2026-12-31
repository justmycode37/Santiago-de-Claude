package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Mode
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal data class SectorSign(val name: String, val x: Int, val y: Int)

internal data class PlatformSigns(val uic: String, val ref: String, val signs: List<SectorSign>)

internal data class PlatformApproach(
    val point: Coord,
    val sectors: PlatformSigns,
) {
    private val eastScale = 111_195.0 * kotlin.math.cos(Math.toRadians(point.lat))
    val labels = sectors.signs
    val coordinates =
        DoubleArray(labels.size * 2) { i ->
            val sign = labels[i / 2]
            (if (i % 2 == 0) sign.y else sign.x) / 100_000.0
        }
    val pixels = DoubleArray(coordinates.size)

    fun nearby(latitude: Double, longitude: Double): Boolean {
        val x = (longitude - point.lon) * eastScale
        val y = (latitude - point.lat) * 111_195.0
        return x * x + y * y <= 90 * 90
    }
}

/** The two sparse PLF2 tables use exact E5 quay coordinates, never a nearest-neighbour match. */
internal class PlatformDetails
private constructor(
    private val sectors: Map<Long, PlatformSigns>,
    private val tramMarks: Map<Long, Map<String, Coord>>,
) {
    fun signsAt(point: Coord): PlatformSigns? = sectors[point.keyE5()]

    /** This is a line's measured cab stop, not the centre of the tram. Reject outlying marks. */
    fun cabMark(line: Line, point: Coord): Coord? =
        if (line.mode == Mode.MODE_TRAM) tramMark(line.name, point) else null

    fun tramMark(line: String, point: Coord): Coord? {
        if (!point.usable()) return null
        return tramMarks[point.keyE5()]?.get(line)?.takeIf { metres(it, point) <= 5.0 }
    }

    companion object {
        fun read(header: JSONObject): PlatformDetails {
            val sectors = HashMap<Long, PlatformSigns>()
            val marks = HashMap<Long, Map<String, Coord>>()
            header.optJSONObject("sectors")?.let { source ->
                for (key in source.keys()) {
                    val id = parseE5(key) ?: continue
                    val group = source.optJSONArray(key) ?: continue
                    val uic = group.opt(0) as? String ?: continue
                    val ref = group.opt(1) as? String ?: continue
                    val points = group.optJSONArray(2) ?: continue
                    val signs = ArrayList<SectorSign>()
                    for (i in 0 until points.length()) {
                        val row = points.optJSONArray(i) ?: continue
                        val label = row.opt(0) as? String ?: continue
                        val x = row.x(1) ?: continue
                        val y = row.y(2) ?: continue
                        if (label.length in 1..8 && signs.size < 64) signs.add(SectorSign(label, x, y))
                    }
                    if (signs.isNotEmpty()) sectors[id] = PlatformSigns(uic, ref, signs)
                }
            }
            header.optJSONObject("tramMarks")?.let { source ->
                for (key in source.keys()) {
                    val id = parseE5(key) ?: continue
                    val lines = source.optJSONObject(key) ?: continue
                    val perLine = HashMap<String, Coord>()
                    for (line in lines.keys()) {
                        val mark = lines.optJSONArray(line) ?: continue
                        val x = mark.x(0) ?: continue
                        val y = mark.y(1) ?: continue
                        perLine[line] = coord(y / 100000.0, x / 100000.0)
                    }
                    if (perLine.isNotEmpty()) marks[id] = perLine
                }
            }
            return PlatformDetails(sectors, marks)
        }

        private fun JSONArray.x(index: Int) = optInt(index, Int.MIN_VALUE).takeIf { it in 400000..1300000 }

        private fun JSONArray.y(index: Int) = optInt(index, Int.MIN_VALUE).takeIf { it in 4400000..4900000 }

        private fun parseE5(value: String): Long? {
            val x = value.substringBefore(',').toIntOrNull() ?: return null
            val y = value.substringAfter(',', "").toIntOrNull() ?: return null
            return keyE5(x, y)
        }
    }
}

internal fun Coord.xE5() = (lon * 100_000).roundToInt()

internal fun Coord.yE5() = (lat * 100_000).roundToInt()

private fun Coord.keyE5() = keyE5(xE5(), yE5())

private fun keyE5(x: Int, y: Int) = (x.toLong() shl 32) or (y.toLong() and 0xffffffffL)
