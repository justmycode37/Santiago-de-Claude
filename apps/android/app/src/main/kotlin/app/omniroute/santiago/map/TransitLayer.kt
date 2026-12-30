package app.omniroute.santiago.map

import android.content.Context
import android.graphics.PointF
import android.util.Base64
import android.view.MotionEvent
import app.omniroute.santiago.journeys.lineColors
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.kante.stationIdOf
import app.omniroute.santiago.kante.uicOf
import app.omniroute.santiago.openPublic
import app.omniroute.santiago.places.localizedPlaceTitle
import java.io.IOException
import kante.v1.Coord
import kante.v1.CoverKind
import kante.v1.Line
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.QuayNoun
import kante.v1.StopCall
import kotlin.math.hypot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private fun Coord.at() = JSONArray().put(lon).put(lat)

private fun MapEngineView.send(key: String, value: Any?) =
    update("transit.$key", JSONObject().put(key, value ?: JSONObject.NULL).toString())

/** Retain original records for actions. Only the map engine knows where a glyph or its label landed. */
internal class TransitLayer(context: Context, private val scope: CoroutineScope) {
    private val assets = context.applicationContext.assets
    private var loading = false
    private var last: MapFrame? = null
    private var directory: Pair<PlatformSelection?, Set<String>>? = null
    private val targets = mutableMapOf<String, Place>()
    private var drag: String? = null
    private var down = PointF()
    private var moving = false
    private var pressed = false

    fun stops(engine: MapEngineView, frame: MapFrame, hidden: Set<String>) {
        val key = frame.platform to hidden
        if (key == directory) return
        directory = key
        val board = frame.platform
        engine.send(
            "stops",
            JSONObject()
                .put("open", board?.stationId?.let { uicOf(it) ?: it })
                .put("platform", board?.ref)
                .put("hidden", JSONArray(hidden)),
        )
    }

    fun bind(engine: MapEngineView, frame: MapFrame, hidden: Set<String>) {
        if (!loading) {
            loading = true
            scope.launch {
                val pack =
                    withContext(Dispatchers.IO) {
                        try {
                            openPublic({ assets.open(it) }, { assets.list(it) }, ::platformPack)?.use {
                                Base64.encodeToString(it.readBytes(), Base64.NO_WRAP)
                            }
                        } catch (_: IOException) {
                            null
                        }
                    }
                if (pack != null) engine.send("pack", pack) else loading = false
            }
        }
        val old = last
        last = frame
        stops(engine, frame, hidden)
        if (old?.reducedMotion != frame.reducedMotion) engine.send("reduced", frame.reducedMotion)
        if (old?.userLocation != frame.userLocation) engine.send("location", frame.userLocation?.at())
        if (old?.route?.activeLeg != frame.route.activeLeg || old?.follow != frame.follow) {
            val follow = frame.follow?.takeIf { it.journey == frame.route.journey }
            engine.send(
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
                (old?.onPinMove == null) != (frame.onPinMove == null)
        ) {
            val ends = JSONArray()
            fun add(id: String, point: Coord?, move: Boolean = false) {
                if (point != null) ends.put(JSONObject().put("id", id).put("at", point.at()).put("movable", move))
            }
            add("start", frame.origin?.pos, frame.onPinMove != null)
            add("end", frame.destination?.pos, frame.onPinMove != null)
            add("trailStart", frame.hikePins?.start?.pos)
            add("trailEnd", frame.hikePins?.end?.pos)
            add("cursor", frame.hikePins?.cursor)
            engine.send("endpoints", ends)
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
            out.put(
                JSONObject()
                    .put("id", id)
                    .put("at", place.pos.at())
                    .put("name", localizedPlaceTitle(place, frame.language))
                    .put("glyph", place.icon)
                    .put(
                        "selected",
                        place == frame.selectedPlace || (place.id.isNotEmpty() && place.id == frame.selectedPlace?.id),
                    ),
            )
        }
        frame.places.forEach { append(it, true) }
        frame.communityPins.forEach { append(it, false) }
        frame.selectedPlace?.let { append(it, true) }
        engine.send("search", search)
        engine.send("places", places)
        engine.send("events", events)
    }

    fun hit(engine: MapEngineView, point: PointF) = engine.hit("transit", point.x, point.y)?.let(::JSONObject)

    fun select(hit: JSONObject, frame: MapFrame): Boolean {
        val id = hit.getString("id")
        val at = hit.getJSONArray("at")
        val point = coord(at.getDouble(1), at.getDouble(0))
        when (hit.getString("kind")) {
            "call",
            "stop" -> {
                if (hit.getString("kind") == "stop" && hit.isNull("edge") && frame.onBaseStop != null) {
                    frame.onBaseStop.invoke(id, point)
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
            "endpoint" ->
                frame.onPlace(
                    (if (id == "start") frame.origin else if (id == "end") frame.destination else null) ?: return false,
                )
            else -> frame.onPlace(targets[id]?.takeIf { it.pos == point } ?: return false)
        }
        return true
    }

    fun touch(
        engine: MapEngineView,
        frame: MapFrame,
        event: MotionEvent,
        slop: Int,
        unproject: (Float, Float) -> Coord?,
    ): Boolean {
        val p = PointF(event.x, event.y)
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            val marker = hit(engine, p) ?: return false
            if (marker.optBoolean("movable")) {
                down = p
                drag = marker.getString("id")
                moving = false
            } else if (marker.optString("kind") == "search") {
                pressed = true
                engine.send("press", marker.getString("id"))
            }
        } else if (pressed) {
            pressed = false
            engine.send("press", null)
        }
        val id = drag ?: return false
        val at = unproject(p.x, p.y)
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                if (!moving && hypot(p.x - down.x, p.y - down.y) > slop) {
                    frame.onGesture()
                    moving = true
                }
                if (moving && at != null) engine.send("drag", JSONObject().put("id", id).put("at", at.at()))
            }
            MotionEvent.ACTION_UP,
            MotionEvent.ACTION_CANCEL,
            MotionEvent.ACTION_POINTER_DOWN -> {
                drag = null
                engine.send("drag", null)
                if (event.actionMasked == MotionEvent.ACTION_UP) {
                    if (moving && at != null) frame.onPinMove?.invoke(id == "start", at)
                    else if (!moving) (if (id == "start") frame.origin else frame.destination)?.let(frame.onPlace)
                }
            }
        }
        return true
    }
}

