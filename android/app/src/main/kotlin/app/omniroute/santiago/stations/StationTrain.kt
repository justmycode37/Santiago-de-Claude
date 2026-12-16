package app.omniroute.santiago.stations

import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Where a train stands at a platform of a station model (the web app's train-layout.ts, `layoutTrain` without its
 * `approx` mode): each coach on the track as a stretch from a to b, from the sectors the formation gives each coach and
 * the platform's sectors in the model (its sector spans, else its sector signs).
 *
 * The formation says which sectors a coach is in, not where in them: the coaches are laid end to end at a usual coach
 * length and the whole train is slid along the platform to where it fits their sectors best (least squares on the
 * coaches' sector middles), kept on the platform when it fits. Without coaches, the stretch of the sectors the
 * timetable gives the train is filled with coaches. A platform the model has no sectors for gives no layout: nothing is
 * drawn where it would only be a guess.
 */
object StationTrain {
    /** A coach as the formation gives it (board's BoardingCoach, without the board package). */
    data class Coach(
        val number: Int? = null, val travelClass: Int? = null, val sectors: List<String> = emptyList(),
        val recommended: Boolean = false, val wheelchair: Boolean = false, val bike: Boolean = false, val closed: Boolean = false,
    )

    data class Sector(val name: String, val s0: Double, val s1: Double, val a: XY, val b: XY, val mid: XY)

    /** One coach on the track. [index] into the coaches given, or −1 for a coach of a train laid out without them. */
    data class Car(val coach: Coach?, val index: Int, val s0: Double, val s1: Double, val a: XY, val b: XY, val noseA: Boolean, val noseB: Boolean)

    data class Layout(
        val ref: String,
        val level: Double,
        val sectors: List<Sector>,
        val cars: List<Car>,
        /** Unit vector from the track towards the platform (where you stand). */
        val side: XY,
        /** The track along the platform was not found: the train is drawn along the sector line itself. */
        val offTrack: Boolean,
    ) {
        /** The middle of the recommended coaches' stretch, or null when none is recommended or placed. */
        val recommendedMid: XY?
            get() {
                val r = cars.filter { it.coach?.recommended == true }
                if (r.isEmpty()) return null
                val a = r.minBy { it.s0 }; val b = r.maxBy { it.s1 }
                return XY((a.a.x + b.b.x) / 2, (a.a.y + b.b.y) / 2)
            }
    }

    /** A usual coach (IC2000 26.8 m, EW IV 26.4 m). */
    const val COACH_M = 26.5
    private const val ONE_SECTOR_M = 50.0
    private const val TRACK_NEAR_M = 14.0

    private fun len(a: XY) = hypot(a.x, a.y)

    private class Near(val q: XY, val d: Double, val end: Boolean)

    private fun nearestOn(line: List<XY>, p: XY): Near {
        var best = Near(line[0], Double.POSITIVE_INFINITY, false)
        val n = line.size - 1
        for (i in 0 until n) {
            val a = line[i]; val ab = line[i + 1] - a
            val l2 = (ab.x * ab.x + ab.y * ab.y).takeIf { it > 0 } ?: 1e-9
            val raw = ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2
            val t = raw.coerceIn(0.0, 1.0)
            val q = a + ab * t
            val d = len(p - q)
            if (d < best.d) best = Near(q, d, (i == 0 && raw < 0) || (i == n - 1 && raw > 1))
        }
        return best
    }

    private class Sec(val name: String, val s0: Double, val s1: Double)
    private class Edge(val pts: List<XY>, val secs: List<Sec>)

    private fun dedupe(pts: List<XY>) = pts.filterIndexed { i, p -> i == 0 || len(p - pts[i - 1]) > 0.05 }

    /** The platform edge as a polyline with its sectors along it (s = metres from its first point). */
    private fun edgeOf(model: Station3D.Model, key: String): Edge? {
        val pk = StationRouter::platformKey
        val spans = model.sectorSpans.filter { pk(it.ref) == key }
        if (spans.isNotEmpty()) {
            val rest = spans.toMutableList()
            fun isStart(s: Station3D.SectorSpan) = rest.none { o -> o !== s && len(o.b - s.a) < 1 }
            val chain = ArrayList<Station3D.SectorSpan>()
            var cur: Station3D.SectorSpan? = rest.firstOrNull { isStart(it) } ?: rest.first()
            while (cur != null) {
                chain.add(cur); rest.remove(cur)
                val end = cur.b
                cur = rest.firstOrNull { len(it.a - end) < 1 }
            }
            chain.addAll(rest)
            val pts = ArrayList<XY>(); val secs = ArrayList<Sec>()
            var s = 0.0
            for (sp in chain) {
                val line = sp.line?.takeIf { it.size >= 2 } ?: listOf(sp.a, sp.b)
                if (pts.isNotEmpty()) s += len(line[0] - pts.last())
                val s0 = s
                line.forEachIndexed { i, p -> if (i > 0) s += len(p - line[i - 1]); pts.add(p) }
                secs.add(Sec(sp.name, s0, s))
            }
            val d = dedupe(pts)
            return if (d.size >= 2) Edge(d, secs) else null
        }
        val marks = model.sectors.filter { pk(it.ref) == key && it.xy != null }
        if (marks.isEmpty()) return null
        if (marks.size == 1) {
            val m = marks[0]; val xy = m.xy!!
            val t = nearestTrack(model, key, xy) ?: return null
            val d = trackDir(t.second, t.first.q)
            return Edge(listOf(xy - d * (ONE_SECTOR_M / 2), xy + d * (ONE_SECTOR_M / 2)), listOf(Sec(m.name, 0.0, ONE_SECTOR_M)))
        }
        var mid = XY.ZERO
        for (m in marks) mid += m.xy!!
        mid = mid * (1.0 / marks.size)
        val end = marks.maxBy { len(it.xy!! - mid) }
        val order = marks.sortedBy { len(it.xy!! - end.xy!!) }
        val c = order.map { it.xy!! }
        val g0 = (c[0] - c[1]) * 0.5; val g1 = (c.last() - c[c.size - 2]) * 0.5
        val pts = listOf(c[0] + g0) + c + listOf(c.last() + g1)
        val acc = DoubleArray(pts.size)
        for (i in 1 until pts.size) acc[i] = acc[i - 1] + len(pts[i] - pts[i - 1])
        val last = order.size - 1
        val secs = order.mapIndexed { i, m ->
            Sec(m.name, if (i == 0) acc[0] else (acc[i] + acc[i + 1]) / 2, if (i == last) acc[i + 2] else (acc[i + 1] + acc[i + 2]) / 2)
        }
        return Edge(pts, secs)
    }

    private fun trackDir(line: List<XY>, q: XY): XY {
        var best = 0; var bd = Double.POSITIVE_INFINITY
        for (i in 0 until line.size - 1) { val d = nearestOn(listOf(line[i], line[i + 1]), q).d; if (d < bd) { bd = d; best = i } }
        val d = line[best + 1] - line[best]
        return d * (1.0 / (len(d).takeIf { it > 0 } ?: 1.0))
    }

    private fun tracksOf(model: Station3D.Model, key: String, level: Double?): Pair<List<Station3D.Track>, List<Station3D.Track>> {
        val all = model.tracks.filter { it.line.size >= 2 && it.kind != "tram" && (level == null || it.level.roundToInt() == level.roundToInt()) }
        return Pair(all.filter { it.ref != null && StationRouter.platformKey(it.ref) == key }, all)
    }

    private fun nearestTrack(model: Station3D.Model, key: String, p: XY): Pair<Near, List<XY>>? {
        fun pick(ts: List<Station3D.Track>, within: Double): Pair<Near, List<XY>>? {
            var best: Pair<Near, List<XY>>? = null
            for (t in ts) { val n = nearestOn(t.line, p); if (n.d < within && (best == null || n.d < best.first.d)) best = Pair(n, t.line) }
            return best
        }
        val (tagged, all) = tracksOf(model, key, null)
        return pick(tagged, TRACK_NEAR_M * 2) ?: pick(all, TRACK_NEAR_M)
    }

    private fun platformTracks(model: Station3D.Model, key: String, level: Double, e: List<XY>): List<List<XY>> {
        val (tagged, all) = tracksOf(model, key, level)
        val mid = e[e.size / 2]
        val own = tagged.filter { t -> e.any { nearestOn(t.line, it).d < TRACK_NEAR_M * 2 } }
        if (own.isNotEmpty()) return own.map { it.line }
        var best: Station3D.Track? = null; var bd = TRACK_NEAR_M
        for (t in all) {
            val d = min(e.minOf { nearestOn(t.line, it).d }, nearestOn(t.line, mid).d)
            if (d < bd) { bd = d; best = t }
        }
        return best?.let { listOf(it.line) } ?: emptyList()
    }

    /** True when the model has sectors for this platform, so a train can be placed there. */
    fun hasSectors(model: Station3D.Model, ref: String): Boolean {
        val key = StationRouter.platformKey(ref)
        return model.sectorSpans.any { StationRouter.platformKey(it.ref) == key } || model.sectors.any { StationRouter.platformKey(it.ref) == key && it.xy != null }
    }

    /** The platform's sector names in the model, in order along it. */
    fun sectorNames(model: Station3D.Model, ref: String): List<String> =
        edgeOf(model, StationRouter.platformKey(ref))?.secs?.map { it.name }?.filter { it.isNotEmpty() }.orEmpty()

    /**
     * The train at platform [ref]: [coaches] front to back with their sectors (null or empty: none known), else
     * [sectors], the stretch the timetable gives the train ("A", "B", "C"). Null when the model has no sectors there.
     * A layout without cars: the sectors are known but not where the train stands.
     */
    fun layout(model: Station3D.Model, ref: String, coaches: List<Coach>?, sectors: List<String>): Layout? {
        val key = StationRouter.platformKey(ref)
        val edge = edgeOf(model, key) ?: return null
        val stop = model.stops.firstOrNull { it.isTrain && StationRouter.platformKey(it.ref) == key }
        val level = stop?.level ?: 0.0
        val e = edge.pts
        val acc = DoubleArray(e.size)
        for (i in 1 until e.size) acc[i] = acc[i - 1] + len(e[i] - e[i - 1])
        val lines = platformTracks(model, key, level, e)
        fun normal(i: Int): XY {
            val d = e[min(e.size - 1, i + 1)] - e[max(0, i - 1)]
            val l = len(d).takeIf { it > 0 } ?: 1.0
            return XY(-d.y / l, d.x / l)
        }
        val offs: List<XY?> = e.mapIndexed { i, p ->
            var best: Near? = null
            for (l in lines) { val n = nearestOn(l, p); if (best == null || n.d < best.d) best = n }
            if (best == null || best.end || best.d > TRACK_NEAR_M * 2) null
            else { val n = normal(i); val k = (best.q.x - p.x) * n.x + (best.q.y - p.y) * n.y; n * k }
        }
        val found = offs.filterNotNull()
        var mean = XY.ZERO
        for (f in found) mean += f
        if (found.isNotEmpty()) mean = mean * (1.0 / found.size)
        val off = offs.map { it ?: mean }
        fun seg(s: Double): Int { var i = 0; while (i < e.size - 2 && acc[i + 1] < s) i++; return i }
        fun at(s: Double): XY {
            val i = seg(s); val l = (acc[i + 1] - acc[i]).takeIf { it > 0 } ?: 1.0; val t = (s - acc[i]) / l
            return e[i] + (e[i + 1] - e[i]) * t + off[i] + (off[i + 1] - off[i]) * t.coerceIn(0.0, 1.0)
        }
        fun dir(s: Double): XY { val i = seg(s); val d = e[i + 1] - e[i]; return d * (1.0 / (len(d).takeIf { it > 0 } ?: 1.0)) }
        val side = if (len(mean) > 0.3) mean * (-1.0 / len(mean)) else dir(acc.last() / 2).let { XY(-it.y, it.x) }
        val byName = edge.secs.associateBy { it.name.uppercase() }
        val secs = edge.secs.map { Sector(it.name, it.s0, it.s1, at(it.s0), at(it.s1), at((it.s0 + it.s1) / 2)) }
        val lo = edge.secs.minOf { it.s0 }; val hi = edge.secs.maxOf { it.s1 }
        fun span(names: List<String>): Pair<Double, Double>? {
            val ss = names.mapNotNull { byName[it.trim().uppercase()] }
            return if (ss.isEmpty()) null else Pair(ss.minOf { it.s0 }, ss.maxOf { it.s1 })
        }
        val list = coaches.orEmpty()
        val target = list.map { span(it.sectors) }
        var cars = ArrayList<Car>()
        if (list.isNotEmpty() && target.any { it != null }) {
            val u0 = DoubleArray(list.size) { it * COACH_M }
            val total = list.size * COACH_M
            val pairs = list.indices.mapNotNull { i -> target[i]?.let { Pair(u0[i] + COACH_M / 2, (it.first + it.second) / 2) } }
            val mu = pairs.sumOf { it.first } / pairs.size; val mc = pairs.sumOf { it.second } / pairs.size
            val cov = pairs.sumOf { (it.first - mu) * (it.second - mc) }
            val sgn = if (cov < 0) -1.0 else 1.0
            var s0 = pairs.sumOf { it.second - sgn * it.first } / pairs.size
            val a = min(s0, s0 + sgn * total); val b = max(s0, s0 + sgn * total)
            if (total <= hi - lo) { if (a < lo) s0 += lo - a else if (b > hi) s0 -= b - hi }
            list.forEachIndexed { i, c ->
                val p = s0 + sgn * u0[i]; val q = s0 + sgn * (u0[i] + COACH_M)
                cars.add(Car(c, i, min(p, q), max(p, q), at(min(p, q)), at(max(p, q)), false, false))
            }
        } else {
            val st = span(sectors)
            if (st != null) {
                val n = max(2, ((st.second - st.first) / COACH_M).roundToInt()); val l = (st.second - st.first) / n
                for (i in 0 until n) { val p = st.first + i * l; cars.add(Car(null, -1, p, p + l, at(p), at(p + l), false, false)) }
            }
        }
        cars.sortBy { it.s0 }
        if (cars.isNotEmpty()) {
            cars[0] = cars[0].copy(noseA = true)
            cars[cars.size - 1] = cars[cars.size - 1].copy(noseB = true)
        }
        return Layout(ref, level, secs, cars, side, found.isEmpty())
    }

    /** The sector to walk to for the recommended coaches: the middle one of [pickSectors] that the model has, else null. */
    fun targetSector(model: Station3D.Model, ref: String, pickSectors: List<String>): String? {
        val known = sectorNames(model, ref).map { it.uppercase() }.toSet()
        val have = pickSectors.filter { it.trim().uppercase() in known }
        if (have.isEmpty()) return null
        return have[(have.size - 1) / 2]
    }

    /** Coaches drawn as boxes along the track, the recommended ones in the way's colour, with a nose at either end of the train. */
    fun mesh(model: Station3D.Model, t: Layout, C: StationPalette): MeshData {
        val m = MeshBuilder(1 shl 10)
        m.levels(t.level)
        val h = model.z(t.level)
        val body = if (luminance(C.background) < 0.4) 0xFFB8BCC4.toInt() else 0xFF5F6670.toInt()
        val closedC = if (luminance(C.background) < 0.4) 0xFF5A5D63.toInt() else 0xFFA4A7AC.toInt()
        for (car in t.cars) {
            val d = car.b - car.a
            val l = len(d)
            if (l < 0.5) continue
            val u = d * (1.0 / l); val n = XY(-u.y, u.x)
            val gap = 0.5
            val a = car.a + u * gap; val b = car.b - u * gap
            val c = car.coach
            m.color(when { c?.closed == true -> closedC; c?.recommended == true -> C.route; else -> body }, 1f)
            val hw = 1.45
            val ring = listOf(a + n * hw, b + n * hw, b - n * hw, a - n * hw)
            val noseA = car.noseA; val noseB = car.noseB
            // the body up to 3.6 m; a driving end is lower at its tip (a sloped nose, 3 m long)
            val top = h + 3.6; val base = h + 0.4
            m.prism(trim(ring, u, if (noseA) 3.0 else 0.0, if (noseB) 3.0 else 0.0), base, top)
            if (noseA) nose(m, a, u * -1.0, n, hw, base, top)
            if (noseB) nose(m, b, u, n, hw, base, top)
            // a stripe on the platform side for first class
            if (c?.travelClass == 1 || c?.travelClass == 12) {
                m.color(0xFFF2C230.toInt(), 1f)
                val sd = t.side * (hw + 0.03)
                val p = a + u * 1.0 + sd; val q = b - u * 1.0 + sd
                m.wall(listOf(p, q), top - 0.35, top - 0.1)
            }
        }
        return m.build()
    }

    private fun trim(ring: List<XY>, u: XY, atA: Double, atB: Double): List<XY> =
        listOf(ring[0] + u * atA, ring[1] - u * atB, ring[2] - u * atB, ring[3] + u * atA)

    /** A sloped nose from [end] going back 3 m along −[out]. */
    private fun nose(m: MeshBuilder, end: XY, out: XY, n: XY, hw: Double, base: Double, top: Double) {
        val back = end - out * 3.0
        val l0 = back + n * hw; val r0 = back - n * hw; val l1 = end + n * hw; val r1 = end - n * hw
        val mid = base + (top - base) * 0.45
        // sides
        m.tri(l0.x, l0.y, base, l1.x, l1.y, base, l1.x, l1.y, mid); m.tri(l0.x, l0.y, base, l1.x, l1.y, mid, l0.x, l0.y, top)
        m.tri(r0.x, r0.y, base, r1.x, r1.y, mid, r1.x, r1.y, base); m.tri(r0.x, r0.y, base, r0.x, r0.y, top, r1.x, r1.y, mid)
        // front, slope, bottom
        m.tri(l1.x, l1.y, base, r1.x, r1.y, base, r1.x, r1.y, mid); m.tri(l1.x, l1.y, base, r1.x, r1.y, mid, l1.x, l1.y, mid)
        m.tri(l1.x, l1.y, mid, r1.x, r1.y, mid, r0.x, r0.y, top); m.tri(l1.x, l1.y, mid, r0.x, r0.y, top, l0.x, l0.y, top)
        m.tri(l0.x, l0.y, base, r0.x, r0.y, base, r1.x, r1.y, base); m.tri(l0.x, l0.y, base, r1.x, r1.y, base, l1.x, l1.y, base)
    }

    /** Labels: each sector's letter at the platform edge, and the coach numbers over the train. */
    fun labels(model: Station3D.Model, t: Layout): List<SceneLabel> {
        val h = model.z(t.level)
        val out = ArrayList<SceneLabel>()
        for (s in t.sectors) if (s.name.isNotEmpty()) {
            val p = s.mid + t.side * 3.2
            out.add(SceneLabel(s.name, "sector", p.x, h + 1.2, -p.y, t.level))
        }
        for (c in t.cars) {
            val num = c.coach?.number ?: continue
            val p = (c.a + c.b) * 0.5
            out.add(SceneLabel(num.toString(), if (c.coach.recommended) "coach-pick" else "coach", p.x, h + 4.4, -p.y, t.level))
        }
        return out
    }

    private fun luminance(argb: Int): Double {
        val r = ((argb shr 16) and 0xFF) / 255.0; val g = ((argb shr 8) and 0xFF) / 255.0; val b = (argb and 0xFF) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /** Whether [a] and [b] name the same platform ("7", "Gleis 7", "7A-D"). */
    fun samePlatform(a: String?, b: String?): Boolean =
        a != null && b != null && StationRouter.platformKey(a).isNotEmpty() && StationRouter.platformKey(a) == StationRouter.platformKey(b)

}
