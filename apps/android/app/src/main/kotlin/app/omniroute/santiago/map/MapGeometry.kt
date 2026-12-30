package app.omniroute.santiago.map

import app.omniroute.santiago.community.communityPinStyle
import app.omniroute.santiago.community.isCommunityPin
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.CoverKind
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.QuayNoun
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkStepKind
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import org.json.JSONObject

/** A GPX track, a ski route or another path in travel order; colors are six-digit CSS hex. */
data class MapTrail(val points: List<Coord>, val color: String, val dashed: Boolean = false)

internal data class SignText(
    val platform: String = "Platform",
    val bay: String = "Bay",
    val pier: String = "Pier",
    val stop: String = "Stop",
)

internal data class RouteInput(
    val journey: Journey?,
    val trip: Trip?,
    val dark: Boolean,
    val activeLeg: Int?,
    val labels: SignText,
    val profiles: List<StationProfile> = emptyList(),
    val tunnels: TunnelNetwork? = null,
    val friend: Journey? = null,
)

internal fun Coord.usable() = lat in -85.0..85.0 && lon in -180.0..180.0 && (latE7 != 0 || lonE7 != 0)

internal class Bounds {
    var west = Double.POSITIVE_INFINITY
        private set

    var south = Double.POSITIVE_INFINITY
        private set

    var east = Double.NEGATIVE_INFINITY
        private set

    var north = Double.NEGATIVE_INFINITY
        private set

    val empty
        get() = west > east

    val center
        get() = coord((north + south) / 2, (east + west) / 2)

    fun add(point: Coord) {
        if (!point.usable()) return
        west = min(west, point.lon)
        east = max(east, point.lon)
        south = min(south, point.lat)
        north = max(north, point.lat)
    }

    fun add(other: Bounds) {
        west = min(west, other.west)
        east = max(east, other.east)
        south = min(south, other.south)
        north = max(north, other.north)
    }
}

internal const val EMPTY_FEATURES = """{"type":"FeatureCollection","features":[]}"""

internal data class Shapes(
    val json: String = EMPTY_FEATURES,
    val bounds: Bounds = Bounds(),
    val walks: List<StationWalk> = emptyList(),
    val icons: Map<String, Place> = emptyMap(),
    val targets: PlaceTargets? = null,
)

/**
 * Indices in rendered GeoJSON refer to the list from which that particular tile was built. MapLibre can keep it on
 * screen while a newer query is still being processed.
 */
internal class PlaceTargets(private val pins: List<Place>, private val selected: Place?) {
    fun resolve(index: Int, id: String?, name: String?): Place? {
        if (name == null || id == null) return null
        val pin = if (index == -1) selected else pins.getOrNull(index)
        return pin?.takeIf { it.id == id && it.name == name }
    }
}

/**
 * Native GeoJsonSource accepts the serialised collection directly. Stream large ride paths on a worker instead of
 * allocating a JSON array and two boxed Doubles per coordinate.
 */
private class Features {
    private val output = StringBuilder("""{"type":"FeatureCollection","features":[""")
    private val bounds = Bounds()
    private val walks = ArrayList<StationWalk>()
    private var first = true

    private fun feature(type: String, properties: Array<out Pair<String, Any>>) {
        if (!first) output.append(',')
        first = false
        output.append("""{"type":"Feature","properties":{""")
        properties.forEachIndexed { index, (key, value) ->
            if (index > 0) output.append(',')
            output.append(JSONObject.quote(key)).append(':')
            when (value) {
                is Number,
                is Boolean -> output.append(value)
                else -> output.append(JSONObject.quote(value.toString()))
            }
        }
        output.append("""},"geometry":{"type":"$type","coordinates":""")
    }

    private fun coordinate(lon: Double, lat: Double) {
        output.append('[').append(lon).append(',').append(lat).append(']')
    }

    fun point(lon: Double, lat: Double, vararg properties: Pair<String, Any>) {
        feature("Point", properties)
        coordinate(lon, lat)
        output.append("}}")
    }

