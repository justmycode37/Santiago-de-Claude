package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.ClosureInfo
import app.omniroute.santiago.stations.StationRouter.End
import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.Prepared
import app.omniroute.santiago.stations.StationRouter.Relaxed
import app.omniroute.santiago.stations.StationRouter.Route
import app.omniroute.santiago.stations.StationRouter.SectorSpec
import app.omniroute.santiago.stations.StationRouter.SectorTime
import app.omniroute.santiago.stations.StationRouter.SectorTimes
import app.omniroute.santiago.stations.StationRouter.Step
import app.omniroute.santiago.stations.StationRouter.StepKind
import app.omniroute.santiago.stations.StationRouter.StopRef
import app.omniroute.santiago.stations.StationRouter.V_ESC
import app.omniroute.santiago.stations.StationRouter.V_STAIRS
import app.omniroute.santiago.stations.StationRouter.V_STEEP
import app.omniroute.santiago.stations.StationRouter.V_WCF
import app.omniroute.santiago.stations.StationRouter.platformKey
import app.omniroute.santiago.stations.StationRouter.r2
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

/** The router's entry points: [route] and [sectorTimes]. */
fun StationRouter.route(model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()): Route? =
    RouterRoute.route(model, from, to, prefs)

/** For each sector of a platform the walk from there to `to` (one backward search from the destination). */
fun StationRouter.sectorTimes(
    model: Station3D.Model,
    from: Endpoint,
    to: Endpoint,
    prefs: Prefs = Prefs(),
): SectorTimes? = RouterRoute.sectorTimes(model, from, to, prefs)

internal object RouterRoute {
    private class Plan(
        val P: Prepared,
        val S: RouterSettings,
        val Q: Query,
        val r: Walked,
        val closures: List<ClosureInfo>,
        val incomplete: Boolean,
        val through: Boolean,
    )