/** Copy paths, calls and surveyed floor evidence on the geometry worker. The native camera still needs bounds. */
internal fun routeShapes(input: RouteInput): Shapes {
    val bounds = Bounds()
    val legs = JSONArray()
    val raised = mutableListOf<StationWalk>()
    fun path(points: List<Coord>) =
        JSONArray(
            points.map {
                bounds.add(it)
                it.at()
            },
        )
    fun ride(
        step: Int,
        service: Line,
        headsign: String,
        encoded: String,
        geometry: String,
        calls: List<StopCall>,
        friend: Boolean = false,
    ) {
        val stops = calls.filter { !it.skipped && it.quay.pos.usable() }
        val route =
            sequenceOf(encoded, geometry).map { decodePath(it) }.firstOrNull { it.size >= 2 && it.all(Coord::usable) }
        val data =
            JSONObject()
                .put("step", step)
                .put("kind", if (friend) "friend" else "ride")
                .put("path", path(route ?: stops.map { it.quay.pos }))
        legs.put(data)
        if (friend) return
        data.put("color", lineColors(service, headsign).bg.removePrefix("#").toInt(16))
        data.put(
            "calls",
            JSONArray(
                stops.map { call ->
                    val q = call.quay
                    val noun =
                        when (q.noun) {
                            QuayNoun.QUAY_NOUN_TRACK -> input.labels.platform
                            QuayNoun.QUAY_NOUN_EDGE,
                            QuayNoun.QUAY_NOUN_BAY -> input.labels.bay
                            QuayNoun.QUAY_NOUN_PIER -> input.labels.pier
                            else -> input.labels.stop
                        }
                    JSONObject()
                        .put("at", q.pos.at())
                        .put("id", q.stationId)
                        .put("name", q.stationName)
                        .put("platform", q.label)
                        .put("noun", noun)
                },
            ),
        )
        if (route != null && service.mode.onRails()) {
            val parts = input.tunnels?.ride(route).orEmpty()
            if (parts.any { it.underground })
                data.put(
                    "rail",
                    JSONArray(
                        parts.map {
                            JSONObject()
                                .put("path", path(it.points))
                                .put("under", it.underground)
                                .put("portal", it.portalAtEnd)
                        },
                    ),
                )
        }
    }
    val trip = input.trip
    if (trip != null) ride(0, trip.line, trip.headsign, trip.path, trip.geometry, trip.callsList)
    else if (input.journey != null) {
        input.friend
            ?.legsList
            ?.filter { it.hasRide() }
            ?.forEach {
                with(it.ride) { ride(0, line, headsign, path, geometry, listOf(from) + intermediateList + to, true) }
            }
        input.journey.legsList.forEachIndexed { i, leg ->
            if (leg.hasRide())
                with(leg.ride) {
                    ride(i, line, headsign, path, geometry, listOf(from) + intermediateList + to)
                }
            if (leg.hasWalk())
                with(leg.walk) {
                    val decoded = decodePath(geometry).takeIf { it.size > 1 && it.all(Coord::usable) }
                    val points = decoded ?: listOf(from.pos, to.pos)
                    val data =
                        JSONObject()
                            .put("step", i)
                            .put("kind", "walk")
                            .put("path", path(points))
                            .put("approx", approximate || decoded == null)
                            .put("levels", JSONArray(levelsList.map { if (it.hasLevel()) it.level else null }))
                            .put(
                                "covered",
                                JSONArray(
                                    coveredList.map {
                                        JSONArray()
                                            .put(it.from)
                                            .put(it.to)
                                            .put(it.kind == CoverKind.COVER_KIND_UNDERPASS)
                                    },
                                ),
                            )
                            .put(
                                "changes",
                                JSONArray(
                                    stepsList.mapNotNull {
                                        val at = points.getOrNull(it.from) ?: return@mapNotNull null
                                        if (!it.hasLevel() || !it.hasToLevel() || it.level == it.toLevel)
                                            return@mapNotNull null
                                        JSONObject()
                                            .put("at", at.at())
                                            .put("from", it.level)
                                            .put("to", it.toLevel)
                                            .put(
                                                "way",
                                                it.kind.name
                                                    .removePrefix("WALK_STEP_KIND_")
                                                    .substringBefore('_')
                                                    .lowercase(),
                                            )
                                    },
                                ),
                            )
                    if (hasApproxStart()) data.put("approxStart", approxStart)
                    if (hasApproxEnd()) data.put("approxEnd", approxEnd)
                    if (door.hasPos()) data.put("door", door.pos.at())
                    if (input.profiles.isNotEmpty() && !approximate && decoded != null) {
                        val walks = stationWalks(this, points, 0, points.lastIndex, input.profiles, 1.0)
                        raised.addAll(walks)
                        data.put("raised", JSONArray(walks.map { JSONArray().put(it.begin).put(it.end) }))
                    }
                    legs.put(data)
                }
        }
    }
    return Shapes(JSONObject().put("route", legs).toString(), bounds, raised)
}
