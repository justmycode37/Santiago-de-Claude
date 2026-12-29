package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.Prepared
import app.omniroute.santiago.stations.StationRouter.Step
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.Turn
import app.omniroute.santiago.stations.StationRouter.angleDiff
import app.omniroute.santiago.stations.StationRouter.areasAt
import app.omniroute.santiago.stations.StationRouter.platformKey
import app.omniroute.santiago.stations.StationRouter.platformRefs
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** The words of the station router: the names of places and the steps ("Take the escalator down to the underpass"). */
internal object RouterWords {
    fun levelShort(l: Double): String {
        val i = Math.round(l).toInt()
        return if (i < 0) "−${-i}" else i.toString()
    }

    private val generic =
        Regex(
            """^(the )?(underpass|subway|overpass|platforms?|platform level|terrace level|concourse level|mezzanine level|gallery level|shopping level|upper deck|lower deck|concourse|hall|station hall|main hall|ticket hall|passage|passageway|tunnel|footbridge|bridge|mezzanine|gallery|basement|lower level|upper level|lower floor|upper floor|ground floor|first floor|shops|mall|shopping centre|car park|parking|bus station|tram stop|forecourt|square|station square|terrace|deck|roof|east wing|west wing|main underpass|east underpass|west underpass|north underpass|south underpass)$""",
        )
    private val genericTail =
        Regex(
            """^[A-ZÄÖÜ][\w-]*\s+(deck|terrace|hall|underpass|overpass|passage|concourse|gallery|footbridge|mezzanine)$""",
        )
    private val levelNum = Regex("""^level\s*(-?\d+)$""")
    private val levelNumCI = Regex("""^level\s*-?\d+$""", RegexOption.IGNORE_CASE)
    private val namedLevel = Regex("""^(street|ground|track|platform) level$""")
    private val namedLevelCI = Regex("""^(street|ground|track|platform) level$""", RegexOption.IGNORE_CASE)
    private val squareRe = Regex("""(platz|place|square|plaza|piazza|hof)$""", RegexOption.IGNORE_CASE)
    private val acrossLevel = Regex("""(deck|terrace|square|platz|plaza)$""", RegexOption.IGNORE_CASE)

    private fun articledOne(name: String, first: Boolean): String {
        val n = name.trim()
        val low = n.lowercase()
        levelNum.find(low)?.let {
            return "level ${levelShort(it.groupValues[1].toDoubleOrNull() ?: 0.0)}"
        }
        if (namedLevel.containsMatchIn(low)) return low
        if (generic.containsMatchIn(low)) {
            val bare = if (low.startsWith("the ")) low.substring(4) else low
            return (if (first) "the " else "") + bare
        }
        if (first && !n.contains(",") && genericTail.containsMatchIn(n)) return "the $n"
        return n
    }

    /** A name as it reads after "to" / "through": "Underpass" → "the underpass", "Level -3" → "level −3". */
    fun articled(name: String): String {
        val parts = name.trim().split(" and ").map { it.trim() }
        if (parts.size == 1) return articledOne(parts[0], true)
        val firstGeneric = generic.containsMatchIn(parts[0].lowercase())
        return parts
            .mapIndexed { i, p ->
                if (i == 0) articledOne(p, true)
                else if (generic.containsMatchIn(p.lowercase())) articledOne(p, !firstGeneric)
                else articledOne(p, false)
            }
            .joinToString(" and ")
    }

    /** The name of the nearest whole level as it reads in a sentence: "the underpass", "level −3". */
    fun levelName(model: Station3D.Model, level: Double): String {
        val l = model.levelInfo(level)
        if (l != null && l.name.isNotEmpty()) return articled(l.name)
        return "level ${levelShort(level)}"
    }

    fun nounFor(mode: String?): String =
        when (mode) {
            "train",
            "cable",
            "cableway",
            "rack",
            "funicular" -> "Platform"
            "boat",
            "ship" -> "Pier"
            else -> "Bay"
        }

    fun cap(s: String): String = if (s.isEmpty()) s else s.substring(0, 1).uppercase() + s.substring(1)

    private val nonName = Regex("""[^0-9a-zà-ÿ]+""")

    fun normName(s: String): String = s.lowercase().replace(nonName, " ").trim()

    // The cue, step details and spoken instruction should agree even on short
    // indoor links. Rounding to tens can turn a two-metre turn into a 10 m walk.
    fun fmtDist(m: Double): String =
        if (m >= 1000) String.format(java.util.Locale.ROOT, "%.1f km", m / 1000) else "${max(1, m.roundToInt())} m"

