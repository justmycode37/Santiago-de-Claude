package app.omniroute.santiago.sports

import kotlin.math.PI
import kotlin.math.cos

/** Skiing or mountain biking: the same screens, two data sets (`public/ski/`, `public/mtb/`). */
enum class Sport(val folder: String) {
    SKI("ski"),
    BIKE("mtb"),
}

/** One entry of `areas.json`: an area's id, name and box. */
data class AreaInfo(
    val id: String,
    val name: String,
    val west: Double,
    val south: Double,
    val east: Double,
    val north: Double,
) {
    /** The name up to its first "/": "4 Vallées – Verbier" of "4 Vallées – Verbier/La Tzoumaz/…". */
    val shortName
        get() = name.substringBefore('/').trim()

    val centerLon
        get() = (west + east) / 2

    val centerLat
        get() = (south + north) / 2

    val sizeDeg2
        get() = (east - west) * (north - south)

    fun contains(lon: Double, lat: Double, marginM: Double = 0.0) = inBox(lon, lat, west, south, east, north, marginM)

    /** Metres from the area's box to a point: 0 inside. */
    fun distanceM(lon: Double, lat: Double): Double {
        val k = cos(lat * PI / 180)
        val dx = maxOf(west - lon, 0.0, lon - east) * k
        val dy = maxOf(south - lat, 0.0, lat - north)
        return Math.hypot(dx, dy) * M_PER_DEG
    }
}

/**
 * An aerialway. `joined`: it goes on from a piece of the same lift drawn apart (ridden on, no wait); `unconfirmed`: a
 * bike lift with no bike tag.
 */
class Lift(
    val name: String,
    val kind: String,
    val line: Line,
    val seconds: Int,
    val joined: Boolean,
    val unconfirmed: Boolean,
)

/**
 * A run or a trail. `grade`: skiing 0 novice … 5 freeride, biking S0 … S5, -1 untagged. Ski runs are one way (drawn
 * downhill) unless `twoWay`; bike trails both ways unless `oneWay`. `kind` is the bike trail's highway kind.
 */
class Track(
    val name: String,
    val ref: String,
    val grade: Int,
    val kind: String,
    val oneWay: Boolean,
    val twoWay: Boolean,
    val line: Line,
) {
    val label
        get() = name.ifEmpty { ref }
}

class Spot(val name: String, val kind: String, val lon: Double, val lat: Double)

/** One file of `ski/` or `mtb/`. */
class Area(
    val sport: Sport,
    val name: String,
    val west: Double,
    val south: Double,
    val east: Double,
    val north: Double,
    val lifts: List<Lift>,
    val tracks: List<Track>,
    val spots: List<Spot>,
) {
    val shortName
        get() = name.substringBefore('/').trim()

    /** Total length of the graded runs or trails, metres. */
    val gradedKm: Double by lazy {
        var m = 0.0
        for (t in tracks) if (sport == Sport.SKI || t.grade >= 0 || t.ref.isNotEmpty()) m += t.line.lengthM()
        m / 1000
    }

    /** Metres of the runs/trails of each grade (index = grade 0..5), the last entry the untagged ones. */
    val metresByGrade: DoubleArray by lazy {
        val out = DoubleArray(7)
        for (t in tracks) out[if (t.grade in 0..5) t.grade else 6] += t.line.lengthM()
        out
    }
}

// ---- parsing the files built by tools/build_ski.py and tools/build_mtb.py ----

private val SKI_GRADES = listOf("novice", "easy", "intermediate", "advanced", "expert", "freeride")

internal fun parseAreaList(text: String): List<AreaInfo> {
    val list = MiniJson.parse(text) as? List<*> ?: return emptyList()
    return list.mapNotNull { e ->
        val o = e as? Map<*, *> ?: return@mapNotNull null
        val id = o["id"] as? String ?: return@mapNotNull null
        val b = (o["b"] as? List<*>)?.mapNotNull { (it as? Double) } ?: return@mapNotNull null
        if (b.size != 4) return@mapNotNull null
        AreaInfo(id, o["n"] as? String ?: id, b[0], b[1], b[2], b[3])
    }
}

private fun line(c: Any?, withHeight: Boolean): Line? {
    val pts = c as? List<*> ?: return null
    if (pts.size < 2) return null
    val lon = DoubleArray(pts.size)
    val lat = DoubleArray(pts.size)
    val z = if (withHeight) DoubleArray(pts.size) else null
    for ((i, p) in pts.withIndex()) {
        val q = p as? List<*> ?: return null
        lon[i] = q.getOrNull(0) as? Double ?: return null
        lat[i] = q.getOrNull(1) as? Double ?: return null
        if (z != null) z[i] = (q.getOrNull(2) as? Double) ?: 0.0
    }
    return Line(lon, lat, z)
}

