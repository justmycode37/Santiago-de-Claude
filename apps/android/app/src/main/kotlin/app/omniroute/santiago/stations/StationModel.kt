package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot

/** A point in a model's local frame, metres (x = east, y = north). */
data class XY(val x: Double, val y: Double) {
    operator fun plus(o: XY) = XY(x + o.x, y + o.y)

    operator fun minus(o: XY) = XY(x - o.x, y - o.y)

    operator fun times(f: Double) = XY(x * f, y * f)

    val length: Double
        get() = hypot(x, y)

    companion object {
        val ZERO = XY(0.0, 0.0)
    }
}

/** A point with its level (the OpenStreetMap level number; fractional on stairs and ramps). */
data class XYL(val x: Double, val y: Double, val level: Double) {
    val xy: XY
        get() = XY(x, y)
}

/**
 * The station 3D models (stations3d/SCHEMA.md in the web app): the walking graph, floors, platforms, stairs, escalators
 * and lifts of a station complex, in a local frame in metres around [origin] (x = east, y = north).
 */
object Station3D {
    /** Closed when `from <= day < until`; a missing bound is open-ended. `closed: true` (old models): always. */
    data class Closure(val from: String? = null, val until: String? = null, val note: String? = null) {
        fun active(day: String): Boolean {
            val f = validDay(from)
            val u = validDay(until)
            return (f == null || f <= day) && (u == null || day < u)
        }

        companion object {
            fun validDay(s: String?): String? {
                if (s == null || s.length < 10) return null
                val d = s.substring(0, 10)
                val ok = d.withIndex().all { (i, ch) -> if (i == 4 || i == 7) ch == '-' else ch in '0'..'9' }
                return if (ok) d else null
            }

            internal fun of(v: Any?): Closure? =
                when (v) {
                    true -> Closure()
                    is Map<*, *> -> {
                        val m = v.obj()!!
                        Closure(m.str("from"), m.str("until"), m.str("note"))
                    }
                    else -> null
                }
        }
    }

    data class Notice(val text: String, val from: String? = null, val until: String? = null)

    data class Level(val id: Double, val z: Double, val name: String)

    enum class AreaKind {
        PLATFORM,
        FLOOR,
        ROOM,
        PLAZA,
        OTHER,
    }

    data class Area(
        val level: Double,
        val kind: AreaKind,
        val ring: List<XY>,
        val holes: List<List<XY>> = emptyList(),
        val refs: List<String> = emptyList(),
        val name: String = "",
        val closed: Closure? = null,
    )

    data class Track(val level: Double, val line: List<XY>, val ref: String? = null, val kind: String? = null)

    /** Stairs, an escalator or a ramp ([line]), or a lift ([xy] and [levels]). */
    data class Connector(
        val kind: String,
        val line: List<XYL> = emptyList(),
        val width: Double = 2.0,
        val oneway: String? = null,
        val xy: XY? = null,
        val levels: List<Double> = emptyList(),
        val name: String = "",
        val closed: Closure? = null,
    )

    /** A platform or stop edge of the complex, tied to the graph. */
    data class Stop(
        val uic: String,
        val ref: String,
        val mode: String = "train",
        val name: String = "",
        val level: Double = 0.0,
        val xy: XY,
        val node: Int,
        val nodes: List<Int> = emptyList(),
        val closed: Closure? = null,
        val note: String? = null,
        val at: XY? = null,
    ) {
        val isTrain: Boolean
            get() = mode in TRAIN_MODES
    }

    data class Sector(val ref: String, val name: String, val xy: XY?, val node: Int? = null)

    data class SectorSpan(val ref: String, val name: String, val a: XY, val b: XY, val line: List<XY>? = null)

    data class Entrance(val name: String, val level: Double, val xy: XY, val node: Int, val closed: Closure? = null)

    data class Poi(val kind: String, val name: String, val level: Double, val xy: XY)

    /**
     * Something the model has measured in place: a sector sign (`mount` hang or stand, `name` its letters, "A|B"), a
     * station clock, a ticket machine, the meeting point. `heading`: compass bearing of its face (0 = north,
     * clockwise).
     */
    data class Prop(
        val kind: String,
        val xy: XY,
        val level: Double,
        val ref: String? = null,
        val name: String? = null,
        val mount: String? = null,
        val heading: Double? = null,
    )