    fun point(point: Coord, vararg properties: Pair<String, Any>) {
        if (point.usable()) {
            bounds.add(point)
            this.point(point.lon, point.lat, *properties)
        }
    }

    fun line(points: List<Coord>, vararg properties: Pair<String, Any>) {
        if (points.size < 2 || points.any { !it.usable() } || points.all { it == points[0] }) return
        feature("LineString", properties)
        output.append('[')
        points.forEachIndexed { i, point ->
            bounds.add(point)
            if (i > 0) output.append(',')
            coordinate(point.lon, point.lat)
        }
        output.append("]}}")
    }

    fun raised(part: StationWalk, points: List<Coord>) {
        walks.add(part)
        for (i in part.begin..part.end) bounds.add(points[i])
    }

    fun finish() = Shapes(output.append("]}").toString(), bounds, walks)
}

internal fun routeShapes(input: RouteInput): Shapes {
    val features = Features()
    val trip = input.trip
    // Render only their rides, with no second set of platform labels or private walks. Keeping both lines
    // in ROUTE includes their part in a single camera fit and removes it when the preview closes.
    if (trip == null && input.journey != null) {
        input.friend?.legsList?.forEach { leg ->
            if (leg.hasRide())
                with(leg.ride) {
                    val points =
                        ridePath(path, geometry)
                            ?: (listOf(from) + intermediateList + to).filter { !it.skipped }.map { it.quay.pos }
                    features.line(points, "kind" to "friend")
                }
        }
    }
    if (trip != null) {
        features.ride(trip.line, trip.headsign, trip.path, trip.geometry, trip.callsList, input, 1.0)
    } else
        input.journey?.legsList?.forEachIndexed { index, leg ->
            val opacity =
                when {
                    input.activeLeg == null || input.activeLeg == index -> 1.0
                    index < input.activeLeg -> 0.35
                    else -> 0.5
                }
            if (leg.hasRide())
                with(leg.ride) {
                    val calls = listOf(from) + intermediateList + to
                    features.ride(line, headsign, path, geometry, calls, input, opacity)
                }
            else if (leg.hasWalk()) features.walk(leg.walk, opacity, input.profiles)
        }
    return features.finish()
}

private fun ridePath(path: String, geometry: String): List<Coord>? {
    fun decoded(value: String) = decodePath(value).takeIf { line -> line.size > 1 && line.all { it.usable() } }
    return decoded(path) ?: decoded(geometry)
}

internal const val TUNNEL_RAMP_M = 40.0
private const val TUNNEL_RAMP_STEPS = 16

internal data class TunnelSlice(val points: List<Coord>, val deep: Double)

/**
 * Splits an underground ride stretch into short portal fade slices (0 < deep < 1) over [TUNNEL_RAMP_M] metres from each
 * surface portal and a single interior stretch (deep = 1), matching the web and iPhone line transition.
 */
