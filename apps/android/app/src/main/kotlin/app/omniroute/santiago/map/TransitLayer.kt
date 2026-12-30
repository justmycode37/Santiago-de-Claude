package app.omniroute.santiago.map

import android.content.Context
import android.graphics.PointF
import android.view.MotionEvent
import app.omniroute.santiago.community.eventCount
import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.isStation
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.stationIdOf
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.openPublic
import app.omniroute.santiago.places.kindAndAddress
import app.omniroute.santiago.places.localizedPlaceKind
import app.omniroute.santiago.places.localizedPlaceTitle
import com.google.protobuf.MessageLite
import java.io.IOException
import java.util.Base64
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kotlin.math.hypot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private fun Coord.at() = JSONArray().put(lon).put(lat)

/** Languages the engine's names of nameless places may be in. */
private val KIND_LANGUAGES = listOf("de", "fr", "it")

/** Words for what a place is, the last one in [language]: a caption leaves them out where its sign says as much. */
internal fun placeKinds(place: Place, language: String): List<String> {
    if (place.isStation || place.kind == PlaceKind.PLACE_KIND_ADDRESS || place.kind == PlaceKind.PLACE_KIND_COORD)
        return emptyList()
    // (a name like "Defibrillator (AED)" is itself a word for a kind)
    val name = place.name.trim().takeIf { name -> KIND_LANGUAGES.any { localizedPlaceKind(name, it) != name } }
    return listOf(name.orEmpty(), kindAndAddress(place.name, place.category, place.detail).kind, place.category)
        .map(String::trim)
        .filter(String::isNotEmpty)
        .distinct()
        .flatMap { kind -> listOf(kind) + (KIND_LANGUAGES + language).map { localizedPlaceKind(kind, it) } }
}

private fun pinName(place: Place, language: String): String {
    val name = localizedPlaceTitle(place, language)
    // (the app's own words, such as "Dropped pin")
    if (place.kind != PlaceKind.PLACE_KIND_COORD || place.id.isNotBlank()) return name
    return TranslationAssets.immediateOfflineDictionary(language.lowercase().substringBefore('-').substringBefore('_'))[
            name.trim()] ?: name
}

/** A pin of a journey that can be moved: where it starts, where it ends, or the place on the way of that number. */
sealed interface TripPin {
    data object Start : TripPin

    data object End : TripPin

    data class Via(val index: Int) : TripPin

    companion object {
        /** By what the map's engine calls it. */
        internal fun of(id: String): TripPin? =
            when (id) {
                "start" -> Start
                "end" -> End
                else -> id.removePrefix(VIA).takeIf { it != id }?.toIntOrNull()?.let(::Via)
            }

        internal const val VIA = "via"
    }
}

/**
 * The places a journey was asked to go through, but where a ride begins or ends: that stop has its own mark. While no
 * journey goes there, or not yet, those that were [asked] for.
 */
internal fun viaPins(journey: Journey?, asked: List<Via> = emptyList()): Map<String, Place> {
    val stops =
        journey
            ?.legsList
            .orEmpty()
            .filter { it.hasRide() }
            .flatMap { listOf(it.ride.from, it.ride.to) }
            .mapTo(mutableSetOf()) { it.quay.stationId }
    return (journey?.viaList ?: asked)
        .withIndex()
        .filter { (_, via) -> via.place.hasPos() && via.place.id !in stops }
        .associate { (i, via) ->
            val kind = if (via.place.id.startsWith("st:")) PlaceKind.PLACE_KIND_STATION else PlaceKind.PLACE_KIND_COORD
            "${TripPin.VIA}$i" to
                Place.newBuilder()
                    .setId(via.place.id)
                    .setName(via.place.name)
                    .setKind(kind)
                    .setPos(via.place.pos)
                    .build()
        }
}

