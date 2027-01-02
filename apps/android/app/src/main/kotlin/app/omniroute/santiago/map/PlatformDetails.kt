package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.storage.metres
import kante.v1.Coord
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

/** The sparse PLF2 table uses exact E5 quay coordinates, never a nearest-neighbour match. */
internal class PlatformDetails
private constructor(
    private val tramMarks: Map<Long, Map<String, Coord>>,
) {
    /** This is a line's measured cab stop, not the centre of the tram. Reject outlying marks. */
    fun tramMark(line: String, point: Coord): Coord? {
        if (!point.usable()) return null
        return tramMarks[point.keyE5()]?.get(line)?.takeIf { metres(it, point) <= 5.0 }
    }

    companion object {
        fun read(header: JSONObject): PlatformDetails {
            val marks = HashMap<Long, Map<String, Coord>>()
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
            return PlatformDetails(marks)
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