    fun route(model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs): Route? {
        val pl = plan(model, from, to, prefs) ?: return null
        val P = pl.P
        val S = pl.S
        val Q = pl.Q
        val r = pl.r
        var pts = r.pts
        val segs = r.segs
        val incomplete = pl.incomplete
        val dc = if (incomplete) Q.wanted else r.dstCand
        val sc = r.srcCand
        val toStop = stopOf(model, dc)
        val fromStop = stopOf(model, sc)
        val same = !incomplete && segs.isEmpty()
        val still = segs.isEmpty()
        var label = endLabel(model, dc) ?: "Arrive"
        if (still) pts = listOf(pts[0], pts[0])
        if (incomplete) label = "As close as the route can get"
        if (same) {
            val k1 = fromStop?.let { platformKey(it.ref) } ?: ""
            val k2 = toStop?.let { platformKey(it.ref) } ?: ""
            label =
                if (toStop != null && (fromStop == null || k1 == k2)) {
                    val noun = RouterWords.nounFor(toStop.mode)
                    if (toStop.ref.isNotEmpty())
                        "Stay ${if (noun == "Platform") "on" else "at"} ${noun.lowercase()} ${toStop.ref}"
                    else "You are at ${toStop.name.ifEmpty { "the stop" }}"
                } else if (toStop != null) {
                    if (RouterWords.nounFor(toStop.mode) == "Platform") "$label is across the same platform"
                    else "$label is at the same stop"
                } else {
                    "You are at ${if (label == "Arrive") "the destination" else label}"
                }
        }
        val steps: List<Step> =
            if (still) {
                listOf(Step(StepKind.ARRIVE, 0, 1, pts[0].level, pts[1].level, null, 0, 0, label))
            } else {
                RouterWords.buildSteps(
                    P,
                    pts,
                    segs,
                    RouterWords.StepContext(
                        if (incomplete) null else toStop,
                        fromStop,
                        label,
                        if (incomplete) null else dc?.sectors,
                    ),
                )
            }
        val dists = ArrayList<Double>().apply { add(0.0) }
        var length = 0.0
        var seconds = 0.0
        for (s in segs) {
            length += s.len
            seconds += s.time
            dists.add(r2(length))
        }
        if (still) dists.add(0.0)
        val toDist =
            if (incomplete && Q.wantedPoint != null) {
                val w = Q.wantedPoint!!
                r2(hypot(pts.last().x - w.x, pts.last().y - w.y))
            } else r2(dc?.dist ?: 0.0)
        var fromAssumed: StationRouter.Assumed? = null
        if (!same && sc != null && sc.onPlatform && sc.stop != null) {
            val si = sc.stop
            var fa = assumed(P, model.stops[si], pts[0], segs, atStart = true)
            // name the sector the way sectorTimes does, when the start is at that sector
            val sec = fa.sector
            if (sec != null && from is Endpoint.Stop) {
                val st =
                    sectorTimes(
                        model,
                        Endpoint.Stop(StopRef(from.ref.uic, platformKey(model.stops[si].ref))),
                        to,
                        prefs,
                    )
                if (
                    st != null &&
                        st.best != sec &&
                        sectorDist(P, platformKey(model.stops[si].ref), st.best, pts[0]) <= 25
                ) {
                    fa = fa.copy(text = fa.text.replace("sector $sec", "sector ${st.best}"), sector = st.best)
                }
            }
            fromAssumed = fa
        }
        var toAssumed: StationRouter.Assumed? = null
        if (!same && !incomplete && dc != null && dc.onPlatform && dc.stop != null) {
            toAssumed = assumed(P, model.stops[dc.stop], pts.last(), segs, atStart = false)
        }
        val sentences = ArrayList<String>()
        val relaxed = ArrayList<Relaxed>()
        if (r.used and (V_WCF or V_STEEP) != 0 || (S.wheel && r.used and (V_STAIRS or V_ESC) != 0))
            relaxed.add(Relaxed.WHEELCHAIR)
        if (S.stepFree && r.used and (V_STAIRS or V_ESC) != 0) relaxed.add(Relaxed.STEP_FREE)
        if (S.noEsc && r.used and V_ESC != 0) relaxed.add(Relaxed.NO_ESCALATORS)
        if (relaxed.isNotEmpty()) {
            val what = ArrayList<String>()
            if (r.used and V_STAIRS != 0) what.add("stairs")
            if (r.used and V_ESC != 0) what.add("an escalator")
            if (r.used and V_WCF != 0) what.add("a part marked not suitable for wheelchairs")
            if (r.used and V_STEEP != 0) what.add("a steep slope")
            val lead =
                if (S.wheel) "No wheelchair-accessible way here"
                else if (S.stepFree) "No step-free way here" else "No way here without escalators"
            sentences.add("$lead: this route has ${what.joinToString(" and ")}.")
        }
        if (pl.closures.isNotEmpty()) {
            val said =
                pl.closures.filter { c ->
                    !(c.what == "stop" &&
                        c.note == null &&
                        pl.closures.any { a ->
                            a.what == "area" && (a.ref ?: "").split("/").contains(platformKey(c.ref))
                        })
                }
            val texts = said.map { closureSentence(it) }.distinct()
            sentences.addAll(texts.take(2))
            if (incomplete) sentences.add("This route goes as close as it can.")
            if (pl.through) sentences.add("The way out goes through the closed part.")
        }
        return Route(
            points = pts.map { XYL(r2(it.x), r2(it.y), r2(it.level)) },
            nodes = r.nodes,
            length = length.roundToInt(),
            seconds = seconds.roundToInt(),
            steps = steps,
            dists = dists,
            edges = if (still) listOf(-1) else segs.map { it.edge },
            fromDist = r2(sc?.dist ?: 0.0),
            toDist = toDist,
            same = same,
            relaxed = relaxed,
            closed = pl.closures,
            incomplete = incomplete,
            throughClosed = pl.through,
            fromAssumed = fromAssumed,
            toAssumed = toAssumed,
            notice = if (sentences.isEmpty()) null else sentences.joinToString(" "),
            fromStop = if (sc?.stop != null) fromStop else null,
            toStop = if (dc?.stop != null) toStop else null,
            fromSectors = sc?.sectors,
            toSectors = if (!incomplete) dc?.sectors else null,
            fromAt = sc?.at ?: false,
            toAt = !incomplete && (dc?.at ?: false),
        )
    }

