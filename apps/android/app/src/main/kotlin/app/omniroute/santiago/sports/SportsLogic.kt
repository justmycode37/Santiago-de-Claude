package app.omniroute.santiago.sports

import java.text.Normalizer
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

/** What a person picked in an area: a run or trail, a lift, a restaurant or other place. */
data class Pick(val type: PickType, val index: Int)

enum class PickType {
    TRACK,
    LIFT,
    SPOT,
}

/** Where a route starts or ends, and what to call it; `areaId`, the area it was picked in (area boxes overlap). */
data class Endpoint(
    val title: String,
    val at: LngLat,
    val pick: Pick? = null,
    val you: Boolean = false,
    val areaId: String? = null,
)

/** A box of the map on screen. */
data class GeoBox(val west: Double, val south: Double, val east: Double, val north: Double) {
    fun intersects(a: AreaInfo) = a.west < east && a.east > west && a.south < north && a.north > south
}

/** An area in the list, with how far it is from the map's centre (0: its box has it) and whether it is in view. */
data class RankedArea(val info: AreaInfo, val distanceM: Double, val inView: Boolean)

/** Text and colours of the sports screens that do not depend on Compose. English; the screens translate it. */
internal object SportsText {
    private val folded = Regex("\\p{Mn}+")
    private val spaces = Regex("[^a-z0-9]+")

    /** Lower case, no accents, words separated by single spaces: "Hahnenmoos-Büel" → "hahnenmoos buel". */
    fun fold(s: String): String =
        Normalizer.normalize(s.lowercase().replace("ß", "ss"), Normalizer.Form.NFD)
            .replace(folded, "")
            .replace(spaces, " ")
            .trim()

    /** "12 min", "1 h 05 min", "under a minute". */
    fun duration(seconds: Double): String {
        if (!seconds.isFinite()) return "—"
        val min = (seconds / 60).roundToInt()
        return when {
            min < 1 -> if (seconds < 1) "0 min" else "under a minute"
            min < 60 -> "$min min"
            else -> "${min / 60} h ${(min % 60).toString().padStart(2, '0')} min"
        }
    }

    /** "850 m", "3.4 km", "12 km". */
    fun distance(m: Double): String =
        when {
            !m.isFinite() -> "—"
            m < 100 -> "${m.roundToInt()} m"
            m < 1000 -> "${(m / 10).roundToInt() * 10} m"
            m < 10_000 -> "${(m / 100).roundToInt() / 10.0} km"
            else -> "${(m / 1000).roundToInt()} km"
        }

    fun metres(m: Double) = "${m.roundToInt()} m"

    fun liftKind(kind: String) =
        when (kind) {
            "chair_lift" -> "Chair lift"
            "gondola",
            "mixed_lift" -> "Gondola"
            "cable_car" -> "Cable car"
            "funicular" -> "Funicular"
            "drag_lift",
            "j-bar" -> "Drag lift"
            "t-bar" -> "T-bar"
            "platter" -> "Button lift"
            "rope_tow" -> "Rope tow"
            "magic_carpet" -> "Magic carpet"
            else -> "Other lift" // not "Lift": the web dictionary has that as a building lift (elevator)
        }

    fun spotKind(kind: String) =
        when (kind) {
            "restaurant" -> "Restaurant"
            "cafe" -> "Café"
            "fast_food" -> "Snack bar"
            "bar",
            "pub" -> "Bar"
            "alpine_hut" -> "Mountain hut"
            "bicycle" -> "Bike shop"
            "bicycle_rental" -> "Bike rental"
            "bicycle_repair_station" -> "Repair station"
            else -> "Place"
        }

    /** Places for the bike, not for the rider. */
    fun isBikeService(kind: String) = kind == "bicycle" || kind == "bicycle_rental" || kind == "bicycle_repair_station"

    /** A run's or trail's kind of grade: "Blue run", "S2". -1: untagged. */
    fun gradeName(sport: Sport, grade: Int): String =
        if (sport == Sport.SKI)
            when (grade) {
                0 -> "Beginners’ run"
                1 -> "Blue run"
                2 -> "Red run"
                3,
                4 -> "Black run"
                5 -> "Ski route"
                else -> "Run"
            }
        else if (grade in 0..5) "S$grade" else "Road or track"