/** Retain original records for actions. Only the map engine knows where a glyph or its label landed. */
internal class TransitLayer(
    context: Context,
    private val scope: CoroutineScope,
    private val update: (channel: String, json: String) -> Unit,
    private val pick: (channel: String, x: Float, y: Float) -> String?,
) {
    private val assets = context.applicationContext.assets
    private var loading = false
    private var last: MapFrame? = null
    private var directory: String? = null
    private var controls: String? = null
    private var covered = emptyList<Coord>()
    private val targets = mutableMapOf<String, Place>()
    private var vias = emptyMap<String, Place>()
    private var drag: String? = null
    private var down = PointF()
    private var moving = false

    private fun send(key: String, value: Any?) =
        update("transit.$key", JSONObject().put(key, value ?: JSONObject.NULL).toString())

    fun stops(frame: MapFrame, hidden: Set<String>) {
        val board = frame.platform
        val message =
            JSONObject()
                .put("open", board?.stationId?.let { uicOf(it) ?: it })
                .put("platform", board?.ref)
                .put("hidden", JSONArray(hidden))
                // (behind a menu, an explorer or while a point is chosen)
                .put("still", frame.onBaseStop == null)
        if (message.toString() == directory) return
        directory = message.toString()
        send("stops", message)
    }

    /** Squares of the ground, [side] metres long, with signs of the app's own: the map writes no names there. */
    fun cover(at: List<Coord>, side: Double) {
        if (at === covered || (at.isEmpty() && covered.isEmpty())) return
        covered = at
        send("cover", JSONObject().put("at", JSONArray(at.map { it.at() })).put("side", side))
    }

    /** The sheet, the controls and the credits move while the camera stands still. Sizes of the view are in pixels. */
    fun avoid(frame: MapFrame, width: Int, height: Int, dp: Float, rtl: Boolean) {
        if (width <= 0 || height <= 0) return
        val boxes = JSONArray()
        if (frame.showAttribution) {
            val wide = if (frame.creditSize.width > 0) frame.creditSize.width / dp else CREDITS_WIDTH
            val high =
                if (frame.creditSize.height > 0) frame.creditSize.height / dp
                else if (frame.hiking) CREDITS_HEIGHT_2 else CREDITS_HEIGHT
            val left = if (rtl) width / dp - CREDITS_START - wide else CREDITS_START
            val bottom = height / dp - frame.bottomInset.value
            boxes.put(JSONArray(listOf(left, bottom - high, left + wide, bottom)))
        }
        val message =
            JSONObject()
                .put("edges", JSONArray(listOf(0, frame.topInset.value, 0, frame.bottomInset.value)))
                .put("boxes", boxes)
        if (message.toString() == controls) return
        controls = message.toString()
        send("avoid", message)
    }

    fun bind(frame: MapFrame, hidden: Set<String>) {
        if (!loading) {
            loading = true
            scope.launch {
                val pack =
                    withContext(Dispatchers.IO) {
                        try {
                            openPublic({ assets.open(it) }, { assets.list(it) }, ::platformPack)?.use {
                                Base64.getEncoder().encodeToString(it.readBytes())
                            }
                        } catch (_: IOException) {
                            null
                        }
                    }
                if (pack != null) send("pack", pack) else loading = false
            }
        }
        val old = last
        last = frame
        stops(frame, hidden)
        if (old?.reducedMotion != frame.reducedMotion) send("reduced", frame.reducedMotion)
        val words = frame.route.labels
        if (old?.route?.labels != words)
            send(
                "words",
                JSONObject()
                    .put("platform", words.platform)
                    .put("bay", words.bay)
                    .put("pier", words.pier)
                    .put("stairs", words.stairs)
                    .put("escalator", words.escalator)
                    .put("lift", words.lift)
                    .put("ramp", words.ramp)
                    .put("up", "{way}, " + words.up.replace("{1}", "{level}"))
                    .put("down", "{way}, " + words.down.replace("{1}", "{level}")),
            )
        if (old?.userLocation != frame.userLocation) send("location", frame.userLocation?.at())
        if (old?.route?.activeLeg != frame.route.activeLeg || old?.follow != frame.follow) {
            val follow = frame.follow?.takeIf { it.journey == frame.route.journey }
            send(
                "progress",
                JSONObject()
                    .put("focus", frame.route.activeLeg)
                    .put("step", follow?.legIndex)
                    .put("fraction", follow?.legProgress),
            )
        }
        if (
            old?.origin != frame.origin ||
                old?.destination != frame.destination ||
                old?.hikePins != frame.hikePins ||
                old?.route?.journey !== frame.route.journey ||
                old?.vias != frame.vias ||
                (old?.follow == null) != (frame.follow == null) ||
                old?.route?.labels != words ||
                (old?.onPinMove == null) != (frame.onPinMove == null)
        ) {
            val ends = JSONArray()
            fun add(id: String, point: Coord?, spoken: String = "", move: Boolean = false) {
                if (point != null)
                    ends.put(
                        JSONObject().put("id", id).put("at", point.at()).put("spoken", spoken).put("movable", move),
                    )
            }
            fun said(role: String, place: Place?) =
                listOf(role, place?.let { pinName(it, frame.language) }.orEmpty())
                    .filter { it.isNotBlank() }
                    .joinToString(": ")
            add("start", frame.origin?.pos, said(words.start, frame.origin), frame.onPinMove != null)
            add("end", frame.destination?.pos, said(words.destination, frame.destination), frame.onPinMove != null)
            vias = viaPins(frame.route.journey, frame.vias)
            // (on the way nothing says which of them are behind already: a new plan would lead back there)
            val movesVias = frame.onPinMove != null && frame.follow == null
            vias.forEach { (id, place) -> add(id, place.pos, pinName(place, frame.language), movesVias) }
            add("trailStart", frame.hikePins?.start?.pos, said(words.start, frame.hikePins?.start))
            add("trailEnd", frame.hikePins?.end?.pos, said(words.destination, frame.hikePins?.end))
            add("cursor", frame.hikePins?.cursor)
            send("endpoints", ends)
        }
        if (
            old?.places === frame.places &&
                old.communityPins === frame.communityPins &&
                old.selectedPlace == frame.selectedPlace &&
                old.language == frame.language &&
                old.searchPins == frame.searchPins
        )
            return
        val search = JSONArray()
        val places = JSONArray()
        val events = JSONArray()
        targets.clear()
        fun append(place: Place, result: Boolean) {
            val id = place.id.ifEmpty { "${place.name}:${place.pos.lonE7}:${place.pos.latE7}" }
            if (targets.putIfAbsent(id, place) != null) return
            val out =
                when {
                    result -> search
                    place.id.startsWith("ev:") -> events
                    else -> places
                }
            val pin =
                JSONObject()
                    .put("id", id)
                    .put("at", place.pos.at())
                    .put("name", pinName(place, frame.language))
                    .put("glyph", place.icon)
                    .put(
                        "selected",
                        place == frame.selectedPlace || (place.id.isNotEmpty() && place.id == frame.selectedPlace?.id),
                    )
            if (out === events) pin.put("count", eventCount(place))
            else pin.put("kinds", JSONArray(placeKinds(place, frame.language)))
            out.put(pin)
        }
        frame.places.forEach { append(it, true) }
        frame.communityPins.forEach { append(it, false) }
        frame.selectedPlace?.let { append(it, true) }
        send("search", search)
        send("places", places)
        send("events", events)
    }

    /** All the last frame shows, for TalkBack. */
    fun shown(): String? = pick("transit", -1f, -1f)

    /** Whether [open] would do something. */
    fun opens(hit: JSONObject, frame: MapFrame): Boolean {
        val id = hit.optString("id")
        return when (hit.optString("kind")) {
            "call" -> true
            "stop" -> hit.has("edge") && !hit.isNull("edge") || frame.onBaseStop != null
            "endpoint" -> endpoint(id, frame) != null
            "search",
            "place",
            "event" -> id in targets
            else -> false
        }
    }

    /** TalkBack taps on one of [shown]. */
    fun open(hit: JSONObject, frame: MapFrame): Boolean =
        opens(hit, frame) && select(hit.put("station", hit.optString("kind") == "stop" && hit.isNull("edge")), frame)

    private fun endpoint(id: String, frame: MapFrame): Place? =
        when (id) {
            "start" -> frame.origin
            "end" -> frame.destination
            else -> vias[id]
        }

    private fun hit(point: PointF) = pick("transit", point.x, point.y)?.let(::JSONObject)

    /**
     * What a tap means. A place that was looked for comes first, then what the finger is right on: a vehicle, then a
     * mark. Next to them a vehicle still comes before a whole station's mark, which only means the board.
     */
    fun tap(
        at: PointF,
        frame: MapFrame,
        vehicle: (exact: Boolean) -> Boolean,
        sign: () -> Boolean,
        zoom: () -> Unit,
    ): Boolean {
        val hit = hit(at)
        if (hit?.optString("kind") != "search" && vehicle(true)) return true
        val isStation = hit?.optBoolean("station") == true
        if (isStation && (sign() || vehicle(false))) return true
        if (hit != null) {
            if (hit.optString("kind") == "zoom") {
                zoom()
                return true
            }
            if (select(hit, frame)) return true
        }
        return !isStation && (sign() || vehicle(false))
    }

    private fun select(hit: JSONObject, frame: MapFrame): Boolean {
        val id = hit.getString("id")
        val at = hit.getJSONArray("at")
        val point = coord(at.getDouble(1), at.getDouble(0))
        when (hit.getString("kind")) {
            "call",
            "stop" -> {
                if (hit.optBoolean("station")) {
                    // (a tap beside an open card only closes it)
                    if (frame.popup.point != null) return false
                    (frame.onBaseStop ?: return false).invoke(id, point)
                } else {
                    val station = if (hit.getString("kind") == "call") id else stationIdOf(id) ?: return false
                    frame.onPlatform(
                        Place.newBuilder()
                            .setId(station)
                            .setName(hit.getString("name"))
                            .setKind(PlaceKind.PLACE_KIND_STATION)
                            .setPos(point)
                            .build(),
                        hit.getString("platform"),
                    )
                }
            }
            "endpoint" -> frame.onPlace(endpoint(id, frame) ?: return false)
            else -> frame.onPlace(targets[id]?.takeIf { it.pos == point } ?: return false)
        }
        return true
    }

    /**
     * True while a finger holds a pin: the map gets none of it. [handOn] gets the finger back as if it only touched
     * down now, once a second one makes a pinch of it.
     */
    fun touch(
        frame: MapFrame,
        event: MotionEvent,
        slop: Int,
        handOn: (MotionEvent) -> Unit,
        unproject: (Float, Float) -> Coord?,
    ): Boolean {
        val p = PointF(event.x, event.y)
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            val marker = hit(p) ?: return false
            if (marker.optBoolean("movable")) {
                down = p
                drag = marker.getString("id")
                moving = false
            }
        }
        val id = drag ?: return false
        val at = unproject(p.x, p.y)
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                if (!moving && hypot(p.x - down.x, p.y - down.y) > slop) {
                    frame.onGesture()
                    moving = true
                }
                if (moving && at != null) send("drag", JSONObject().put("id", id).put("at", at.at()))
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                drag = null
                send("drag", null)
                val first = MotionEvent.obtain(event.eventTime, event.eventTime, MotionEvent.ACTION_DOWN, p.x, p.y, 0)
                try {
                    handOn(first)
                } finally {
                    first.recycle()
                }
                return false
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_CANCEL -> {
                drag = null
                send("drag", null)
                if (event.actionMasked == MotionEvent.ACTION_UP) {
                    if (moving && at != null) TripPin.of(id)?.let { frame.onPinMove?.invoke(it, at) }
                    else if (!moving) endpoint(id, frame)?.let(frame.onPlace)
                }
            }
        }
        return true
    }

    private companion object {
        /** The credits before they are measured, in dp. */
        const val CREDITS_START = 10f
        const val CREDITS_WIDTH = 216f
        const val CREDITS_HEIGHT = 40f
        const val CREDITS_HEIGHT_2 = 44f
    }
}