/** An area file; lines or places that are not as the build writes them are left out, never guessed. */
internal fun parseArea(sport: Sport, text: String): Area? {
    val o = MiniJson.parse(text) as? Map<*, *> ?: return null
    val b = (o["b"] as? List<*>)?.mapNotNull { it as? Double } ?: return null
    if (b.size != 4) return null
    val bike = sport == Sport.BIKE
    val lifts =
        (o["lifts"] as? List<*>).orEmpty().mapNotNull { e ->
            val m = e as? Map<*, *> ?: return@mapNotNull null
            val l = line(m["c"], false) ?: return@mapNotNull null
            Lift(
                m["n"] as? String ?: "",
                m["k"] as? String ?: "chair_lift",
                l,
                ((m["s"] as? Double) ?: 0.0).toInt(),
                m["j"] != null,
                m["u"] != null,
            )
        }
    val tracks =
        (o[if (bike) "trails" else "pistes"] as? List<*>).orEmpty().mapNotNull { e ->
            val m = e as? Map<*, *> ?: return@mapNotNull null
            val l = line(m["c"], bike) ?: return@mapNotNull null
            val grade = if (bike) ((m["d"] as? Double)?.toInt() ?: -1) else SKI_GRADES.indexOf(m["d"] as? String)
            Track(
                m["n"] as? String ?: "",
                m["r"] as? String ?: "",
                grade,
                m["k"] as? String ?: "",
                m["o"] != null,
                m["w"] != null,
                l,
            )
        }
    val spots =
        (o["places"] as? List<*>).orEmpty().mapNotNull { e ->
            val m = e as? Map<*, *> ?: return@mapNotNull null
            val c = m["c"] as? List<*> ?: return@mapNotNull null
            val lon = c.getOrNull(0) as? Double ?: return@mapNotNull null
            val lat = c.getOrNull(1) as? Double ?: return@mapNotNull null
            Spot(m["n"] as? String ?: "", m["k"] as? String ?: "", lon, lat)
        }
    return Area(sport, o["n"] as? String ?: "", b[0], b[1], b[2], b[3], lifts, tracks, spots)
}

/** One entry of `ski/maps.json`: the lift company's own piste map picture or page. Only its address is used here. */
internal fun parsePisteMapLinks(text: String): Map<String, List<String>> {
    val o = MiniJson.parse(text) as? Map<*, *> ?: return emptyMap()
    val out = HashMap<String, List<String>>()
    for ((k, v) in o) {
        val id = k as? String ?: continue
        val entries = if (v is List<*>) v else listOf(v)
        val urls = entries.mapNotNull {
            ((it as? Map<*, *>)?.get("url") as? String)?.takeIf { u -> u.startsWith("https://") }
        }
        if (urls.isNotEmpty()) out[id] = urls
    }
    return out
}

// ---- a minimal JSON reader: no boxing of the 400,000 numbers an area file holds into JSONArrays ----

internal object MiniJson {
    /**
     * Objects as Map, arrays as List, numbers as Double, strings, true/false as Boolean, null; null for text that is
     * not JSON.
     */
    fun parse(text: String): Any? =
        try {
            val p = Reader(text)
            p.skip()
            val v = p.value()
            p.skip()
            if (p.i != text.length) null else v
        } catch (_: IllegalStateException) {
            null
        } catch (_: IndexOutOfBoundsException) {
            null
        } catch (_: NumberFormatException) {
            null
        }

    private class Reader(val s: String) {
        var i = 0

        fun skip() {
            while (i < s.length && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++
        }

        fun value(): Any? {
            skip()
            return when (val c = s[i]) {
                '{' -> obj()
                '[' -> arr()
                '"' -> str()
                't' -> lit("true", true)
                'f' -> lit("false", false)
                'n' -> lit("null", null)
                else -> if (c == '-' || c in '0'..'9') num() else error("bad json at $i")
            }
        }

        fun lit(word: String, v: Any?): Any? {
            if (!s.startsWith(word, i)) error("bad literal at $i")
            i += word.length
            return v
        }

        fun num(): Double {
            val a = i
            i++
            while (
                i < s.length &&
                    (s[i] in '0'..'9' || s[i] == '.' || s[i] == 'e' || s[i] == 'E' || s[i] == '+' || s[i] == '-')
            ) i++
            return s.substring(a, i).toDouble()
        }

        fun str(): String {
            i++
            var sb: StringBuilder? = null
            var a = i
            while (true) {
                val c = s[i]
                if (c == '"') {
                    val out = if (sb == null) s.substring(a, i) else sb.append(s, a, i).toString()
                    i++
                    return out
                }
                if (c == '\\') {
                    if (sb == null) sb = StringBuilder()
                    sb.append(s, a, i)
                    i++
                    when (val e = s[i]) {
                        'n' -> sb.append('\n')
                        't' -> sb.append('\t')
                        'r' -> sb.append('\r')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000c')
                        'u' -> {
                            sb.append(s.substring(i + 1, i + 5).toInt(16).toChar())
                            i += 4
                        }
                        else -> sb.append(e)
                    }
                    i++
                    a = i
                } else i++
            }
        }

        fun arr(): List<Any?> {
            i++
            val out = ArrayList<Any?>()
            skip()
            if (s[i] == ']') {
                i++
                return out
            }
            while (true) {
                out.add(value())
                skip()
                when (s[i++]) {
                    ',' -> continue
                    ']' -> return out
                    else -> error("bad array at $i")
                }
            }
        }

        fun obj(): Map<String, Any?> {
            i++
            val out = HashMap<String, Any?>()
            skip()
            if (s[i] == '}') {
                i++
                return out
            }
            while (true) {
                skip()
                if (s[i] != '"') error("bad key at $i")
                val k = str()
                skip()
                if (s[i++] != ':') error("bad object at $i")
                out[k] = value()
                skip()
                when (s[i++]) {
                    ',' -> continue
                    '}' -> return out
                    else -> error("bad object at $i")
                }
            }
        }
    }
}