    /** An edge of the walking graph. `len`: horizontal metres; undirected unless [oneway] (then only a → b). */
    data class Edge(
        val a: Int,
        val b: Int,
        val kind: String = "walk",
        val len: Double? = null,
        val oneway: Boolean = false,
        val name: String = "",
        val outdoor: Boolean = false,
        val wheelchair: Boolean? = null,
        val incline: Double? = null,
        val closed: Closure? = null,
        /** The builder made this link up (OpenStreetMap has no path there). */
        val inferred: Boolean = false,
    )

    data class Graph(val nodes: List<XYL>, val edges: List<Edge>)

    /**
     * Surveyed 3D roof, canopy or building triangle mesh (`positions`: x, y, z triples in local metres; `indices`:
     * triangle corners).
     */
    data class ShellMesh(
        val kind: String,
        val positions: DoubleArray,
        val indices: IntArray,
        val name: String = "",
    ) {
        override fun equals(other: Any?): Boolean =
            other is ShellMesh &&
                kind == other.kind &&
                name == other.name &&
                positions.contentEquals(other.positions) &&
                indices.contentEquals(other.indices)

        override fun hashCode(): Int {
            var h = kind.hashCode()
            h = 31 * h + name.hashCode()
            h = 31 * h + positions.contentHashCode()
            h = 31 * h + indices.contentHashCode()
            return h
        }
    }

    /** A station complex: `stations3d/<key>.js`. */
    data class Model(
        val key: String,
        val name: String,
        val built: String = "",
        val attribution: List<String> = emptyList(),
        val notices: List<Notice> = emptyList(),
        val origin: XY = XY.ZERO,
        val uics: List<String> = emptyList(),
        val levels: List<Level>,
        val areas: List<Area> = emptyList(),
        val tracks: List<Track> = emptyList(),
        val connectors: List<Connector> = emptyList(),
        val stops: List<Stop> = emptyList(),
        val sectors: List<Sector> = emptyList(),
        val sectorSpans: List<SectorSpan> = emptyList(),
        val entrances: List<Entrance> = emptyList(),
        val pois: List<Poi> = emptyList(),
        val graph: Graph,
        val props: List<Prop> = emptyList(),
        val shellMesh: List<ShellMesh> = emptyList(),
        val layoutNote: String? = null,
    ) {
        private val kx: Double
            get() = 111_320.0 * cos(Math.toRadians(origin.y))

        /** Local metres of a WGS 84 position. */
        fun toLocal(lat: Double, lng: Double): XY = XY((lng - origin.x) * kx, (lat - origin.y) * KY)

        /** [lat, lng] of a local point. */
        fun toLatLng(p: XY): Pair<Double, Double> = Pair(origin.y + p.y / KY, origin.x + p.x / kx)

        /** Metres above level 0 for a level number: piecewise linear through `levels[].z`. */
        fun z(level: Double): Double = height(level, levels)

        /** The nearest whole level's entry. */
        fun levelInfo(level: Double): Level? {
            val best = levels.minByOrNull { abs(it.id - level) } ?: return null
            return if (abs(best.id - level) < 0.5) best else null
        }

        fun activeNotices(day: String): List<Notice> = notices.filter { n ->
            if (n.text.isEmpty()) false
            else if (Closure.validDay(n.from) == null && Closure.validDay(n.until) == null) true
            else Closure(n.from, n.until).active(day)
        }

        /** Platform refs ("7", "12") of the train platforms, sorted. */
        val platformRefs: List<String> by lazy {
            stops
                .filter { it.isTrain && it.ref.isNotEmpty() }
                .map { it.ref }
                .toSet()
                .sortedWith { a, b ->
                    val ia = StationRouter.platformKey(a).toIntOrNull()
                    val ib = StationRouter.platformKey(b).toIntOrNull()
                    if (ia != null && ib != null && ia != ib) ia.compareTo(ib) else naturalCompare(a, b)
                }
        }
    }

    internal val TRAIN_MODES = setOf("train", "cable", "cableway", "rack", "funicular")
    private const val KY = 110_540.0

    /** Piecewise linear interpolation of a level number through the levels' heights (4.5 m a level without them). */
    fun height(level: Double, levels: List<Level>): Double {
        val lv = levels.filter { it.id.isFinite() && it.z.isFinite() }
        if (lv.isEmpty()) return level * 4.5
        if (lv.size == 1) return lv[0].z + (level - lv[0].id) * 4.5
        var i = 0
        while (i < lv.size - 2 && level > lv[i + 1].id) i++
        val a = lv[i]
        val b = lv[i + 1]
        return a.z + (level - a.id) * (b.z - a.z) / (b.id - a.id)
    }