    /** One line on what the grade means, from the OpenStreetMap mtb:scale. */
    fun gradeHint(sport: Sport, grade: Int): String =
        if (sport == Sport.SKI)
            when (grade) {
                0,
                1 -> "Easy"
                2 -> "Intermediate"
                3 -> "Difficult"
                4 -> "Expert"
                5 -> "Off-piste: unprepared and unpatrolled"
                else -> "No difficulty mapped"
            }
        else
            when (grade) {
                0 -> "Gravel or paved, easy"
                1 -> "Simple singletrack"
                2 -> "Obstacles, tight turns"
                3 -> "Difficult, steep, rocky"
                4 -> "Very difficult"
                5 -> "Extreme"
                else -> "For getting about"
            }

    /** A route option named by the hardest grade it takes. */
    fun optionName(sport: Sport, hardest: Int): String =
        if (sport == Sport.SKI)
            when (hardest) {
                0,
                1 -> "Blue runs"
                2 -> "With red"
                3 -> "With black"
                4 -> "With expert runs"
                else -> "With ski routes"
            }
        else if (hardest <= 0) "Easy trails" else "Up to S$hardest"

    /** A step of a route: "Gondola · Adelboden – Geils", "Red run 25", "Walk". */
    fun stepName(sport: Sport, leg: Leg): String =
        when (leg.kind) {
            LegKind.LIFT -> listOf(liftKind(leg.what ?: ""), leg.name).filter { it.isNotEmpty() }.joinToString(" · ")
            LegKind.WALK -> if (sport == Sport.BIKE) "Push the bike" else "Walk or sidestep"
            LegKind.TRACK ->
                listOf(gradeName(sport, leg.grade), leg.name).filter { it.isNotEmpty() }.joinToString(" · ")
        }
}

/** Colours of the runs and trails, as the web maps draw them (`#rrggbb`). */
internal object SportsColors {
    fun grade(sport: Sport, grade: Int, dark: Boolean): String =
        if (sport == Sport.SKI)
            when (grade) {
                0,
                1 -> "#2a6fdb"
                2 -> "#d8312b"
                3,
                4 -> if (dark) "#eeeeee" else "#111111"
                5 -> "#e8a200"
                else -> if (dark) "#9a9a9f" else "#7a7a80"
            }
        else
            when (grade) {
                0 -> "#1f8a3a"
                1 -> "#2a6fdb"
                2 -> "#d8312b"
                3,
                5 -> if (dark) "#eeeeee" else "#111111"
                4 -> if (dark) "#c99bf5" else "#6b21a8"
                else -> if (dark) "#7a7a80" else "#9a9aa0"
            }

    /** S4 and S5 are dashed as well, so the colour is never the only difference. */
    fun dashed(sport: Sport, grade: Int) = sport == Sport.BIKE && (grade == 4 || grade == 5)

    fun lift(dark: Boolean) = if (dark) "#d1d1d6" else "#2c2c2e"

    fun other() = "#8e8e93"

    const val HIGHLIGHT = "#ff7241"
    const val ROUTE_OTHER = "#9a9aa0"
}

/** The areas to list: those whose names have every word of the query, else all, in view first, then nearest. */
internal fun rankAreas(list: List<AreaInfo>, query: String, lon: Double, lat: Double, view: GeoBox?): List<RankedArea> {
    val words = SportsText.fold(query).split(' ').filter { it.isNotEmpty() }
    val ranked = ArrayList<RankedArea>()
    for (a in list) {
        val name = SportsText.fold(a.name)
        if (words.any { it !in name }) continue
        ranked.add(RankedArea(a, a.distanceM(lon, lat), view?.intersects(a) == true))
    }
    val q = words.joinToString(" ")
    return if (q.isEmpty())
        ranked.sortedWith(compareByDescending<RankedArea> { it.inView }.thenBy { it.distanceM }.thenBy { it.info.name })
    else
        ranked.sortedWith(
            compareByDescending<RankedArea> { SportsText.fold(it.info.name).startsWith(q) }
                .thenByDescending { SportsText.fold(it.info.shortName).split(' ').any { w -> w.startsWith(words[0]) } }
                .thenBy { it.distanceM }
                .thenBy { it.info.name },
        )
}

