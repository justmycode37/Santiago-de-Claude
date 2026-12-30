package app.omniroute.santiago.sharing

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.SITE
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.coordinatePlace
import java.net.URLEncoder
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.ReverseRequest
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kante.v1.WalkKind
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import org.json.JSONArray
import org.json.JSONObject

private const val SBB_OFFER_URL = "https://www.sbb.ch/en/offer?"

private val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")
private val SWISS_DATE: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_TICKET_TIME: DateTimeFormatter =
    DateTimeFormatter.ofPattern("HH_mm", Locale.ROOT).withZone(SWISS_ZONE)

private val DISTANCE_SEGMENT_RE = Regex("^\\d+(?:[.,'’]\\d+)*[\\s\\u00A0\\u202F]?k?m$")
private val STOP_RESERVED_RE = Regex("[_~]")
private val CONTROL_CHARS_RE = Regex("[\\u0000-\\u001F\\u007F]+")

/** A trip to show again, that somebody sent or kept (docs/shared-trips.md). */
internal data class SharedTrip(
    val from: Place,
    val to: Place,
    /** When to look from, or with [arriveBy] when to be there. */
    val at: Int,
    /** Each ride as [rideName] says it, joined by spaces; "" on foot. Null: an older link does not say which. */
    val rides: String?,
    val vias: List<Via> = emptyList(),
    val arriveBy: Boolean = false,
    /** What a saved journey's card says of it, on the website too. */
    val description: String? = null,
)

/**
 * What a ride is called wherever it is kept or sent: a new timetable does not change it, as it does a trip's number.
 */
internal fun RideLeg.rideName(): String {
    val dep = Integer.toUnsignedString(from.aimedDep)
    val called = line.name.ifEmpty { line.category }.filterNot { it.isWhitespace() || it == '|' }
    return "${from.quay.stationId}|$dep|${to.quay.stationId}|$called"
}

/** Not one on board that ends at its next stop: it starts there, and is no ride to look for. */
internal fun ridesOf(journey: Journey): String =
    journey.legsList
        .filter { it.hasRide() && !(it.ride.onboard && it.ride.from.quay.stationId == it.ride.to.quay.stationId) }
        .joinToString(" ") { it.ride.rideName() }

internal fun viaOf(place: Place, stayS: Int): Via =
    Via.newBuilder().setPlace(place.asRef().toBuilder().setName(place.name)).setStayS(stayS).build()

/** [journey] as it is shown, between the places it was asked for. */
internal fun buildShare(
    from: Place,
    to: Place,
    journey: Journey,
    arriveBy: Boolean = false,
    vias: List<Via> = emptyList(),
): SharedTrip =
    SharedTrip(
        journey.boardedAt() ?: from.orOf(journey.legsList.firstOrNull(), start = true),
        to.orOf(journey.legsList.lastOrNull(), start = false),
        if (arriveBy) journey.arr else journey.dep,
        ridesOf(journey),
        vias,
        arriveBy,
    )

/** Planned from on board: the stop passed last. */
private fun Journey.boardedAt(): Place? =
    legsList.firstOrNull()?.takeIf { it.hasRide() && it.ride.onboard }?.let { stop(it.ride.from) }

/** This place on one line; what it does not say (as on board) is said by [leg], the journey's first or last. */
private fun Place.orOf(leg: Leg?, start: Boolean): Place {
    val out = toBuilder()
    val walk = leg?.walk?.let { if (start) it.from else it.to }
    val quay = leg?.ride?.let { if (start) it.from else it.to }?.quay
    val called = sequenceOf(name, walk?.name, quay?.stationName).firstOrNull { !it.isNullOrBlank() }
    out.name = (called ?: "Dropped pin").replace(CONTROL_CHARS_RE, " ")
    if (!hasPos()) {
        if (walk?.hasPos() == true) out.pos = walk.pos else if (quay?.hasPos() == true) out.pos = quay.pos
    }
    return out.build()
}

private fun Place.isSenders() = name == "Your location" || name == "Map centre"

private fun stop(call: StopCall, walkTo: Coord? = null): Place? {
    val quay = call.quay
    val pos = if (quay.hasPos()) quay.pos else walkTo ?: return null
    if (quay.stationName.isBlank()) return null
    return Place.newBuilder().setId(quay.stationId).setName(quay.stationName).setPos(pos).kindOfId().build()
}

private fun Place.Builder.kindOfId(): Place.Builder = apply {
    when (id.substringBefore(':', "")) {
        "st" -> kind = PlaceKind.PLACE_KIND_STATION
        "addr" -> kind = PlaceKind.PLACE_KIND_ADDRESS
        "poi" -> kind = PlaceKind.PLACE_KIND_POI
    }
}