internal fun tunnelRampSlices(
    points: List<Coord>,
    fromSurface: Boolean,
    toSurface: Boolean,
): List<TunnelSlice> {
    if (points.size < 2 || (!fromSurface && !toSurface)) return listOf(TunnelSlice(points, 1.0))
    val cum = DoubleArray(points.size)
    val latScale = 111_195.0
    for (i in 1 until points.size) {
        val a = points[i - 1]
        val b = points[i]
        val lonScale = latScale * cos(Math.toRadians((a.lat + b.lat) * 0.5))
        cum[i] = cum[i - 1] + hypot((b.lon - a.lon) * lonScale, (b.lat - a.lat) * latScale)
    }
    val total = cum.last()
    if (total <= 0.0) return listOf(TunnelSlice(points, 1.0))
    val maxEach = if (fromSurface && toSurface) total / 2.0 else total
    val cuts = ArrayList<Double>(TUNNEL_RAMP_STEPS * 2 + 2)
    cuts.add(0.0)
    if (fromSurface) {
        val end = min(TUNNEL_RAMP_M, maxEach)
        val steps = max(1, ((end / TUNNEL_RAMP_M) * TUNNEL_RAMP_STEPS).roundToInt())
        for (k in 1..steps) cuts.add(end * k / steps)
    }
    if (toSurface) {
        val span = min(TUNNEL_RAMP_M, maxEach)
        val start = total - span
        val steps = max(1, ((span / TUNNEL_RAMP_M) * TUNNEL_RAMP_STEPS).roundToInt())
        for (k in 0 until steps) {
            val d = start + span * k / steps
            if (d > cuts.last() + 1e-3) cuts.add(d)
        }
    }
    if (total > cuts.last() + 1e-3) cuts.add(total) else cuts[cuts.lastIndex] = total

    fun atDistance(d: Double): Coord {
        if (d <= 0.0) return points.first()
        if (d >= total) return points.last()
        var lo = 1
        var hi = cum.lastIndex
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (cum[mid] < d) lo = mid + 1 else hi = mid
        }
        val seg = cum[lo] - cum[lo - 1]
        val f = if (seg > 0.0) ((d - cum[lo - 1]) / seg).coerceIn(0.0, 1.0) else 0.0
        val a = points[lo - 1]
        val b = points[lo]
        return coord(a.lat + (b.lat - a.lat) * f, a.lon + (b.lon - a.lon) * f)
    }

    val slices = ArrayList<TunnelSlice>(cuts.size - 1)
    for (s in 0 until cuts.lastIndex) {
        val a = cuts[s]
        val b = cuts[s + 1]
        if (b - a < 1e-4) continue
        val pA = atDistance(a)
        val pB = atDistance(b)
        val slice = ArrayList<Coord>()
        slice.add(pA)
        var i = 1
        while (i < points.lastIndex && cum[i] <= a + 1e-4) i++
        while (i < points.lastIndex && cum[i] < b - 1e-4) slice.add(points[i++])
        if (slice.last() != pB) slice.add(pB)
        if (slice.size < 2) continue
        val mid = (a + b) * 0.5
        val near =
            min(
                if (fromSurface) mid else Double.POSITIVE_INFINITY,
                if (toSurface) total - mid else Double.POSITIVE_INFINITY,
            )
        val deep =
            if (near >= TUNNEL_RAMP_M) 1.0
            else {
                val t = (near / TUNNEL_RAMP_M).coerceIn(0.0, 1.0)
                ((t * t * (3.0 - 2.0 * t)) * 1000.0).roundToInt() / 1000.0
            }
        slices.add(TunnelSlice(slice, deep))
    }
    return slices.ifEmpty { listOf(TunnelSlice(points, 1.0)) }
}

private fun Features.ride(
    service: Line,
    headsign: String,
    path: String,
    geometry: String,
    calls: List<StopCall>,
    input: RouteInput,
    opacity: Double,
) {
    val colors = lineColors(service, headsign)
    val color = if (input.dark) colors.dline else colors.line
    val stops = calls.filter { !it.skipped && it.quay.pos.usable() }
    val coords = ridePath(path, geometry)
    // A straight connector between stops contains no evidence of the actual track travelled.
    val parts = if (coords != null && service.mode.onRails()) input.tunnels?.ride(coords).orEmpty() else emptyList()
    if (parts.isEmpty()) {
        line(coords ?: stops.map { it.quay.pos }, "kind" to "ride", "color" to color, "opacity" to opacity)
    } else
        for ((index, part) in parts.withIndex()) {
            if (part.underground) {
                // Only a portal that was found is one: next to it the tracks may just not be known.
                val fromPortal = index > 0 && parts[index - 1].portalAtEnd
                for (slice in tunnelRampSlices(part.points, fromPortal, part.portalAtEnd)) {
                    line(
                        slice.points,
                        "kind" to "ride-tunnel",
                        "color" to color,
                        "opacity" to opacity,
                        "deep" to slice.deep,
                    )
                }
            } else {
                line(part.points, "kind" to "ride", "color" to color, "opacity" to opacity)
            }
            if (part.portalAtEnd) point(part.points.last(), "kind" to "portal", "opacity" to opacity)
        }
    stops.forEachIndexed { index, stop ->
        val q = stop.quay
        point(
            q.pos,
            "kind" to "stop",
            "color" to color,
            "end" to (index == 0 || index == stops.lastIndex),
            "opacity" to opacity,
            "stationId" to q.stationId,
            "name" to q.stationName,
            "ref" to q.label,
            "lat" to q.pos.latE7,
            "lng" to q.pos.lonE7,
        )
        if (index == 0 && q.label.isNotBlank()) {
            val noun =
                when (q.noun) {
                    QuayNoun.QUAY_NOUN_TRACK -> input.labels.platform
                    QuayNoun.QUAY_NOUN_EDGE,
                    QuayNoun.QUAY_NOUN_BAY -> input.labels.bay
                    QuayNoun.QUAY_NOUN_PIER -> input.labels.pier
                    else -> input.labels.stop
                }
            point(q.pos, "kind" to "sign", "opacity" to opacity, "label" to "$noun ${q.label}")
        }
    }
}