/**
 * The areas whose boxes, widened by `marginM`, have a point, best first: the one whose runs and lifts are nearest, of
 * those loaded (boxes overlap: a smaller box can lie inside a neighbour's runs); then a box that has it without the
 * margin; then the smallest.
 */
internal fun areasAt(
    list: List<AreaInfo>,
    loaded: Map<String, Area>,
    lon: Double,
    lat: Double,
    marginM: Double = 0.0,
): List<AreaInfo> {
    val near = ArrayList<AreaInfo>()
    val areas = JSONArray()
    for (a in list) {
        if (!a.contains(lon, lat, marginM)) continue
        val d = loaded[a.id]
        var best = Double.POSITIVE_INFINITY
        if (d != null) {
            for (l in d.lifts) best = minOf(best, beside(l.line, lon, lat).d)
            for (t in d.tracks) best = minOf(best, beside(t.line, lon, lat).d)
        }
        near.add(a)
        areas.put(JSONObject().put("bounds", a.trailBounds()).put("distance", best.takeIf(Double::isFinite)))
    }
    return near.trailOrder("rank", JSONObject().put("point", LngLat(lon, lat).trailPoint()).put("areas", areas))
}

/** One hit of a search in an area. */
data class Hit(val pick: Pick, val title: String, val subtitle: String)

/** The runs/trails, lifts and places of an area whose name has every word of the query, at most `limit` per kind. */
internal fun searchArea(area: Area, query: String, limit: Int = 40): List<Hit> {
    val words = SportsText.fold(query).split(' ').filter { it.isNotEmpty() }
    if (words.isEmpty()) return emptyList()
    fun has(name: String): Boolean {
        val f = SportsText.fold(name)
        return f.isNotEmpty() && words.all { it in f }
    }
    val out = ArrayList<Hit>()
    var n = 0
    for ((i, s) in area.spots.withIndex()) if (has(s.name) && n++ < limit)
        out.add(Hit(Pick(PickType.SPOT, i), s.name, SportsText.spotKind(s.kind)))
    n = 0
    for ((i, l) in area.lifts.withIndex()) if (has(l.name) && n++ < limit)
        out.add(Hit(Pick(PickType.LIFT, i), l.name, SportsText.liftKind(l.kind)))
    n = 0
    for ((i, t) in area.tracks.withIndex()) if ((has(t.name) || has(t.ref)) && n++ < limit) {
        out.add(Hit(Pick(PickType.TRACK, i), t.label, SportsText.gradeName(area.sport, t.grade)))
    }
    return out
}

/** The place, lift or run nearest a tap, within the given metres, preferring places, then lifts, then runs. */
internal fun nearestFeature(
    area: Area,
    lon: Double,
    lat: Double,
    spotM: Double = 45.0,
    liftM: Double = 50.0,
    trackM: Double = 40.0,
): Pick? {
    var spot = -1
    var sd = spotM
    for ((i, s) in area.spots.withIndex()) {
        val d = distM(lon, lat, s.lon, s.lat)
        if (d <= sd) {
            sd = d
            spot = i
        }
    }
    if (spot >= 0) return Pick(PickType.SPOT, spot)
    var lift = -1
    var ld = liftM
    for ((i, l) in area.lifts.withIndex()) {
        val d = beside(l.line, lon, lat).d
        if (d <= ld) {
            ld = d
            lift = i
        }
    }
    if (lift >= 0) return Pick(PickType.LIFT, lift)
    var track = -1
    var td = trackM
    for ((i, t) in area.tracks.withIndex()) {
        // roads and tracks of the bike data only for getting about: picked only when nothing else is near
        val d = beside(t.line, lon, lat).d + if (area.sport == Sport.BIKE && t.grade < 0 && t.ref.isEmpty()) 15 else 0
        if (d <= td) {
            td = d
            track = i
        }
    }
    return if (track >= 0) Pick(PickType.TRACK, track) else null
}