    private fun isStationName(P: Prepared, name: String): Boolean {
        val n = normName(name)
        if (n in P.stationNames) return true
        val base = normName(P.model.name)
        if (base.isEmpty()) return false
        return listOf("bahnhof", "hauptbahnhof", "hbf", "bhf", "station", "gare", "stazione").any { n == "$base $it" }
    }

    /** What a stretch of a route is called. `key`: the same place has the same key. */
    data class Place(val key: String, val kind: String, val text: String, val prep: String)

    private fun placeObj(kind: String, text: String, prep: String) =
        Place(if (text.isEmpty()) "" else "T" + text.lowercase(), kind, text, prep)

    private fun usefulName(P: Prepared, n: String) = n.isNotBlank() && !isStationName(P, n)

    private fun isSquare(s: String) = squareRe.containsMatchIn(s)

    private fun platformPlace(A: Station3D.Area, keys: List<String>): Place? {
        val refs = platformRefs(A)
        if (refs.isEmpty() || !refs.all { r -> r.all { it.isDigit() } }) return null
        val k = keys.firstOrNull { it.isNotEmpty() && it in refs }
        return placeObj("platform", "platform ${k ?: refs.joinToString("/")}", "along")
            .copy(key = "P" + refs.joinToString("/"))
    }

    private fun areaPlace(P: Prepared, A: Station3D.Area): Place? {
        if (!usefulName(P, A.name)) return null
        val prep =
            if (A.kind == Station3D.AreaKind.PLAZA || isSquare(A.name)) "across"
            else if (A.kind == Station3D.AreaKind.PLATFORM) "along" else "through"
        val kind =
            when (A.kind) {
                Station3D.AreaKind.PLAZA -> "plaza"
                Station3D.AreaKind.PLATFORM -> "platform"
                else -> "floor"
            }
        return placeObj(kind, articled(A.name), prep)
    }

    fun edgePlace(P: Prepared, e: Int): Place? {
        if (e < 0) return null
        val name = P.model.graph.edges[e].name
        if (!usefulName(P, name)) return null
        return placeObj("edge", articled(name), if (isSquare(name)) "across" else "along")
    }

    private fun levelPlace(model: Station3D.Model, lv: Double): Place? {
        val lr = Math.round(lv).toDouble()
        if (lr == 0.0 || abs(lv - lr) > 0.15) return null
        val l = model.levelInfo(lr) ?: return null
        if (l.name.isEmpty()) return null
        val n = l.name.trim()
        if (levelNumCI.containsMatchIn(n) || namedLevelCI.containsMatchIn(n)) return null
        return placeObj("level", articled(l.name), if (acrossLevel.containsMatchIn(l.name)) "across" else "through")
    }

    /** Where a walk piece is: a platform; indoors the named area, then the edge's name; outdoors the street first. */
    private fun placeOf(P: Prepared, p: XYL, q: XYL, edge: Int, keys: List<String>): Place {
        val lv = (p.level + q.level) / 2
        val x = (p.x + q.x) / 2
        val y = (p.y + q.y) / 2
        val list = areasAt(P, x, y, lv)
        for (A in list) if (A.kind == Station3D.AreaKind.PLATFORM)
            platformPlace(A, keys)?.let {
                return it
            }
        var named: Place? = null
        for (A in list) {
            named = areaPlace(P, A)
            if (named != null) break
        }
        val ep = edgePlace(P, edge)
        val outdoor = edge >= 0 && P.model.graph.edges[edge].outdoor
        return (if (outdoor) ep ?: named else named ?: ep) ?: levelPlace(P.model, lv) ?: placeObj("", "", "")
    }

    private class WalkStart(var firstPlatform: Place? = null, var edgeName: Place? = null, var firstArea: Place? = null)

    private fun arrivalPlace(P: Prepared, pt: XYL, next: WalkStart?, keys: List<String>): Place {
        val list = areasAt(P, pt.x, pt.y, pt.level)
        for (A in list) if (A.kind == Station3D.AreaKind.PLATFORM)
            platformPlace(A, keys)?.let {
                return it
            }
        P.platNodes[StationRouter.nodeKey(pt)]?.let { pk ->
            val sorted = pk.sortedBy { it.toIntOrNull() ?: 0 }
            val k = keys.firstOrNull { it.isNotEmpty() && it in sorted }
            return placeObj("platform", "platform ${k ?: sorted.joinToString("/")}", "along")
                .copy(key = "P" + sorted.joinToString("/"))
        }
        next?.firstPlatform?.let {
            return it
        }
        for (A in list) areaPlace(P, A)?.let {
            return it
        }
        if (list.isEmpty())
            next?.firstArea?.let {
                return it
            }
        next?.edgeName?.let {
            return it
        }
        val l = P.model.levelInfo(pt.level)
        if (l != null && l.name.isNotEmpty()) return placeObj("level", articled(l.name), "through")
        return placeObj("level", "level ${levelShort(pt.level)}", "through")
    }