private fun Features.walk(walk: Walk, opacity: Double, profiles: List<StationProfile>) {
    val decoded = decodePath(walk.geometry).takeIf { line -> line.all { it.usable() } }.orEmpty()
    val path = decoded.takeIf { it.size > 1 } ?: listOf(walk.from.pos, walk.to.pos)
    fun piece(begin: Int, end: Int, kind: String) {
        if (begin >= 0 && end <= path.lastIndex && end > begin) {
            line(path.subList(begin, end + 1), "kind" to kind, "opacity" to opacity)
        }
    }
    if (walk.door.hasPos()) point(walk.door.pos, "kind" to "door", "opacity" to opacity)
    if (walk.approximate || decoded.size < 2) {
        piece(0, path.lastIndex, "guess")
        return
    }
    val start = if (walk.hasApproxStart() && walk.approxStart in 0 until path.lastIndex) walk.approxStart else 0
    val end = if (walk.hasApproxEnd() && walk.approxEnd in start..path.lastIndex) walk.approxEnd else path.lastIndex
    piece(0, start, "guess")
    piece(end, path.lastIndex, "guess")
    val projected = BooleanArray(path.lastIndex)
    for (part in stationWalks(walk, path, start, end, profiles, opacity)) {
        raised(part, path)
        projected.fill(true, part.begin, part.end)
    }

    // Coverage describes edges [from, to), while a level describes a vertex. A point at
    // level -1 puts both adjacent edges below ground. A covered range must not extend them.
    val cover = arrayOfNulls<CoverKind>(path.lastIndex)
    for (shelter in walk.coveredList) {
        val a = max(start, shelter.from)
        val b = min(end, shelter.to)
        for (i in a until b) cover[i] = shelter.kind
    }
    val lifts =
        walk.stepsList
            .filter { it.kind == WalkStepKind.WALK_STEP_KIND_LIFT }
            .mapNotNull { path.getOrNull(it.from) }
            .toSet()
    fun underground(i: Int) = i < walk.levelsCount && walk.getLevels(i).level < 0
    var begin = start
    var below = false
    var roof = false
    fun emit(to: Int) {
        if (to <= begin || projected[begin]) return
        piece(begin, to, if (below) "underpass" else "walk")
        if (roof) piece(begin, to, "covered")
    }
    for (i in start until end) {
        val next = underground(i) || underground(i + 1) || cover[i] == CoverKind.COVER_KIND_UNDERPASS
        val sheltered = !next && cover[i] != null
        if (i > start && (below != next || roof != sheltered || projected[i] != projected[i - 1])) {
            emit(i)
            if (below != next && path[i] !in lifts) point(path[i], "kind" to "portal", "opacity" to opacity)
            begin = i
        }
        below = next
        roof = sheltered
    }
    emit(end)
    for (step in walk.stepsList) {
        if (!step.hasToLevel() || !step.toLevel.isFinite() || step.toLevel == step.level || step.from !in path.indices)
            continue
        val arrow = if (step.toLevel > step.level) "↑" else "↓"
        val level = step.toLevel.toString().removeSuffix(".0")
        point(path[step.from], "kind" to "level", "opacity" to opacity, "label" to "$arrow $level")
    }
}