/** The planner's own records, which the engine reads itself. The native camera still needs bounds. */
internal fun routeShapes(input: RouteInput): Shapes {
    val bounds = Bounds()
    val raised = mutableListOf<StationWalk>()
    val route = JSONObject()
    fun record(name: String, message: MessageLite?) {
        if (message != null) route.put(name, Base64.getEncoder().encodeToString(message.toByteArray()))
    }
    fun ride(encoded: String, geometry: String, calls: List<StopCall>) {
        val stops = calls.filter { !it.skipped }.map { it.quay.pos }
        val way =
            sequenceOf(encoded, geometry).map { decodePath(it) }.firstOrNull { it.size >= 2 && it.all(Coord::usable) }
        (way.orEmpty() + stops).forEach(bounds::add)
    }
    fun ride(leg: RideLeg) = ride(leg.path, leg.geometry, listOf(leg.from) + leg.intermediateList + leg.to)
    val trip = input.trip
    if (trip != null) {
        record("trip", trip)
        ride(trip.path, trip.geometry, trip.callsList)
    } else if (input.journey != null) {
        record("journey", input.journey)
        record("friend", input.friend)
        input.friend?.legsList?.filter { it.hasRide() }?.forEach { ride(it.ride) }
        val floors = JSONArray()
        input.journey.legsList.forEachIndexed { i, leg ->
            if (leg.hasRide()) ride(leg.ride)
            if (!leg.hasWalk()) return@forEachIndexed
            val walk = leg.walk
            val decoded = decodePath(walk.geometry).takeIf { it.size > 1 && it.all(Coord::usable) }
            (decoded ?: listOf(walk.from.pos, walk.to.pos)).forEach(bounds::add)
            if (input.profiles.isEmpty() || walk.approximate || decoded == null) return@forEachIndexed
            val walks = stationWalks(walk, decoded, 0, decoded.lastIndex, input.profiles, 1.0)
            raised.addAll(walks)
            if (walks.isNotEmpty())
                floors.put(
                    JSONArray().put(i).put(JSONArray(walks.map { JSONArray().put(it.begin).put(it.end) })),
                )
        }
        route.put("raised", floors)
    }
    return Shapes(JSONObject().put("route", route).toString(), bounds, raised)
}