private fun StopCall.isBehind(via: Via, walks: List<Leg>) =
    (via.place.hasId() && via.place.id == quay.stationId) ||
        walks.any { it.walk.kind == WalkKind.WALK_KIND_TO_VIA || it.walk.kind == WalkKind.WALK_KIND_FROM_VIA }

/** The saved copy can start at a different time from the route the user shares or follows. */
internal data class JourneyBookmark(val trip: SharedTrip, val dep: Int, val arr: Int)

/**
 * Keep a connection from the first boarding station when the start was a live fix or the map centre. Storing that fix
 * under "Your location" would both persist a private coordinate and mislead the user when opening the journey
 * elsewhere. An explicit user-chosen start is preserved.
 */
internal fun bookmarkFor(trip: SharedTrip, journey: Journey): JourneyBookmark? {
    if (trip.rides.isNullOrBlank()) return null
    val first = journey.legsList.indexOfFirst { it.hasRide() }
    val call = journey.legsList.getOrNull(first)?.ride?.from
    val walk = journey.legsList.getOrNull(first - 1)?.walk?.to?.takeIf { it.hasPos() }
    val board = call?.let {
        val access = journey.legsList.take(first)
        if (trip.vias.any { via -> it.isBehind(via, access) }) null else stop(it, walk?.pos)
    }
    val draft =
        JSONObject()
            .put("startTitle", trip.from.name)
            .put("at", trip.at)
            .put("arriveBy", trip.arriveBy)
            .put("dep", journey.dep)
            .put("arr", journey.shownArr)
    if (board != null && call?.departure != null) {
        draft.put(
            "board",
            JSONObject()
                .put("title", board.name)
                .put("lat", board.pos.lat)
                .put("lon", board.pos.lon)
                .put("dep", call.departure)
                .put("planned", if (call.hasAimedDep()) call.aimedDep else null),
        )
    }
    val saved = Rules.ask(RuleName.SAVED_TRIPS, JSONObject().put("draft", draft)) as? JSONObject ?: return null
    val dep = saved.getInt("dep")
    val arr = saved.getInt("arr")
    return JourneyBookmark(
        trip.copy(
            from = if (saved.getBoolean("station")) requireNotNull(board) else trip.from,
            at = saved.getInt("at"),
            description = describe(journey, dep, arr),
        ),
        dep,
        arr,
    )
}

/** What is sent: [link] is null where it cannot be said in one, or this phone has no rules for it (32 bits). */
internal data class SentTrip(val description: String, val link: String?)

/**
 * [trip] for whoever opens it: not from where the sender is but from the stop where one boards, or from the place one
 * goes by on the walk there or at that stop: the rides are the same. Likewise at the end. No server is asked.
 */
internal fun sentTrip(trip: SharedTrip, journey: Journey): SentTrip {
    val legs = journey.legsList
    val vias = trip.vias.toMutableList()
    val first = legs.firstOrNull { it.hasRide() }?.ride?.from?.takeIf { trip.from.isSenders() }
    val last = legs.lastOrNull { it.hasRide() }?.ride?.to?.takeIf { trip.to.isSenders() }
    val early = vias.firstOrNull()?.takeIf { first?.isBehind(it, legs.takeWhile { leg -> leg.hasWalk() }) == true }
    if (early != null) vias.removeAt(0)
    val late = vias.lastOrNull()?.takeIf { last?.isBehind(it, legs.takeLastWhile { leg -> leg.hasWalk() }) == true }
    if (late != null) vias.removeAt(vias.lastIndex)
    val sent =
        trip.copy(
            from = early?.asPlace() ?: first?.station() ?: trip.from,
            to = late?.asPlace() ?: last?.station() ?: trip.to,
            at = journey.dep,
            vias = vias,
        )
    val arr = if (last == null) journey.shownArr else if (last.hasArr()) last.arr else last.aimedArr
    return SentTrip(describe(journey, first?.departure ?: journey.dep, arr), sent.link())
}

private fun Via.asPlace(): Place = Place.newBuilder().setId(place.id).setPos(place.pos).build()

private fun StopCall.station(): Place = Place.newBuilder().setId(quay.stationId).setPos(quay.pos).build()

/** Only the public stations go to the preview server when a link is opened. */
private fun SharedTrip.link(): String? {
    fun end(id: String, pos: Coord) =
        if (id.startsWith("st:")) JSONObject().put("id", id) else JSONObject().put("lat", pos.lat).put("lon", pos.lon)
    val trip =
        JSONObject()
            .put("from", end(from.id, from.pos))
            .put("to", end(to.id, to.pos))
            .put("via", JSONArray(vias.map { end(it.place.id, it.place.pos).put("stay", it.stayS) }))
            .put("rides", rides)
            .put("at", Integer.toUnsignedLong(at))
    val path =
        Rules.ask(RuleName.SHARE, JSONObject().put("send", JSONObject().put("trip", trip))) as? String ?: return null
    return (if (path.startsWith("/")) BuildConfig.SHARE_SERVER else SITE) + path
}