    private fun turnOf(deg: Double): Turn {
        val a = abs(deg)
        if (a < 30) return Turn.STRAIGHT
        if (a > 150) return Turn.AROUND
        if (a < 60) return if (deg > 0) Turn.BEAR_LEFT else Turn.BEAR_RIGHT
        return if (deg > 0) Turn.LEFT else Turn.RIGHT
    }

    fun turnWords(t: Turn): String =
        when (t) {
            Turn.LEFT -> "Turn left"
            Turn.RIGHT -> "Turn right"
            Turn.BEAR_LEFT -> "Bear left"
            Turn.BEAR_RIGHT -> "Bear right"
            Turn.AROUND -> "Turn around"
            Turn.STRAIGHT -> "Keep straight on"
        }

    fun sectorText(names: List<String>) =
        if (names.size == 1) "sector ${names[0]}" else "sectors ${names[0]}–${names.last()}"

    fun sectorShort(names: List<String>) = if (names.size == 1) names[0] else "${names[0]}–${names.last()}"

    private data class Run(val kind: String, val dir: String?, var a: Int, var b: Int, var len: Double)

    private class Part(val key: String, var a: Int, var b: Int, var len: Double)

    class StepContext(
        val toStop: Station3D.Stop?,
        val fromStop: Station3D.Stop?,
        val label: String,
        val toSectors: List<String>?,
    )