/**
 * The runs or trails shown, by grade filter (empty: all) and name query; ungraded roads and tracks of the bike data
 * only when asked for.
 */
internal fun filterTracks(
    area: Area,
    grades: Set<Int>,
    query: String,
    includeUnrated: Boolean = false,
    limit: Int = 400,
): List<Int> {
    val q = SportsText.fold(query)
    val out = ArrayList<Int>()
    for ((i, t) in area.tracks.withIndex()) {
        val rated = t.grade >= 0 || t.ref.isNotEmpty() || t.name.isNotEmpty()
        if (area.sport == Sport.BIKE && !rated && !includeUnrated && grades.isEmpty()) continue
        if (grades.isNotEmpty() && (if (t.grade >= 0) t.grade else -1) !in grades) continue
        if (q.isNotEmpty()) {
            val f = SportsText.fold(t.name + " " + t.ref)
            if (!q.split(' ').all { it in f }) continue
        }
        // ski runs are named or numbered; a nameless one on a bike trail is not worth a row
        if (t.label.isEmpty() && q.isNotEmpty()) continue
        out.add(i)
    }
    // named first, then by grade, then by length
    return out.sortedWith(
            compareByDescending<Int> { area.tracks[it].label.isNotEmpty() }
                .thenBy { if (area.tracks[it].grade < 0) 9 else area.tracks[it].grade }
                .thenBy { area.tracks[it].label },
        )
        .take(limit)
}

/** A km/h as the web writes it: whole numbers. */
internal fun kmhText(kmh: Double) = "${kmh.roundToInt()} km/h"

/** The box around a route or an area for the camera, a little larger than its points. */
internal fun boxOf(points: List<LngLat>): GeoBox? {
    if (points.isEmpty()) return null
    var w = Double.POSITIVE_INFINITY
    var s = Double.POSITIVE_INFINITY
    var e = Double.NEGATIVE_INFINITY
    var n = Double.NEGATIVE_INFINITY
    for (p in points) {
        w = minOf(w, p.lon)
        e = maxOf(e, p.lon)
        s = minOf(s, p.lat)
        n = maxOf(n, p.lat)
    }
    // at least about 300 m across
    val pad = 0.0015
    return GeoBox(w - pad, s - pad, e + pad, n + pad)
}

/** Metres a run or trail drops from its first point to its last (heights are the bike data's only; null for none). */
internal fun descentM(t: Track): Double? {
    val z = t.line.z ?: return null
    if (z.size < 2 || (z.first() == 0.0 && z.last() == 0.0)) return null
    return z.first() - z.last()
}

/** The groups of grades the filter chips toggle: ski blue/red/black/ski routes, bike S0…S5. */
internal fun gradeGroups(sport: Sport): List<Pair<String, Set<Int>>> =
    if (sport == Sport.SKI)
        listOf("Blue runs" to setOf(0, 1), "Red runs" to setOf(2), "Black runs" to setOf(3, 4), "Ski route" to setOf(5))
    else (0..5).map { "S$it" to setOf(it) }

/**
 * Shape of a web `.ski-dot` / `.mtb-dot` indicator: S4/S5 are rotated diamonds, lifts are rounded squares, walks hollow
 * rings.
 */
internal enum class SportsDotStyle {
    CIRCLE,
    DIAMOND,
    LIFT,
    WALK,
}

/** The dot colour and shape for a run or trail grade, matching `ski.css` / `mtb.css`. */
internal fun dotStyleForTrack(sport: Sport, grade: Int): SportsDotStyle =
    if (sport == Sport.BIKE && (grade == 4 || grade == 5)) SportsDotStyle.DIAMOND else SportsDotStyle.CIRCLE

/** Colour hex and dot shape for a route option card (tracks, else lift-only, else walk-only). */
internal fun routeDotSpec(sport: Sport, route: Route, dark: Boolean): Pair<String, SportsDotStyle> {
    val hasTracks = route.legs.any { it.kind == LegKind.TRACK }
    if (hasTracks) return SportsColors.grade(sport, route.hardest, dark) to dotStyleForTrack(sport, route.hardest)
    if (route.legs.any { it.kind == LegKind.LIFT }) return SportsColors.lift(dark) to SportsDotStyle.LIFT
    return SportsColors.other() to SportsDotStyle.WALK
}