/** What a link says, by what comes after its "#"; null: it is none of ours, or not whole any more. */
internal fun readShareLink(fragment: String, nowS: Int): JSONObject? =
    Rules.ask(RuleName.SHARE, JSONObject().put("read", JSONObject().put("link", fragment).put("now", nowS)))
        as? JSONObject

/** A link needs its stations resolved. Coordinates already specify a place, even without a local label. */
internal suspend fun KanteClient.sharedTrip(said: JSONObject): SharedTrip? = coroutineScope {
    val vias = said.optJSONArray("via") ?: JSONArray()
    val stays = List(vias.length()) { vias.getJSONObject(it) }
    val ends = listOf(said.getJSONObject("from"), said.getJSONObject("to")) + stays
    val places = ends.map { async { placeOf(it) } }.awaitAll().map { it ?: return@coroutineScope null }
    SharedTrip(
        places[0],
        places[1],
        said.getLong("at").toInt(),
        if (said.isNull("rides")) null else said.getString("rides"),
        stays.mapIndexed { i, via -> viaOf(places[i + 2], via.getInt("stay")) },
        said.optBoolean("arrive_by"),
    )
}

private suspend fun KanteClient.placeOf(end: JSONObject): Place? {
    val id = end.optString("id")
    val pos = if (end.has("lat")) coord(end.getDouble("lat"), end.getDouble("lon")) else null
    // (a link of before December 2026 has the names)
    if (pos != null && end.has("title")) {
        val said = coordinatePlace(pos, end.getString("title"))
        // (the sender's, not the one's who opens it)
        val named = if (said.isSenders()) said.toBuilder().setName("Dropped pin").build() else said
        return if (id.isEmpty()) named else named.toBuilder().setId(id).setIcon("station").kindOfId().build()
    }
    val asked = ReverseRequest.newBuilder()
    if (pos != null) asked.pos = pos else asked.station = id
    val found =
        try {
            reverse(asked.build())
        } catch (e: KanteException) {
            if (pos != null) return coordinatePlace(pos, "Dropped pin")
            if (e.refused) return null
            throw e
        }
    if (pos == null) return found
    // (without a distance it stands for "nothing is known there")
    val name = found.name.takeIf { found.hasDistM() && it.isNotBlank() }
    return coordinatePlace(pos, name ?: "Dropped pin", found.detail)
}

/** As the website keeps it too (`j` of `saved-journeys-v1`). */
internal fun SharedTrip.json(): JSONObject {
    fun end(name: String, detail: String, id: String, pos: Coord) =
        JSONObject()
            .put("title", name)
            .put("subtitle", withoutDistance(detail))
            .put("lngLat", JSONArray().put(pos.lon).put(pos.lat))
            .put("kanteId", id.ifEmpty { null })
    val via =
        vias.foldRight(null as JSONObject?) { it, next ->
            end(it.place.name, "", it.place.id, it.place.pos).put("stayS", it.stayS).put("next", next)
        }
    return JSONObject()
        .put("from", end(from.name, from.detail, from.id, from.pos))
        .put("to", end(to.name, to.detail, to.id, to.pos))
        .put("mode", if (arriveBy) "arr" else "dep")
        .put("at", Integer.toUnsignedLong(at))
        .put("rides", rides)
        .put("via", via)
        .put("description", description)
}

/** A standalone JSON record from a departure reminder is external input. */
internal fun readTrip(json: JSONObject): SharedTrip? =
    (Rules.ask(RuleName.SAVED_TRIPS, JSONObject().put("decode", json)) as? JSONObject)?.let(::decodeSavedTrip)

internal fun decodeSavedTrip(json: JSONObject): SharedTrip {
    val vias = generateSequence(json.optJSONObject("via")) { it.optJSONObject("next") }
    return SharedTrip(
        readEnd(json.getJSONObject("from")),
        readEnd(json.getJSONObject("to")),
        json.getLong("at").toInt(),
        json.getString("rides"),
        vias.map { viaOf(readEnd(it), it.getInt("stayS")) }.toList(),
        json.getString("mode") == "arr",
        json.optString("description").ifEmpty { null },
    )
}

private fun readEnd(json: JSONObject): Place {
    val at = json.getJSONArray("lngLat")
    val place =
        Place.newBuilder()
            .setName(json.getString("title"))
            .setPos(coord(at.getDouble(1), at.getDouble(0)))
            .setId(json.optString("kanteId"))
            .kindOfId()
    withoutDistance(json.optString("subtitle"))?.let(place::setDetail)
    return place.build()
}