    fun buildSteps(P: Prepared, pts: List<XYL>, segs: List<Seg>, ctx: StepContext): List<Step> {
        val minFrag = 10.0
        val minPlace = 15.0
        val minTurn = 20.0
        fun segDir(s: Seg): String? {
            if (s.kind == "walk") return null
            val dl = s.l1 - s.l0
            if (abs(dl) > 1e-6) return if (dl > 0) "up" else "down"
            if (abs(s.dz) > 0.2) return if (s.dz > 0) "up" else "down"
            return null
        }
        // 1. runs of one kind and direction
        var runs = ArrayList<Run>()
        segs.forEachIndexed { i, s ->
            val d = segDir(s)
            val r = runs.lastOrNull()
            if (r != null && r.kind == s.kind && r.dir == d) {
                r.b = i + 1
                r.len += s.len
            } else runs.add(Run(s.kind, d, i, i + 1, s.len))
        }
        // 2. tiny walk fragments join a level change next to them (a landing between two flights joins both)
        var changed = true
        while (changed) {
            changed = false
            for (i in runs.indices) {
                val r = runs[i]
                if (r.kind != "walk" || r.len >= minFrag || runs.size == 1) continue
                val p = if (i > 0) runs[i - 1] else null
                val n = if (i + 1 < runs.size) runs[i + 1] else null
                if (p != null && n != null && p.kind == n.kind && p.dir == n.dir) {
                    val merged = Run(p.kind, p.dir, p.a, n.b, p.len + r.len + n.len)
                    runs.subList(i - 1, i + 2).clear()
                    runs.add(i - 1, merged)
                } else if (p != null) {
                    p.b = r.b
                    p.len += r.len
                    runs.removeAt(i)
                } else if (n != null) {
                    n.a = r.a
                    n.len += r.len
                    runs.removeAt(i)
                } else continue
                changed = true
                break
            }
        }
        // 3. split long walks where the place changes or the path bends clearly
        val targetKey = ctx.toStop?.let { platformKey(it.ref) } ?: ""
        val fromKey = ctx.fromStop?.let { platformKey(it.ref) } ?: ""
        val half = segs.sumOf { it.len } / 2
        var acc0 = 0.0
        val place: List<Place?> = segs.mapIndexed { i, s ->
            val keys = if (acc0 < half) listOf(fromKey, targetKey) else listOf(targetKey, fromKey)
            acc0 += s.len
            if (s.kind == "walk") placeOf(P, pts[i], pts[i + 1], s.edge, keys) else null
        }
        fun heading(i: Int, back: Boolean, lim0: Int, lim1: Int, win: Double = 10.0): Double {
            var d = 0.0
            var j = i
            val x = pts[i].x
            val y = pts[i].y
            var px = x
            var py = y
            while (true) {
                val k = if (back) j - 1 else j
                if (k < lim0 || k >= lim1) break
                val s = segs[k]
                if (s.kind == "elevator") break
                j = if (back) j - 1 else j + 1
                px = pts[j].x
                py = pts[j].y
                d += s.hlen
                if (d >= win) break
            }
            if (d < min(2.0, win)) return Double.NaN
            return if (back) atan2(y - py, x - px) else atan2(py - y, px - x)
        }
        val out = ArrayList<Run>()
        for (r in runs) {
            if (r.kind != "walk") {
                out.add(r)
                continue
            }
            val parts = ArrayList<Part>()
            for (i in r.a until r.b) {
                val k = place[i]?.key ?: ""
                val last = parts.lastOrNull()
                if (last != null && last.key == k) {
                    last.b = i + 1
                    last.len += segs[i].len
                } else parts.add(Part(k, i, i + 1, segs[i].len))
            }
            while (parts.size > 1) {
                var mi = -1
                parts.forEachIndexed { i, p -> if (p.len < minPlace && (mi < 0 || p.len < parts[mi].len)) mi = i }
                if (mi < 0) break
                val p = parts[mi]
                val into =
                    if (mi == 0) 1
                    else if (mi == parts.size - 1) mi - 1
                    else if (parts[mi - 1].len >= parts[mi + 1].len) mi - 1 else mi + 1
                parts[into].a = min(parts[into].a, p.a)
                parts[into].b = max(parts[into].b, p.b)
                parts[into].len += p.len
                parts.removeAt(mi)
                var i = 1
                while (i < parts.size) {
                    if (parts[i].key == parts[i - 1].key) {
                        parts[i - 1].b = parts[i].b
                        parts[i - 1].len += parts[i].len
                        parts.removeAt(i)
                    } else i++
                }
            }
            for (p in parts) {
                var start = p.a
                var along = 0.0
                var total = 0.0
                for (k in p.a until p.b) total += segs[k].len
                var acc = 0.0
                val cut = ArrayList<Int>()
                var i = p.a + 1
                while (i < p.b) {
                    acc += segs[i - 1].len
                    if (acc - along < minTurn || total - acc < minTurn) {
                        i++
                        continue
                    }
                    val h1 = heading(i, true, p.a, p.b)
                    val h2 = heading(i, false, p.a, p.b)
                    if (h1.isNaN() || h2.isNaN()) {
                        i++
                        continue
                    }
                    val a = abs(angleDiff(h1, h2)) * 180 / Math.PI
                    if (a < 45) {
                        i++
                        continue
                    }
                    var bi = i
                    var ba = a
                    var acc2 = acc
                    var j = i + 1
                    while (j < p.b && acc2 + segs[j - 1].len - acc <= 10) {
                        acc2 += segs[j - 1].len
                        if (total - acc2 < minTurn) break
                        val g1 = heading(j, true, p.a, p.b)
                        val g2 = heading(j, false, p.a, p.b)
                        val aj = abs(angleDiff(g1, g2)) * 180 / Math.PI
                        if (aj > ba) {
                            ba = aj
                            bi = j
                        }
                        j++
                    }
                    var accAtBi = acc
                    for (jj in i until bi) accAtBi += segs[jj].len
                    cut.add(bi)
                    along = accAtBi
                    acc = accAtBi
                    i = bi + 1
                }
                cut.add(p.b)
                for (c in cut) {
                    var len = 0.0
                    for (k in start until c) len += segs[k].len
                    out.add(Run("walk", null, start, c, len))
                    start = c
                }
            }
        }
        runs = out

        // 4. text
        val steps = ArrayList<Step>()
        fun sumT(r: Run): Double {
            var t = 0.0
            for (k in r.a until r.b) t += segs[k].time
            return t
        }
        fun bestPlace(r: Run): Place? {
            val m = LinkedHashMap<String, Double>()
            for (i in r.a until r.b) place[i]?.let { m[it.key] = (m[it.key] ?: 0.0) + segs[i].len }
            val bk = m.maxByOrNull { it.value }?.key ?: return null
            for (i in r.a until r.b) place[i]?.let { if (it.key == bk) return it }
            return null
        }
        fun walkStart(r: Run?): WalkStart? {
            if (r == null || r.kind != "walk") return null
            var d = 0.0
            val ws = WalkStart()
            var i = r.a
            while (i < segs.size && segs[i].kind == "walk" && d < 60) {
                val p = place[i]
                if (d < 10 && ws.firstPlatform == null && p != null && p.kind == "platform" && p.text.isNotEmpty())
                    ws.firstPlatform = p
                if (i == r.a && p != null && (p.kind == "floor" || p.kind == "plaza") && p.text.isNotEmpty())
                    ws.firstArea = p
                if (ws.edgeName == null) ws.edgeName = edgePlace(P, segs[i].edge)
                d += segs[i].len
                i++
            }
            return ws
        }
        val lastWalk: Int = run {
            for (i in runs.indices.reversed()) if (runs[i].kind == "walk") return@run if (i == runs.size - 1) i else -1
            -1
        }
        val endPt = pts.last()
        val arriveSector = ctx.toSectors?.takeIf { it.isNotEmpty() }
        var lastPlaceText: String? = null
        runs.forEachIndexed { ri, r ->
            val from = r.a
            val to = r.b
            val level = pts[from].level
            val toLevel = pts[to].level
            var warn = false
            for (k in r.a until r.b) if (segs[k].warn) warn = true
            var turn: Turn? = null
            if (ri > 0 && r.kind != "elevator" && runs[ri - 1].kind != "elevator") {
                val pr = runs[ri - 1]
                val h1 = heading(from, true, pr.a, pr.b)
                val h2 =
                    if (r.kind == "walk") heading(from, false, r.a, r.b, 10.0)
                    else heading(from, false, r.a, r.a + 1, 0.3)
                if (!h1.isNaN() && !h2.isNaN()) turn = turnOf(angleDiff(h1, h2) * 180 / Math.PI)
            }
            var text: String
            var placeText: String? = null
            if (r.kind == "walk") {
                val pl = bestPlace(r)
                var tail = ""
                if (pl != null && pl.text.isNotEmpty()) {
                    placeText = pl.text
                    val prevWalk = ri > 0 && runs[ri - 1].kind == "walk"
                    if (!(prevWalk && lastPlaceText == pl.text))
                        tail = " ${if (pl.prep.isEmpty()) "" else pl.prep + " "}${pl.text}"
                }
                if (ri == lastWalk && arriveSector != null && pl != null && pl.kind == "platform") {
                    val s0 = pts[from]
                    if (hypot(endPt.x - s0.x, endPt.y - s0.y) > 12) tail += " to ${sectorText(arriveSector)}"
                }
                val d = fmtDist(r.len)
                text =
                    if (turn == Turn.STRAIGHT && ri > 0 && runs[ri - 1].kind == "walk") "Keep straight on for $d$tail"
                    else if (turn != null && turn != Turn.STRAIGHT) "${turnWords(turn)} and walk $d$tail"
                    else "Walk $d$tail"
                lastPlaceText = pl?.text?.ifEmpty { null }
            } else {
                val noun =
                    mapOf(
                        "stairs" to "the stairs",
                        "escalator" to "the escalator",
                        "ramp" to "the ramp",
                        "elevator" to "the lift",
                    )[r.kind] ?: "the way"
                var dest = ""
                if (Math.round(level) != Math.round(toLevel)) {
                    val ap =
                        arrivalPlace(
                            P,
                            pts[to],
                            walkStart(if (ri + 1 < runs.size) runs[ri + 1] else null),
                            listOf(targetKey),
                        )
                    dest = " to ${ap.text}"
                    placeText = ap.text
                }
                val verb =
                    if (r.kind == "stairs" && Math.round(level) == Math.round(toLevel) && r.len < 6) "take the steps"
                    else "take $noun"
                val dir = r.dir?.let { " $it" } ?: ""
                val pre =
                    if (turn == Turn.LEFT || turn == Turn.RIGHT || turn == Turn.AROUND) "${turnWords(turn)} and "
                    else ""
                text = cap("$pre$verb$dir$dest")
                lastPlaceText = null
            }
            steps.add(
                Step(
                    StepKind.of(r.kind),
                    from,
                    to,
                    level,
                    toLevel,
                    r.dir,
                    r.len.roundToInt(),
                    sumT(r).roundToInt(),
                    text,
                    turn,
                    placeText,
                    warn,
                ),
            )
        }
        // 5. arrive
        val last = pts.size - 1
        var label = ctx.label
        if (arriveSector != null) label += ", ${sectorText(arriveSector)}"
        steps.add(
            Step(
                StepKind.ARRIVE,
                last,
                last,
                pts[last].level,
                pts[last].level,
                null,
                0,
                0,
                label,
                sector = arriveSector?.let { sectorShort(it) },
            ),
        )
        return steps
    }
}

internal fun normName(s: String) = RouterWords.normName(s)
