package app.omniroute.santiago.stations

import app.omniroute.santiago.board.formationRule
import app.omniroute.santiago.kante.StationIdentity
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import org.json.JSONArray
import org.json.JSONObject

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
    enum class CoachKind {
        COACH,
        LOCO,
        RESTAURANT,
        SLEEPER,
        LUGGAGE,
        OTHER,
    }

    /** A coach as the formation gives it (board's BoardingCoach, without the board package). */
    data class Coach(
        val number: Int? = null,
        val travelClass: Int? = null,
        val sectors: List<String> = emptyList(),
        val recommended: Boolean = false,
        val wheelchair: Boolean = false,
        val bike: Boolean = false,
        val closed: Boolean = false,
        val kind: CoachKind = CoachKind.COACH,
        val lengthM: Double = 0.0,
        val declassed: Boolean = false,
        val family: Boolean = false,
    )

    data class Sector(val name: String, val s0: Double, val s1: Double, val a: XY, val b: XY, val mid: XY)

    /** The door of a coach: the spot in front of it on the platform, and inside. */
    data class Door(val spot: XY, val inside: XY)

    /** One coach on the track. [index] into the coaches given, or −1 for a coach of a train laid out without them. */
    data class Car(
        val coach: Coach?,
        val index: Int,
        val s0: Double,
        val s1: Double,
        val a: XY,
        val b: XY,
        val noseA: Boolean,
        val noseB: Boolean,
        val doors: List<Door> = emptyList(),
    )

    data class Layout(
        val ref: String,
        val level: Double,
        val sectors: List<Sector>,
        val cars: List<Car>,
        /** Unit vector from the track towards the platform (where you stand). */
        val side: XY,
        /** The track along the platform was not found: the train is drawn along the sector line itself. */
        val offTrack: Boolean,
        /** The platform's track is narrow gauge (single-deck regional profile and metre-gauge bogies). */
        val narrow: Boolean = false,
    ) {
        /** The middle of the recommended coaches' stretch, or null when none is recommended or placed. */
        val recommendedMid: XY?
            get() {
                val r = cars.filter { it.coach?.recommended == true }
                if (r.isEmpty()) return null
                val a = r.minBy { it.s0 }
                val b = r.maxBy { it.s1 }
                return XY((a.a.x + b.b.x) / 2, (a.a.y + b.b.y) / 2)
            }
    }

    /** A usual coach (IC2000 26.8 m, EW IV 26.4 m) and mainline locomotive (Re 460 18.5 m). */
    const val COACH_M = 26.5
    const val LOCO_M = 18.5

    /** So many coaches has a train that only stands for the usual one. */
    private const val USUAL_COACHES = 4

    private fun len(a: XY) = hypot(a.x, a.y)

    /**
     * Snaps [level] to a real floor of [model] when levels are listed, so train visibility and floor chips always
     * agree.
     */
    fun realFloor(model: Station3D.Model, level: Double): Double =
        model.levels.minByOrNull { abs(it.id - level) }?.id ?: level

    /** True when the model has sectors for this platform, so a train can be placed there. */
    fun hasSectors(model: Station3D.Model, ref: String): Boolean {
        val key = StationRouter.platformKey(ref)
        return model.sectorSpans.any { StationRouter.platformKey(it.ref) == key } ||
            model.sectors.any { StationRouter.platformKey(it.ref) == key && it.xy != null }
    }

    /** The platform's sector names in the model, in order along it. */
    fun sectorNames(model: Station3D.Model, ref: String): List<String> =
        layout(model, ref, null, emptyList())?.sectors?.map { it.name }?.filter { it.isNotEmpty() }.orEmpty()

    private fun XY.json() = JSONArray().put(x).put(y)

    private fun JSONObject.xy(field: String) = getJSONArray(field).let { XY(it.getDouble(0), it.getDouble(1)) }

    /**
     * The renderer retains its coach data and snaps the returned positions to the model's floor controls. [usualAt]: a
     * train nobody knows more of, standing about there.
     */
    fun layout(
        model: Station3D.Model,
        ref: String,
        coaches: List<Coach>?,
        sectors: List<String>,
        usualAt: XY? = null,
    ): Layout? {
        val key = StationRouter.platformKey(ref)
        fun here(name: String?) = StationRouter.platformKey(name) == key
        val stop = model.stops.firstOrNull { it.isTrain && here(it.ref) }
        val level = realFloor(model, stop?.level ?: 0.0)
        val spans =
            model.sectorSpans
                .filter { here(it.ref) }
                .map { span ->
                    JSONObject()
                        .put("name", span.name)
                        .put("a", span.a.json())
                        .put("b", span.b.json())
                        .put("line", span.line?.let { line -> JSONArray(line.map { it.json() }) })
                }
        val marks =
            model.sectors
                .filter { here(it.ref) && it.xy != null }
                .map {
                    JSONObject().put("name", it.name).put("xy", it.xy!!.json())
                }
        val tracks =
            model.tracks.map { t ->
                JSONObject()
                    .put("line", JSONArray(t.line.map { it.json() }))
                    .put("kind", t.kind)
                    .put("level", realFloor(model, t.level))
                    .put("tagged", t.ref != null && here(t.ref))
            }
        val input =
            coaches.orEmpty().map { c ->
                JSONObject()
                    .put("kind", c.kind.name.lowercase())
                    .put("number", c.number)
                    .put("sectors", JSONArray(c.sectors))
                    .put("len", c.lengthM.takeIf { it.isFinite() })
            }
        val request =
            JSONObject()
                .put("level", level)
                .put("spans", JSONArray(spans))
                .put("marks", JSONArray(marks))
                .put("tracks", JSONArray(tracks))
                .put("coaches", JSONArray(input))
                .put("sectors", JSONArray(sectors))
        if (usualAt != null) {
            request.put("approx", true).put("around", usualAt.json()).put("maxLen", USUAL_COACHES * COACH_M)
        }
        val result = formationRule("layout", request) as? JSONObject ?: return null
        val placed = result.getJSONArray("sectors")
        val names =
            List(placed.length()) { i ->
                val s = placed.getJSONObject(i)
                Sector(s.getString("name"), s.getDouble("s0"), s.getDouble("s1"), s.xy("a"), s.xy("b"), s.xy("mid"))
            }
        val vehicles = result.getJSONArray("cars")
        val cars =
            List(vehicles.length()) { i ->
                val car = vehicles.getJSONObject(i)
                val idx = car.getInt("idx")
                val coach = coaches?.getOrNull(idx)
                Car(
                    coach,
                    if (coach == null) -1 else idx,
                    car.getDouble("s0"),
                    car.getDouble("s1"),
                    car.xy("a"),
                    car.xy("b"),
                    car.getBoolean("cabA"),
                    car.getBoolean("cabB"),
                    car.getJSONArray("doors").let { doors ->
                        List(doors.length()) { k -> doors.getJSONObject(k).run { Door(xy("xy"), xy("inside")) } }
                    },
                )
            }
        return Layout(
            ref,
            level,
            names,
            cars,
            result.xy("side"),
            result.getBoolean("guessed"),
            result.getBoolean("narrow"),
        )
    }

    /** The usual trains at the platforms of a way whose own trains are not known; [own] is the one that is. */
    fun usual(model: Station3D.Model, route: StationRouter.Route?, own: Layout?): List<Layout> {
        if (route == null || route.same || route.points.isEmpty()) return emptyList()
        val out = ArrayList<Layout>()
        for ((stop, at) in listOf(route.toStop to route.points.last(), route.fromStop to route.points.first())) {
            if (stop == null || !stop.isTrain || stop.ref.isEmpty()) continue
            if (own != null && stop === route.toStop) continue
            if ((out + listOfNotNull(own)).any { samePlatform(it.ref, stop.ref) }) continue
            layout(model, stop.ref, null, emptyList(), usualAt = at.xy)?.takeIf { it.cars.isNotEmpty() }?.let(out::add)
        }
        return out
    }

    /**
     * The door the way ends at: the nearest one of the chosen coach, else of those to board. None where the way does
     * not end beside it.
     */
    fun doorway(t: Layout?, route: StationRouter.Route, selected: Int?): Door? {
        val end = route.points.lastOrNull()?.xy ?: return null
        if (t == null || route.toStop?.isTrain != true || !samePlatform(route.toStop.ref, t.ref)) return null
        val open = t.cars.filter { it.coach?.closed == false }
        val mine =
            if (selected != null) open.filter { it.index == selected } else open.filter { it.coach!!.recommended }
        return mine
            .flatMap { it.doors }
            .minByOrNull { (it.spot - end).length }
            ?.takeIf { (it.spot - end).length < 12.0 }
    }

    /**
     * The sector to walk to for the recommended coaches: the middle one of [pickSectors] that the model has, else null.
     */
    fun targetSector(model: Station3D.Model, ref: String, pickSectors: List<String>): String? {
        val names = sectorNames(model, ref)
        val known = names.associateBy { sectorKey(it) }
        // the model's own spelling, in the order the picks give
        val have = pickSectors.mapNotNull { known[sectorKey(it)] }.distinct()
        if (have.isEmpty()) return null
        return have[(have.size - 1) / 2]
    }

    /**
     * Detailed 3D coaches along the track: shaped profile and roof, recessed windows, class markings, undercarriage and
     * cabs.
     */
    @JvmOverloads
    fun mesh(
        model: Station3D.Model,
        t: Layout,
        C: StationPalette,
        selected: Int? = null,
        focusSector: String? = null,
        solid: StationSolid? = null,
    ): MeshData = StationCoachMesh.build(model, t, C, selected, focusSector, solid)

    /** Labels: each sector's letter at the platform edge, and the coach numbers over the train. */
    fun labels(model: Station3D.Model, t: Layout, selected: Int? = null): List<SceneLabel> {
        val h = model.z(t.level)
        val out = ArrayList<SceneLabel>()
        for (s in t.sectors) if (s.name.isNotEmpty()) {
            val p = s.mid + t.side * 3.2
            out.add(SceneLabel(s.name, "sector", p.x, h + 1.2, -p.y, t.level))
        }
        val labelUp =
            when {
                t.offTrack -> 4.8
                t.narrow -> 3.7
                else -> 4.4
            }
        for (c in t.cars) {
            val num = c.coach?.number ?: continue
            val p = (c.a + c.b) * 0.5
            val kind =
                when {
                    selected != null && c.index == selected -> "coach-selected"
                    c.coach.recommended -> "coach-pick"
                    else -> "coach"
                }
            out.add(SceneLabel(num.toString(), kind, p.x, h + labelUp, -p.y, t.level))
        }
        return out
    }

    /**
     * A sector's name as it is matched ("E", " e ", "Sektor E", "Sector E", "7E" all give "E"); the name itself when it
     * is not of that form. Formations and models spell the same sector differently; a guess at a different sector never
     * comes of it (a name that is not one letter or letters keeps its digits).
     */
    fun sectorKey(name: String): String = StationIdentity.sectorKey(name)

    /** Whether a coach's sectors include [sector] (by [sectorKey]). */
    fun coachIn(c: Coach, sector: String): Boolean = sectorKey(sector).let { k -> c.sectors.any { sectorKey(it) == k } }

    /**
     * What to say at the end of the walk to the train: the coaches to board in the sector walked to. [numbers] the
     * coach numbers (front to back along the platform), [sectors] the sectors they stand in, in platform order;
     * [inSector] when they are the recommended coaches of that very sector.
     */
    data class BoardingCue(val numbers: List<Int>, val sectors: List<String>, val inSector: Boolean)

    /**
     * The coaches to board for a walk that ends in [sector] (null: no sector chosen): the recommended coaches in that
     * sector; when none is recommended there, the open coaches standing in it; else all recommended coaches. Null when
     * the layout has no coaches to name.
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
            if (here.isNotEmpty())
                return BoardingCue(here.mapNotNull { it.coach!!.number }, listOf(canonical(t, sector)), true)
            val open = withCoach.filter { !it.coach!!.closed && coachIn(it.coach, sector) }
            if (open.isNotEmpty() && picks.isEmpty())
                return BoardingCue(open.mapNotNull { it.coach!!.number }, listOf(canonical(t, sector)), false)
        }
        if (picks.isEmpty()) return null
        return BoardingCue(
            picks.mapNotNull { it.coach!!.number },
            sorted(picks.flatMap { it.coach!!.sectors }.distinctBy { sectorKey(it) }),
            false,
        )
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
        val known =
            uniq
                .filter { sectorKey(it) in keys }
                .map { keys.indexOf(sectorKey(it)) }
                .sorted()
                .map { displayOrder[it].trim() }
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
    @JvmOverloads
    fun focus(t: Layout, sector: String? = null, coachIndex: Int? = null, currentLook: XY? = null): Focus? {
        if (t.cars.isEmpty()) return null
        val key = sector?.let { sectorKey(it) }
        val sec = key?.let { k -> t.sectors.firstOrNull { sectorKey(it.name) == k } }
        val one = coachIndex?.let { i -> t.cars.firstOrNull { it.index == i && it.coach != null } }
        val inSec = sec?.let { s -> t.cars.filter { min(it.s1, s.s1) - max(it.s0, s.s0) > 1.0 } }.orEmpty()
        val picksIn = inSec.filter { it.coach?.recommended == true }
        val rec = t.cars.filter { it.coach?.recommended == true }
        val cars =
            when {
                one != null -> listOf(one)
                picksIn.isNotEmpty() -> picksIn
                inSec.isNotEmpty() -> inSec
                rec.isNotEmpty() -> rec
                else -> t.cars
            }
        val first = cars.minBy { it.s0 }
        val last = cars.maxBy { it.s1 }
        val along =
            (last.b - first.a)
                .let { d -> d * (1.0 / (len(d).takeIf { it > 0 } ?: 1.0)) }
                .takeIf { len(last.b - first.a) > 0.5 }
                ?: (first.b - first.a).let { it * (1.0 / (len(it).takeIf { l -> l > 0 } ?: 1.0)) }
        // Tighter framing on a single chosen coach so its windows, markings and sector edge read clearly;
        // never stretch a single coach's framing box back to an unrelated walk sector elsewhere on the platform.
        val pad = along * (if (one != null) COACH_M * 0.22 else COACH_M / 3.0)
        val a = first.a - pad
        val b = last.b + pad
        val pts = ArrayList<XY>()
        val platReach = if (one != null) 5.2 else 6.0
        for (p in listOf(a, b)) {
            pts.add(p - t.side * 2.0)
            pts.add(p + t.side * platReach)
        }
        val relevantSec =
            if (one != null) {
                t.sectors.firstOrNull { min(one.s1, it.s1) - max(one.s0, it.s0) > 1.0 }
            } else sec
        relevantSec?.let { pts.add(it.mid + t.side * 3.2) }
        // Look from the platform at the train, slanted along it towards the focus from the platform's middle;
        // when stepping between coaches near the middle, preserve an existing platform-side slant to avoid a 70° whip.
        val lo = t.sectors.minOfOrNull { it.s0 } ?: t.cars.first().s0
        val hi = t.sectors.maxOfOrNull { it.s1 } ?: t.cars.last().s1
        val midOffset = (first.s0 + last.s1) / 2 - (lo + hi) / 2
        val keepSlant =
            currentLook
                ?.takeIf { (it.x * t.side.x + it.y * t.side.y) < -0.25 && abs(midOffset) < COACH_M * 1.2 }
                ?.let { it.x * along.x + it.y * along.y }
                ?.takeIf { abs(it) > 0.15 }
        val sgn =
            when {
                keepSlant != null -> if (keepSlant >= 0.0) 1.0 else -1.0
                midOffset >= 0.0 -> 1.0
                else -> -1.0
            }
        val ang = Math.toRadians(if (one != null) 32.0 else 35.0)
        val v = t.side * -kotlin.math.cos(ang) + along * (sgn * kotlin.math.sin(ang))
        return Focus(pts, v * (1.0 / (len(v).takeIf { it > 0 } ?: 1.0)), cars)
    }

    /**
     * The coach a ray from the view meets first (its shaped body envelope, as [mesh] draws it), or null. [stretch]: the
     * view's upward stretch. Coaches without a known coach are not offered.
     */
    fun carAt(model: Station3D.Model, t: Layout, ray: StationPick.Ray, stretch: Double): Pair<Car, Double>? {
        val h = model.z(t.level)
        val zLo = if (t.offTrack) h + 0.05 else h - 0.45
        var best: Pair<Car, Double>? = null
        for (car in t.cars) {
            val c = car.coach ?: continue
            val d = car.b - car.a
            val l = len(d)
            if (l < 0.5) continue
            val u = d * (1.0 / l)
            val n = XY(-u.y, u.x)
            val hw = if (t.narrow && c.kind != CoachKind.LOCO) 1.35 else 1.48
            val zHi =
                h +
                    when {
                        t.offTrack -> 4.22
                        c.kind == CoachKind.LOCO -> 3.10
                        t.narrow -> 2.92
                        c.kind == CoachKind.RESTAURANT || c.kind == CoachKind.SLEEPER || c.kind == CoachKind.LUGGAGE ->
                            3.16
                        else -> 3.68
                    }
            // the ray in plan (x, y = −z) and height (y / stretch), relative to the coach's end a
            val ox = ray.ox - car.a.x
            val oy = -ray.oz - car.a.y
            val oh = ray.oy / stretch
            val dx = ray.dx
            val dy = -ray.dz
            val dh = ray.dy / stretch
            var t0 = 0.0
            var t1 = Double.POSITIVE_INFINITY
            fun slab(o: Double, dir: Double, lo: Double, hi: Double): Boolean {
                if (abs(dir) < 1e-12) return o in lo..hi
                var a = (lo - o) / dir
                var b = (hi - o) / dir
                if (a > b) {
                    val x = a
                    a = b
                    b = x
                }
                t0 = max(t0, a)
                t1 = min(t1, b)
                return t0 <= t1
            }
            val ok =
                slab(ox * u.x + oy * u.y, dx * u.x + dy * u.y, 0.0, l) &&
                    slab(ox * n.x + oy * n.y, dx * n.x + dy * n.y, -hw, hw) &&
                    slab(oh, dh, zLo, zHi)
            if (ok && (best == null || t0 < best.second)) best = Pair(car, t0)
        }
        return best
    }

    /** Whether [a] and [b] name the same platform ("7", "Gleis 7", "7A-D"). */
    fun samePlatform(a: String?, b: String?): Boolean = StationIdentity.same(a, b)
}