/** Primary kind key for a route option (matching web `kindOf()`): hardest grade, "By lift", or "On foot". */
internal fun routeKindKey(sport: Sport, route: Route): String =
    when {
        route.legs.any { it.kind == LegKind.TRACK } -> SportsText.optionName(sport, route.hardest)
        route.legs.any { it.kind == LegKind.LIFT } -> "By lift"
        else -> "On foot"
    }

/** Steps shown in the foldable step list (matching web `legList()`: skips < 100 m transfer walks unless walk-only). */
internal fun routeVisibleLegs(route: Route): List<Leg> {
    val filtered = route.legs.filter { it.kind != LegKind.WALK || it.m >= 100.0 }
    return if (filtered.isNotEmpty()) filtered else route.legs
}

/** Distance in metres from `(lon, lat)` to a polyline; infinity when fewer than two points. */
internal fun distToPointsM(points: List<LngLat>, lon: Double, lat: Double): Double {
    if (points.size < 2) return Double.POSITIVE_INFINITY
    val ky = M_PER_DEG
    val kx = cos(lat * PI / 180.0) * ky
    var best = Double.POSITIVE_INFINITY
    for (i in 1 until points.size) {
        val ax = (points[i - 1].lon - lon) * kx
        val ay = (points[i - 1].lat - lat) * ky
        val dx = (points[i].lon - lon) * kx - ax
        val dy = (points[i].lat - lat) * ky - ay
        val len2 = dx * dx + dy * dy
        val t = if (len2 > 0.0) max(0.0, min(1.0, -(ax * dx + ay * dy) / len2)) else 0.0
        val e = hypot(ax + t * dx, ay + t * dy)
        if (e < best) best = e
    }
    return best
}

/** Minimum distance in metres from `(lon, lat)` to any leg of [route]. */
internal fun distToRouteM(route: Route, lon: Double, lat: Double): Double {
    var best = Double.POSITIVE_INFINITY
    for (leg in route.legs) {
        val d = distToPointsM(leg.points, lon, lat)
        if (d < best) best = d
    }
    return best
}

/**
 * Picks an unselected route alternative tapped on the map, mirroring web `tap()` in `ski/index.ts` and `mtb/index.ts`:
 * only selects an alternative within [maxM] metres that is strictly closer (by [marginM]) than the currently chosen
 * route, so taps on shared stretches keep the chosen route.
 */
internal fun routeOptionAtTap(
    options: List<Route>,
    chosen: Int,
    lon: Double,
    lat: Double,
    maxM: Double = 110.0,
    marginM: Double = 10.0,
): Int? {
    if (options.size < 2) return null
    val pickedDist = options.getOrNull(chosen)?.let { distToRouteM(it, lon, lat) } ?: Double.POSITIVE_INFINITY
    var bestIdx = -1
    var bestScore = Double.POSITIVE_INFINITY
    for ((i, r) in options.withIndex()) {
        if (i == chosen) continue
        val score = distToRouteM(r, lon, lat) + marginM
        if (score <= maxM && score < pickedDist && score < bestScore) {
            bestScore = score
            bestIdx = i
        }
    }
    return if (bestIdx >= 0) bestIdx else null
}

/** Top-level views inside [SportsSheet], ordered by navigation depth. */
internal enum class SportsView {
    AREAS,
    AREA,
    ROUTE,
}

/** Directional transition between [SportsView] panels, collapsing to [NONE] under reduced motion. */
internal enum class SportsViewTransition {
    NONE,
    FORWARD,
    BACK,
}

internal fun sportsViewTransition(
    from: SportsView,
    to: SportsView,
    reducedMotion: Boolean,
): SportsViewTransition {
    if (reducedMotion || from == to) return SportsViewTransition.NONE
    return if (to.ordinal > from.ordinal) SportsViewTransition.FORWARD else SportsViewTransition.BACK
}