    private fun plan(model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs): Plan? {
        if (model.graph.nodes.isEmpty()) return null
        val P = StationRouter.prepare(model)
        val S = RouterSettings(prefs)
        val C = P.closed(S.day)
        val src = StationRouter.resolve(P, from, S.day)
        val dst = StationRouter.resolve(P, to, S.day)
        if (src.isEmpty() || dst.isEmpty()) return null
        val closures = ArrayList<ClosureInfo>()
        val seenSrc = HashSet<Int>()
        val seenKey = HashSet<String>()
        fun addClosure(c: ClosureInfo, id: Int?) {
            if (id != null && !seenSrc.add(id)) return
            val key =
                c.note?.let {
                    "${if (c.what == "stop" || c.what == "entrance") c.what + (c.ref ?: "") + (c.name ?: "") else "way"}|$it"
                } ?: "${c.what}|${c.kind ?: ""}|${c.name ?: ""}|${c.ref ?: ""}|${c.until ?: ""}"
            if (!seenKey.add(key)) return
            closures.add(c)
        }
        for (c in listOf(src[0], dst[0])) {
            if (c.closedStop && c.stop != null) {
                val s = model.stops[c.stop]
                addClosure(
                    ClosureInfo(
                        "stop",
                        name = s.name,
                        ref = s.ref,
                        mode = s.mode,
                        note = s.closed?.note,
                        from = s.closed?.from,
                        until = s.closed?.until,
                    ),
                    null,
                )
            }
            if (c.closedEntrance && c.entrance != null) {
                val en = model.entrances[c.entrance]
                addClosure(
                    ClosureInfo(
                        "entrance",
                        name = en.name,
                        note = en.closed?.note,
                        from = en.closed?.from,
                        until = en.closed?.until,
                    ),
                    null,
                )
            }
        }
        var Q = Query(P, S, if (C.any) C.mask else null, src, dst)
        var arcs = forward(Q)
        var incomplete = false
        if (C.any) {
            val Q0 = Query(P, S, null, src, dst)
            val arcs0 = forward(Q0) ?: return null
            val blocking = ArrayList<Int>()
            for (a in arcs0.arcs) {
                val e = Q0.edge(a)
                if (e >= 0 && C.mask[e]) blocking.addAll(C.by[e] ?: emptyList())
            }
            if (arcs == null) {
                incomplete = true
                val seen = reachable(Q)
                val target = dst[0].point
                var best = -1
                var bd = Double.POSITIVE_INFINITY
                for (v in 0 until P.N) if (seen[v]) {
                    val p = P.nodes[v]
                    val d = hypot(p.x - target.x, p.y - target.y) + 15 * abs(p.level - target.level)
                    if (d < bd) {
                        bd = d
                        best = v
                    }
                }
                val startNodes = src.map { it.node ?: -1 }.toSet()
                if (best < 0 || best in startNodes) {
                    Q = Q0
                    arcs = arcs0
                    incomplete = false
                    Q.through = true
                } else {
                    val near = listOf(End(node = best, point = P.nodes[best]))
                    val qn = Query(P, S, C.mask, src, near)
                    val a = forward(qn) ?: return null
                    qn.wantedPoint = target
                    qn.wanted = dst[0]
                    Q = qn
                    arcs = a
                }
            }
            for (si in blocking) {
                val s = P.closeSrc[si]
                addClosure(
                    ClosureInfo(
                        s.what,
                        s.kind,
                        s.name.ifEmpty { null },
                        s.ref?.ifEmpty { null },
                        note = s.closure.note,
                        from = s.closure.from,
                        until = s.closure.until,
                    ),
                    si,
                )
            }
        } else if (arcs == null) return null
        val found = arcs ?: return null
        val r = reconstruct(Q, found.arcs)
        return Plan(P, S, Q, r, closures, incomplete, Q.through)
    }