/** Strips sender-relative distance segments (`"Train · 158.8 km"` -> `"Train"`), returning `null` if empty. */
private fun withoutDistance(subtitle: String): String? =
    subtitle.split(" · ").filterNot { DISTANCE_SEGMENT_RE.matches(it.trim()) }.joinToString(" · ").ifEmpty { null }

private fun describe(journey: Journey, dep: Int, arr: Int): String {
    val rides = mutableListOf<MutableList<RideLeg>>()
    for (leg in journey.legsList) {
        if (!leg.hasRide()) continue
        if (leg.ride.stayOnBoard && rides.isNotEmpty()) rides.last() += leg.ride else rides += mutableListOf(leg.ride)
    }
    val lines = rides.joinToString(" → ") { lineLabel(it.first().line) }.ifEmpty { "On foot" }
    val each = rides.map {
        val (from, to) = it.first().from to it.last().to
        "${swissTime(from.departure)} ${from.quay.stationName} → " +
            "${swissTime(if (to.hasArr()) to.arr else to.aimedArr)} ${to.quay.stationName} · " +
            lineLabel(it.first().line)
    }
    return (listOf("${swissTime(dep)} – ${swissTime(arr)} · $lines") + each).joinToString("\n")
}

/**
 * Builds the SBB offer URL (`https://www.sbb.ch/en/offer?...`) for [journey], matching `sbbTicketUrl()` in
 * `apps/web/src/app/journey-actions.ts`. Uses the timetabled first departure in `Europe/Zurich` and 7-digit Swiss stop
 * IDs. Returns `""` when [journey] has no rides, lacks a departure timestamp, or involves stops without 7-digit SBB
 * IDs.
 */
fun ticketUrl(from: Place, to: Place, journey: Journey): String {
    val rides = journey.legsList.filter { it.hasRide() }.map { it.ride }
    if (rides.isEmpty()) return ""

    val firstCall = rides.first().from
    val lastCall = rides.last().to

    val depSec: Long =
        when {
            firstCall.hasAimedDep() -> Integer.toUnsignedLong(firstCall.aimedDep)
            firstCall.hasDep() -> Integer.toUnsignedLong(firstCall.dep)
            else -> return ""
        }

    val firstHasOwnStation =
        firstCall.hasQuay() && (firstCall.quay.stationId.isNotEmpty() || firstCall.quay.sloid.isNotEmpty())
    val lastHasOwnStation =
        lastCall.hasQuay() && (lastCall.quay.stationId.isNotEmpty() || lastCall.quay.sloid.isNotEmpty())

    val fromStopId =
        sbbStopIdOf(firstCall)
            ?: if (!firstHasOwnStation && !journey.getLegs(0).hasWalk()) sbbStopIdFromRaw(from.id) else null
    val toStopId =
        sbbStopIdOf(lastCall)
            ?: if (!lastHasOwnStation && !journey.getLegs(journey.legsCount - 1).hasWalk()) sbbStopIdFromRaw(to.id)
            else null

    if (fromStopId == null || toStopId == null) return ""

    val fromName =
        stopCallName(firstCall).ifEmpty {
            if (!firstHasOwnStation && !journey.getLegs(0).hasWalk()) from.name else ""
        }
    val toName =
        stopCallName(lastCall).ifEmpty {
            if (!lastHasOwnStation && !journey.getLegs(journey.legsCount - 1).hasWalk()) to.name else ""
        }

    val stopsParam = "${formatSbbStop(fromName, fromStopId)}~${formatSbbStop(toName, toStopId)}"
    val depInstant = Instant.ofEpochSecond(depSec)
    val dayParam = SWISS_DATE.format(depInstant)
    val timeParam = SWISS_TICKET_TIME.format(depInstant)

    return buildString(128) {
        append(SBB_OFFER_URL)
        append("stops=").append(formEncoded(stopsParam))
        append("&day=").append(formEncoded(dayParam))
        append("&time=").append(formEncoded(timeParam))
        append("&moment=dep")
        append("&trip=0_0")
    }
}

private fun stopCallName(call: StopCall): String = if (call.hasQuay()) call.quay.stationName else ""

private fun sbbStopIdOf(call: StopCall): String? {
    if (!call.hasQuay()) return null
    val quay = call.quay
    return StationIdentity.uic(quay.stationId, quay.sloid, quay.id)
}

private fun sbbStopIdFromRaw(rawId: String): String? = StationIdentity.uic(rawId)

private fun formatSbbStop(name: String, stopId: String): String = "${name.replace(STOP_RESERVED_RE, " ")}_I$stopId"

private fun formEncoded(value: String): String = URLEncoder.encode(value, "UTF-8")