    // MARK: Parsing

    /** Reads a model from the JSON value of `stations3d/<key>.js`. */
    fun parseModel(v: Any?): Model {
        val m = v.obj() ?: throw StationScript.Failure("not an object")
        val key = m.str("key") ?: throw StationScript.Failure("no key")
        val g = m["graph"].obj() ?: throw StationScript.Failure("no graph")
        return Model(
            key = key,
            name = m.str("name") ?: key,
            built = m.str("built") ?: "",
            attribution = m["attribution"].list().mapNotNull { it as? String },
            notices =
                m["notices"].list().mapNotNull { n ->
                    when (n) {
                        is String -> Notice(n)
                        is Map<*, *> -> n.obj()!!.let { Notice(it.str("text") ?: "", it.str("from"), it.str("until")) }
                        else -> null
                    }
                },
            origin = m["origin"].xy() ?: XY.ZERO,
            uics = m["uics"].list().mapNotNull { (it as? String) ?: (it as? Double)?.toLong()?.toString() },
            levels = parseLevels(m["levels"]),
            areas =
                m["areas"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { a ->
                        Area(
                            level = normZero(a.num("level") ?: 0.0),
                            kind =
                                when (a.str("kind")) {
                                    "platform" -> AreaKind.PLATFORM
                                    "floor" -> AreaKind.FLOOR
                                    "room" -> AreaKind.ROOM
                                    "plaza" -> AreaKind.PLAZA
                                    else -> AreaKind.OTHER
                                },
                            ring = a["ring"].xys(),
                            holes = a["holes"].list().map { it.xys() },
                            refs =
                                a["refs"].list().mapNotNull {
                                    (it as? String) ?: (it as? Double)?.let { d -> fmtNum(d) }
                                },
                            name = a.str("name") ?: "",
                            closed = Closure.of(a["closed"]),
                        )
                    },
            tracks =
                m["tracks"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { t ->
                        Track(normZero(t.num("level") ?: 0.0), t["line"].xys(), t.loose("ref"), t.str("kind"))
                    },
            connectors =
                m["connectors"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { c ->
                        Connector(
                            kind = c.str("kind") ?: "",
                            line =
                                c["line"].list().mapNotNull { p ->
                                    p.doubles()
                                        .takeIf { it.size >= 2 }
                                        ?.let { XYL(it[0], it[1], normZero(it.getOrElse(2) { 0.0 })) }
                                },
                            width = c.num("width") ?: 2.0,
                            oneway = c.str("oneway"),
                            xy = c["xy"].xy(),
                            levels = c["levels"].doubles().map(::normZero),
                            name = c.str("name") ?: "",
                            closed = Closure.of(c["closed"]),
                        )
                    },
            stops =
                m["stops"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { s ->
                        Stop(
                            uic = s.loose("uic") ?: "",
                            ref = s.loose("ref") ?: "",
                            mode = s.str("mode") ?: "",
                            name = s.str("name") ?: "",
                            level = normZero(s.num("level") ?: 0.0),
                            xy = s["xy"].xy() ?: XY.ZERO,
                            node = s.int("node") ?: -1,
                            nodes = s["nodes"].doubles().map { it.toInt() },
                            closed = Closure.of(s["closed"]),
                            note = s.str("note"),
                            at = s["at"].xy(),
                        )
                    },
            sectors =
                m["sectors"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { s ->
                        Sector(s.loose("ref") ?: "", s.loose("name") ?: "", s["xy"].xy(), s.int("node"))
                    },
            sectorSpans =
                m["sectorSpans"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { s ->
                        SectorSpan(
                            s.loose("ref") ?: "",
                            s.loose("name") ?: "",
                            s["a"].xy() ?: XY.ZERO,
                            s["b"].xy() ?: XY.ZERO,
                            s["line"].takeIf { it != null }?.xys(),
                        )
                    },
            entrances =
                m["entrances"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { e ->
                        Entrance(
                            e.str("name") ?: "",
                            normZero(e.num("level") ?: 0.0),
                            e["xy"].xy() ?: XY.ZERO,
                            e.int("node") ?: -1,
                            Closure.of(e["closed"]),
                        )
                    },
            pois =
                m["pois"]
                    .list()
                    .mapNotNull { it.obj() }
                    .map { p ->
                        Poi(
                            p.str("kind") ?: "",
                            p.str("name") ?: "",
                            normZero(p.num("level") ?: 0.0),
                            p["xy"].xy() ?: XY.ZERO,
                        )
                    },
            graph =
                Graph(
                    nodes =
                        g["nodes"].list().map { p ->
                            p.doubles().let {
                                if (it.size >= 2) XYL(it[0], it[1], normZero(it.getOrElse(2) { 0.0 }))
                                else XYL(0.0, 0.0, 0.0)
                            }
                        },
                    edges =
                        g["edges"]
                            .list()
                            .mapNotNull { it.obj() }
                            .map { e ->
                                Edge(
                                    a = e.int("a") ?: -1,
                                    b = e.int("b") ?: -1,
                                    kind = e.str("kind") ?: "walk",
                                    len = e.num("len"),
                                    oneway = e.bool("oneway") ?: false,
                                    name = e.str("name") ?: "",
                                    outdoor = e.bool("outdoor") ?: false,
                                    wheelchair = e.bool("wheelchair"),
                                    incline = e.num("incline"),
                                    closed = Closure.of(e["closed"]),
                                    inferred = e.bool("inferred") ?: false,
                                )
                            },
                ),
            props =
                m["props"]
                    .list()
                    .mapNotNull { it.obj() }
                    .mapNotNull { p ->
                        val xy = p["xy"].xy() ?: return@mapNotNull null
                        Prop(
                            p.str("kind") ?: return@mapNotNull null,
                            xy,
                            normZero(p.num("level") ?: 0.0),
                            p.loose("ref"),
                            p.loose("name"),
                            p.str("mount"),
                            p.num("heading"),
                        )
                    },
            shellMesh =
                m["shellMesh"]
                    .list()
                    .mapNotNull { it.obj() }
                    .mapNotNull { sm ->
                        val rawPos = sm["positions"].list()
                        val pos = sm["positions"].doubles()
                        if (pos.size != rawPos.size || pos.size < 9 || pos.size % 3 != 0) return@mapNotNull null
                        val vCount = pos.size / 3
                        val rawIdxList = sm["indices"].list()
                        val rawIdx = sm["indices"].doubles()
                        if (rawIdx.size != rawIdxList.size || rawIdx.size < 3 || rawIdx.size % 3 != 0)
                            return@mapNotNull null
                        val idx = IntArray(rawIdx.size)
                        for (i in rawIdx.indices) {
                            val vi = rawIdx[i].toInt()
                            if (vi < 0 || vi >= vCount || rawIdx[i] != vi.toDouble()) return@mapNotNull null
                            idx[i] = vi
                        }
                        ShellMesh(sm.str("kind") ?: "roof", pos.toDoubleArray(), idx, sm.str("name") ?: "")
                    },
            layoutNote = m.str("layoutNote"),
        )
    }

    internal fun parseLevels(v: Any?): List<Level> =
        v.list()
            .mapNotNull { it.obj() }
            .mapNotNull { l ->
                val id = l.num("id") ?: return@mapNotNull null
                Level(normZero(id), l.num("z") ?: 0.0, l.str("name") ?: "")
            }
            .sortedBy { it.id }

    /** Canonicalizes `-0.0` to `0.0` so boxed `Double` level keys compare and hash identically. */
    internal fun normZero(d: Double): Double = if (d == 0.0) 0.0 else d

    private fun fmtNum(d: Double): String = if (d == Math.floor(d)) d.toLong().toString() else d.toString()
}

/** "Platform 2" before "Platform 10"; digits compare as numbers, the rest case-insensitively. */
internal fun naturalCompare(a: String, b: String): Int {
    var i = 0
    var j = 0
    while (i < a.length && j < b.length) {
        val ca = a[i]
        val cb = b[j]
        if (ca.isDigit() && cb.isDigit()) {
            var ei = i
            while (ei < a.length && a[ei].isDigit()) ei++
            var ej = j
            while (ej < b.length && b[ej].isDigit()) ej++
            val na = a.substring(i, ei).trimStart('0')
            val nb = b.substring(j, ej).trimStart('0')
            if (na.length != nb.length) return na.length - nb.length
            val c = na.compareTo(nb)
            if (c != 0) return c
            i = ei
            j = ej
        } else {
            val c = ca.lowercaseChar().compareTo(cb.lowercaseChar())
            if (c != 0) return c
            i++
            j++
        }
    }
    return (a.length - i) - (b.length - j)
}