internal fun roadPortalShapes(portals: List<Coord>): String {
    val features = Features()
    for (point in portals) features.point(point)
    return features.finish().json
}

internal fun placeShapes(places: List<Place>, selected: Place? = null, language: String = "en"): Shapes {
    val features = Features()
    val icons = mutableMapOf<String, Place>()
    val chosen =
        if (selected == null) -1
        else
            places.indexOfFirst {
                if (selected.id.isBlank()) it.name == selected.name && it.pos == selected.pos else it.id == selected.id
            }
    fun emit(index: Int, place: Place, active: Boolean) {
        if (!place.pos.usable()) return
        val label = pinLabel(app.omniroute.santiago.places.localizedPlaceTitle(place, language), active)
        val pin = if (isCommunityPin(place)) communityPinStyle(place) else null
        if (pin != null) {
            // One sprite per glyph and palette. Venue titles and translated labels aren't part
            // of the key, so panning to a different town does not grow the sprite atlas.
            val key = "pin-${pin.fill.toString(16)}-${pin.ink.toString(16)}-${pin.glyph.hashCode()}"
            icons.putIfAbsent(key, place)
            val color = "#" + (pin.fill and 0xffffffL).toString(16).padStart(6, '0')
            features.point(
                place.pos,
                "index" to index,
                "id" to place.id,
                "name" to place.name,
                "color" to color,
                "icon" to key,
                "label" to label,
                "selected" to active,
            )
            return
        }
        val color =
            when (place.kind) {
                PlaceKind.PLACE_KIND_STATION -> "#175b91"
                PlaceKind.PLACE_KIND_POI -> "#9e4a30"
                else -> "#364558"
            }
        features.point(
            place.pos,
            "index" to index,
            "id" to place.id,
            "rank" to (index + 1).coerceAtLeast(1).toString(),
            "name" to place.name,
            "label" to label,
            "color" to color,
            "selected" to active,
        )
    }
    for ((index, place) in places.withIndex()) if (index != chosen) emit(index, place, false)
    // The community sheet can refresh before its selected venue returns in the new viewport.
    // Keep that venue visible, and draw it last to avoid hiding the selected glyph.
    if (selected != null) emit(chosen, places.getOrNull(chosen) ?: selected, true)
    return features.finish().copy(icons = icons, targets = PlaceTargets(places, selected))
}

private val hexColor = Regex("#[A-Fa-f0-9]{6}")

internal fun trailShapes(trails: List<MapTrail>): Shapes {
    val features = Features()
    for (trail in trails) {
        val color = trail.color.takeIf(hexColor::matches) ?: "#097568"
        features.line(trail.points, "color" to color, "dashed" to trail.dashed)
    }
    return features.finish()
}

internal data class PlatformSelection(val stationId: String, val ref: String)

/**
 * Only an edge of the selected station may light up. Platform 1 at a neighbouring bus stop must not inherit a train
 * board's selection, even if it is a few metres closer to the tap.
 */
internal fun platformHighlight(data: Platforms, selected: PlatformSelection): Shapes {
    val features = Features()
    val label = StationIdentity.key(selected.ref)
    if (label.isEmpty()) return features.finish()
    for (edge in data.edges(selected.stationId)) {
        val ref = data.ref(edge)
        if (StationIdentity.key(ref) != label) continue
        val place = data.at(edge) ?: continue
        features.point(
            place.pos,
            "ref" to ref,
            "radius" to (4 + ref.length * 5).coerceIn(13, 25),
            "stationId" to place.id,
            "name" to place.name,
            "lat" to place.pos.latE7,
            "lng" to place.pos.lonE7,
        )
    }
    return features.finish()
}

internal fun platformShapes(data: Platforms, box: BBox): String {
    val features = Features()
    data.visible(box) { edge, lng, lat, ref ->
        features.point(lng, lat, "edge" to edge, "ref" to ref)
    }
    return features.finish().json
}