    private val months = listOf("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")

    fun fmtDay(s: String?): String {
        val d = Station3D.Closure.validDay(s) ?: return ""
        val m = d.substring(5, 7).toIntOrNull() ?: return ""
        val day = d.substring(8, 10).toIntOrNull() ?: return ""
        if (m !in 1..12) return ""
        return "$day ${months[m - 1]}"
    }

    fun closureSentence(o: ClosureInfo): String {
        val note = o.note?.trim()
        if (!note.isNullOrEmpty()) return if (Regex("[.!?]$").containsMatchIn(note)) note else "$note."
        val thing =
            mapOf(
                "stairs" to "the stairs",
                "escalator" to "the escalator",
                "elevator" to "the lift",
                "ramp" to "the ramp",
            )[o.kind ?: ""]
        val what =
            when (o.what) {
                "stop" ->
                    o.ref?.let { if (it.isNotEmpty()) "${RouterWords.nounFor(o.mode)} $it" else "This stop" }
                        ?: "This stop"
                "entrance" -> o.name?.let { "The entrance $it" } ?: "This entrance"
                "area" -> o.name ?: (o.ref?.let { "Platform $it" } ?: "Part of the station")
                else ->
                    if (thing != null)
                        RouterWords.cap(thing) +
                            (o.name?.let { " $it" } ?: "") +
                            (if (o.what == "edge") " on the way" else "")
                    else o.name ?: "A passage on the way"
            }
        val are = if (o.kind == "stairs" && (o.what == "connector" || o.what == "edge")) "are" else "is"
        val until = o.until?.let { ", reopens on ${fmtDay(it)}" } ?: ""
        return "$what $are closed$until."
    }

    private fun endLabel(model: Station3D.Model, c: End?): String? {
        if (c == null) return null
        stopOf(model, c)?.let { s ->
            return if (s.ref.isNotEmpty()) "${RouterWords.nounFor(s.mode)} ${s.ref}" else s.name.ifEmpty { null }
        }
        var en = c.entrance?.let { model.entrances[it] }
        if (en == null && c.node != null) en = model.entrances.firstOrNull { it.node == c.node }
        if (en != null) return en.name.ifEmpty { "Exit" }
        return null
    }

    private fun stopOf(model: Station3D.Model, c: End?): Station3D.Stop? {
        if (c == null) return null
        if (c.stop != null) return model.stops[c.stop]
        if (c.node != null) return model.stops.firstOrNull { it.node == c.node }
        return null
    }

    /** Metres from a point to a sector's stretch of platform (its span, else its sign). */
    private fun sectorDist(P: Prepared, key: String, name: String, pt: XYL): Double {
        var d = Double.POSITIVE_INFINITY
        for (sp in P.model.sectorSpans) if (platformKey(sp.ref) == key && sp.name == name)
            d = minOf(d, StationRouter.lineDist(pt.x, pt.y, listOf(sp.a, sp.b)))
        for (s in StationRouter.sectorsOf(P.model, key)) if (s.name == name) {
            val xy = StationRouter.sectorXY(P, s)
            d = minOf(d, hypot(xy.x - pt.x, xy.y - pt.y))
        }
        return d
    }

