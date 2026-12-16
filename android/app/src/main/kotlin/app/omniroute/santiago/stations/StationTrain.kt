package app.omniroute.santiago.stations

import kotlin.math.abs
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
        val byName = edge.secs.associateBy { sectorKey(it.name) }
        val secs = edge.secs.map { Sector(it.name, it.s0, it.s1, at(it.s0), at(it.s1), at((it.s0 + it.s1) / 2)) }
        val lo = edge.secs.minOf { it.s0 }; val hi = edge.secs.maxOf { it.s1 }
        fun span(names: List<String>): Pair<Double, Double>? {
            val ss = names.mapNotNull { byName[sectorKey(it)] }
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
        val names = sectorNames(model, ref)
        val known = names.associateBy { sectorKey(it) }
        // the model's own spelling, in the order the picks give
        val have = pickSectors.mapNotNull { known[sectorKey(it)] }.distinct()
        if (have.isEmpty()) return null
        return have[(have.size - 1) / 2]
    }

    /** Coaches drawn as boxes along the track, the recommended ones in the way's colour, with a nose at either end of the train. */
    fun mesh(model: Station3D.Model, t: Layout, C: StationPalette, selected: Int? = null, focusSector: String? = null): MeshData {
        val m = MeshBuilder(1 shl 10)
        m.levels(t.level)
        val h = model.z(t.level)
        sectorMarks(m, t, h, C, focusSector)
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
            val picked = selected != null && car.index == selected && c != null
            m.color(when { picked -> SELECTED; c?.closed == true -> closedC; c?.recommended == true -> C.route; else -> body }, 1f)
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
    fun labels(model: Station3D.Model, t: Layout, selected: Int? = null): List<SceneLabel> {
        val h = model.z(t.level)
        val out = ArrayList<SceneLabel>()
        for (s in t.sectors) if (s.name.isNotEmpty()) {
            val p = s.mid + t.side * 3.2
            out.add(SceneLabel(s.name, "sector", p.x, h + 1.2, -p.y, t.level))
        }
        for (c in t.cars) {
            val num = c.coach?.number ?: continue
            val p = (c.a + c.b) * 0.5
            val kind = when { selected != null && c.index == selected -> "coach-selected"; c.coach.recommended -> "coach-pick"; else -> "coach" }
            out.add(SceneLabel(num.toString(), kind, p.x, h + 4.4, -p.y, t.level))
        }
        return out
    }

    /** The selected coach's colour (an amber that reads on light and dark grounds, apart from the way's colour). */
    private const val SELECTED = 0xFFE8A317.toInt()

    /**
     * Thin bars across the platform's edge strip where one sector meets the next, and the sector in focus shaded: the
     * sectors' own ends from the model, nothing else. The strip's distance from the track is schematic (like the labels').
     */
    private fun sectorMarks(m: MeshBuilder, t: Layout, h: Double, C: StationPalette, focus: String?) {
        if (t.sectors.isEmpty()) return
        val near = if (t.offTrack) 0.2 else 1.8
        val far = near + 1.4
        val top = h + 0.04
        fun quad(a: XY, b: XY) {
            val ring = listOf(a + t.side * near, b + t.side * near, b + t.side * far, a + t.side * far)
            m.flat(ring, top); m.flat(ring.asReversed(), top)
        }
        val key = focus?.let { sectorKey(it) }
        t.sectors.firstOrNull { key != null && sectorKey(it.name) == key }?.let { s ->
            m.color(C.route, 1f); quad(s.a, s.b)
        }
        m.color(if (luminance(C.background) < 0.4) 0xFFE6E6E6.toInt() else 0xFF30343A.toInt(), 1f)
        val ends = t.sectors.flatMap { listOf(it.s0, it.s1) }.distinctBy { (it * 10).roundToInt() }
        for (s in ends) {
            val sec = t.sectors.firstOrNull { abs(it.s0 - s) < 0.05 } ?: t.sectors.first { abs(it.s1 - s) < 0.05 }
            val p = if (abs(sec.s0 - s) < 0.05) sec.a else sec.b
            val d = (sec.b - sec.a).let { it * (1.0 / (len(it).takeIf { l -> l > 0 } ?: 1.0)) }
            quad(p - d * 0.2, p + d * 0.2)
        }
    }

    /**
     * A sector's name as it is matched ("E", " e ", "Sektor E", "Sector E", "7E" all give "E"); the name itself when it
     * is not of that form. Formations and models spell the same sector differently; a guess at a different sector never
     * comes of it (a name that is not one letter or letters keeps its digits).
     */
    fun sectorKey(name: String): String {
        var n = name.trim().uppercase()
        for (w in listOf("SEKTOR", "SECTOR", "SECTEUR", "SETTORE", "SEC.", "SEKT.")) if (n.startsWith(w)) { n = n.removePrefix(w).trim(); break }
        val m = Regex("^[0-9]+\\s*([A-Z]{1,2})$").matchEntire(n)
        if (m != null) n = m.groupValues[1]
        return n
    }

    /** Whether a coach's sectors include [sector] (by [sectorKey]). */
    fun coachIn(c: Coach, sector: String): Boolean = sectorKey(sector).let { k -> c.sectors.any { sectorKey(it) == k } }

    /**
     * What to say at the end of the walk to the train: the coaches to board in the sector walked to. [numbers] the coach
     * numbers (front to back along the platform), [sectors] the sectors they stand in, in platform order; [inSector] when
     * they are the recommended coaches of that very sector.
     */
    data class BoardingCue(val numbers: List<Int>, val sectors: List<String>, val inSector: Boolean)

    /**
     * The coaches to board for a walk that ends in [sector] (null: no sector chosen): the recommended coaches in that
     * sector; when none is recommended there, the open coaches standing in it; else all recommended coaches. Null when the
     * layout has no coaches to name.
     */
    fun boardingCue(t: Layout, sector: String?): BoardingCue? {
        val withCoach = t.cars.filter { it.coach != null }
        if (withCoach.isEmpty()) return null
        val order = t.sectors.map { sectorKey(it.name) }
        fun sorted(names: Collection<String>): List<String> {
            val byKey = names.associateBy { sectorKey(it) }
            val known = order.filter { it in byKey }.map { t.sectors[order.indexOf(it)].name }
            return known + byKey.keys.filter { it !in order }.sorted().map { byKey.getValue(it) }
        }
        val picks = withCoach.filter { it.coach!!.recommended && !it.coach.closed }
        if (sector != null) {
            val here = picks.filter { coachIn(it.coach!!, sector) }
            if (here.isNotEmpty()) return BoardingCue(here.mapNotNull { it.coach!!.number }, listOf(canonical(t, sector)), true)
            val open = withCoach.filter { !it.coach!!.closed && coachIn(it.coach, sector) }
            if (open.isNotEmpty() && picks.isEmpty()) return BoardingCue(open.mapNotNull { it.coach!!.number }, listOf(canonical(t, sector)), false)
        }
        if (picks.isEmpty()) return null
        return BoardingCue(picks.mapNotNull { it.coach!!.number }, sorted(picks.flatMap { it.coach!!.sectors }.distinctBy { sectorKey(it) }), false)
    }

    private fun canonical(t: Layout, sector: String): String =
        t.sectors.firstOrNull { sectorKey(it.name) == sectorKey(sector) }?.name ?: sector.trim()

    /** "C–H" for sectors that follow each other along the platform, else "C, E". */
    fun sectorRange(t: Layout, names: List<String>): String = sectorList(t.sectors.map { it.name }, names)

    /**
     * [names] as one short text in the platform's [order] (its sector names along it): "C" for one, "C–H" when they
     * follow each other there, else "C, E". Names the order does not know keep their own order, after the known ones,
     * and a list with any of them is never shortened to a range.
     */
    fun sectorList(order: List<String>, names: List<String>): String {
        // The survey line can run either way. Keep alphabetic ranges consistent
        // with departure boards even on platforms digitized from H back to A.
        val raw = order.map { sectorKey(it) }
        val reversed = raw.all { it.length == 1 && it[0] in 'A'..'Z' } && raw.zipWithNext().all { (a, b) -> a > b }
        val displayOrder = if (reversed) order.asReversed() else order
        val keys = if (reversed) raw.asReversed() else raw
        val uniq = names.map { it.trim() }.filter { it.isNotEmpty() }.distinctBy { sectorKey(it) }
        if (uniq.size <= 1) return uniq.joinToString()
        // the platform's own spelling for the ones it knows
        val known = uniq.filter { sectorKey(it) in keys }.map { keys.indexOf(sectorKey(it)) }.sorted().map { displayOrder[it].trim() }
        val unknown = uniq.filter { sectorKey(it) !in keys }
        val sorted = known + unknown
        val idx = known.map { k -> keys.indexOf(sectorKey(k)) }
        val consecutive = unknown.isEmpty() && idx.zipWithNext().all { (a, b) -> b == a + 1 }
        return if (consecutive) sorted.first() + "–" + sorted.last() else sorted.joinToString(", ")
    }

    /**
     * The sector a "Walk to sector" offer for your train at platform [ref] should name, or null when there is nothing
     * to offer: the model has none of [picks] there, or the walk [to] already ends at that platform in one of [picks]
     * (a sector you chose is kept until you choose another) or in the target itself.
     */
    fun walkOffer(model: Station3D.Model, ref: String, picks: List<String>, to: StationPoint?): String? {
        val target = targetSector(model, ref, picks) ?: return null
        val p = to as? StationPoint.Platform
        val chosen = p?.sector?.takeIf { samePlatform(p.ref, ref) }?.let { sectorKey(it) }
        if (chosen != null && (chosen == sectorKey(target) || picks.any { sectorKey(it) == chosen })) return null
        return target
    }

    /**
     * What a view of the train should show: [points] in plan (the coaches in focus, their stretch of platform and its
     * labels), [look] the unit direction to look in plan (from the platform towards the track, slanted along the train
     * towards the focus), [cars] the coaches in focus.
     */
    data class Focus(val points: List<XY>, val look: XY, val cars: List<Car>)

    /**
     * The coach with [coachIndex] (its index in the coaches given), else the coaches standing in [sector] (the
     * recommended ones there first), else the recommended coaches, else the whole train. Null without cars.
     */
    fun focus(t: Layout, sector: String? = null, coachIndex: Int? = null): Focus? {
        if (t.cars.isEmpty()) return null
        val key = sector?.let { sectorKey(it) }
        val sec = key?.let { k -> t.sectors.firstOrNull { sectorKey(it.name) == k } }
        val one = coachIndex?.let { i -> t.cars.firstOrNull { it.index == i && it.coach != null } }
        val inSec = sec?.let { s -> t.cars.filter { min(it.s1, s.s1) - max(it.s0, s.s0) > 1.0 } }.orEmpty()
        val picksIn = inSec.filter { it.coach?.recommended == true }
        val rec = t.cars.filter { it.coach?.recommended == true }
        val cars = when {
            one != null -> listOf(one)
            picksIn.isNotEmpty() -> picksIn
            inSec.isNotEmpty() -> inSec
            rec.isNotEmpty() -> rec
            else -> t.cars
        }
        val first = cars.minBy { it.s0 }; val last = cars.maxBy { it.s1 }
        val along = (last.b - first.a).let { d -> d * (1.0 / (len(d).takeIf { it > 0 } ?: 1.0)) }
            .takeIf { len(last.b - first.a) > 0.5 } ?: (first.b - first.a).let { it * (1.0 / (len(it).takeIf { l -> l > 0 } ?: 1.0)) }
        // a little of the neighbours either side (a third of a coach), the platform strip with the sector signs
        val pad = along * (COACH_M / 3)
        val a = first.a - pad; val b = last.b + pad
        val pts = ArrayList<XY>()
        for (p in listOf(a, b)) { pts.add(p - t.side * 2.0); pts.add(p + t.side * 6.0) }
        sec?.let { pts.add(it.mid + t.side * 3.2) }
        // look from the platform at the train, slanted 35° along it towards the focus from the platform's middle
        val lo = t.sectors.minOfOrNull { it.s0 } ?: t.cars.first().s0
        val hi = t.sectors.maxOfOrNull { it.s1 } ?: t.cars.last().s1
        val sgn = if ((first.s0 + last.s1) / 2 >= (lo + hi) / 2) 1.0 else -1.0
        val ang = Math.toRadians(35.0)
        val v = t.side * -kotlin.math.cos(ang) + along * (sgn * kotlin.math.sin(ang))
        return Focus(pts, v * (1.0 / (len(v).takeIf { it > 0 } ?: 1.0)), cars)
    }

    /**
     * The coach a ray from the view meets first (its body, from 0.4 to 3.6 m over the platform's level, 2.9 m wide, as
     * [mesh] draws it), or null. [stretch]: the view's upward stretch. Coaches without a known coach are not offered.
     */
    fun carAt(model: Station3D.Model, t: Layout, ray: StationPick.Ray, stretch: Double): Pair<Car, Double>? {
        val h = model.z(t.level)
        var best: Pair<Car, Double>? = null
        for (car in t.cars) {
            if (car.coach == null) continue
            val d = car.b - car.a
            val l = len(d)
            if (l < 0.5) continue
            val u = d * (1.0 / l); val n = XY(-u.y, u.x)
            // the ray in plan (x, y = −z) and height (y / stretch), relative to the coach's end a
            val ox = ray.ox - car.a.x; val oy = -ray.oz - car.a.y; val oh = ray.oy / stretch
            val dx = ray.dx; val dy = -ray.dz; val dh = ray.dy / stretch
            var t0 = 0.0; var t1 = Double.POSITIVE_INFINITY
            fun slab(o: Double, dir: Double, lo: Double, hi: Double): Boolean {
                if (abs(dir) < 1e-12) return o in lo..hi
                var a = (lo - o) / dir; var b = (hi - o) / dir
                if (a > b) { val x = a; a = b; b = x }
                t0 = max(t0, a); t1 = min(t1, b)
                return t0 <= t1
            }
            val ok = slab(ox * u.x + oy * u.y, dx * u.x + dy * u.y, 0.0, l) &&
                slab(ox * n.x + oy * n.y, dx * n.x + dy * n.y, -1.45, 1.45) &&
                slab(oh, dh, h + 0.4, h + 3.6)
            if (ok && (best == null || t0 < best.second)) best = Pair(car, t0)
        }
        return best
    }

    private fun luminance(argb: Int): Double {
        val r = ((argb shr 16) and 0xFF) / 255.0; val g = ((argb shr 8) and 0xFF) / 255.0; val b = (argb and 0xFF) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /** Whether [a] and [b] name the same platform ("7", "Gleis 7", "7A-D"). */
    fun samePlatform(a: String?, b: String?): Boolean =
        a != null && b != null && StationRouter.platformKey(a).isNotEmpty() && StationRouter.platformKey(a) == StationRouter.platformKey(b)

}