    /** "from the stairs at sector B", "to the lift", "from sector A". */
    private fun assumed(
        P: Prepared,
        stop: Station3D.Stop,
        pt: XYL,
        segs: List<Seg>,
        atStart: Boolean,
    ): StationRouter.Assumed {
        val model = P.model
        val key = platformKey(stop.ref)
        var sector: String? = null
        var bd = Double.POSITIVE_INFINITY
        for (sp in model.sectorSpans) if (platformKey(sp.ref) == key) {
            val d = StationRouter.lineDist(pt.x, pt.y, listOf(sp.a, sp.b))
            if (d < bd) {
                bd = d
                sector = sp.name
            }
        }
        if (sector == null || bd > 30) {
            sector = null
            bd = Double.POSITIVE_INFINITY
            for (s in StationRouter.sectorsOf(model, key)) {
                val xy = StationRouter.sectorXY(P, s)
                val d = hypot(xy.x - pt.x, xy.y - pt.y)
                if (d < bd) {
                    bd = d
                    sector = s.name
                }
            }
        }
        var conn: String? = null
        var d = 0.0
        for (s in if (atStart) segs else segs.asReversed()) {
            if (s.kind != "walk") {
                conn = s.kind
                break
            }
            d += s.len
            if (d > 15) break
        }
        val nouns =
            mapOf(
                "stairs" to "the stairs",
                "escalator" to "the escalator",
                "ramp" to "the ramp",
                "elevator" to "the lift",
            )
        val pre = if (atStart) "from" else "to"
        val noun = if (RouterWords.nounFor(stop.mode) == "Platform") "platform" else "stop"
        val w = conn?.let { nouns[it] }
        val text =
            when {
                w != null -> "$pre $w${sector?.let { " at sector $it" } ?: ""}"
                sector != null -> "$pre sector $sector"
                else ->
                    if (atStart) "from the end of the $noun nearest your way"
                    else "to the end of the $noun you reach first"
            }
        return StationRouter.Assumed(sector, XY(r2(pt.x), r2(pt.y)), text)
    }

    fun sectorTimes(model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs): SectorTimes? {
        if (from !is Endpoint.Stop) return null
        val ref = from.ref
        val P = StationRouter.prepare(model)
        val S = RouterSettings(prefs)
        val C = P.closed(S.day)
        val key = platformKey(ref.ref)
        val plat = StationRouter.resolve(P, Endpoint.Stop(StopRef(ref.uic, key)), S.day)
        val si = plat.firstOrNull()?.stop ?: return null
        val level = model.stops[si].level
        val secs = StationRouter.sectorsOf(model, key)
        if (secs.isEmpty()) return null
        val cands = ArrayList<End>()
        val names = ArrayList<String>()
        for (s in secs) {
            StationRouter.sectorAim(
                    P,
                    key,
                    SectorSpec.Names(listOf(s.name.uppercase())),
                    level,
                    if (C.any) C.mask else null,
                )
                ?.let {
                    cands.add(it)
                    names.add(s.name)
                }
        }
        if (cands.isEmpty()) return null
        val dst = StationRouter.resolve(P, to, S.day)
        if (dst.isEmpty()) return null
        val Q = Query(P, S, if (C.any) C.mask else null, cands, dst)
        val (g, nxt) = backward(Q)
        val out = ArrayList<Pair<SectorTime, Double>>()
        for (ci in cands.indices) {
            var best = -1
            var bv = Double.POSITIVE_INFINITY
            for (a in Q.sOut) if (Q.vCs[a - Q.B] == ci && g[a] < Double.POSITIVE_INFINITY) {
                val v = Q.trans(-1, a) + g[a]
                if (v < bv) {
                    bv = v
                    best = a
                }
            }
            if (best < 0) continue
            val arcs = ArrayList<Int>()
            var a = best
            while (a >= 0) {
                arcs.add(a)
                a = nxt[a]
            }
            val r = reconstruct(Q, arcs)
            val length = r.segs.sumOf { it.len }
            val seconds = r.segs.sumOf { it.time }
            val conn = r.segs.firstOrNull { it.kind != "walk" }
            out.add(Pair(SectorTime(names[ci], seconds.roundToInt(), length.roundToInt(), conn?.kind, r.used != 0), bv))
        }
        var best = out.firstOrNull() ?: return null
        for (e in out) if (
            e.second < best.second - 1e-6 ||
                (abs(e.second - best.second) <= 1e-6 && e.first.seconds < best.first.seconds)
        )
            best = e
        val list = out.map { it.first.seconds }
        return SectorTimes(best.first.name, out.map { it.first }, (list.maxOrNull() ?: 0) - (list.minOrNull() ?: 0))
    }
}
