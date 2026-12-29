package app.omniroute.santiago.sharing

import app.omniroute.santiago.SITE
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.Rules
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
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.ReverseRequest
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Via
import kante.v1.WalkKind
import kotlin.math.roundToInt
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

private const val SBB_OFFER_URL = "https://www.sbb.ch/en/offer?"

private val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")
private val SWISS_DATE: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_TICKET_TIME: DateTimeFormatter =
    DateTimeFormatter.ofPattern("HH_mm", Locale.ROOT).withZone(SWISS_ZONE)

private val DISTANCE_SEGMENT_RE = Regex("^\\d+(?:[.,'’]\\d+)*[\\s\\u00A0\\u202F]?k?m$")
private val SWISS_STATION_SLOID_RE = Regex("^st:(?:Parent)?ch:1:sloid:(\\d{1,5})$")
private val SWISS_QUAY_SLOID_RE = Regex("^ch:1:sloid:(\\d{1,5})(?::.*)?$")
private val SBB_SEVEN_DIGIT_RE = Regex("^(?:st:)?0?(\\d{7})$")
private val STOP_RESERVED_RE = Regex("[_~]")
private val CONTROL_CHARS_RE = Regex("[\\u0000-\\u001F\\u007F]+")
private val RIDES_RE = Regex("(?:(?:^| )st:[^| ]+\\|\\d{1,10}\\|st:[^| ]+\\|[^| ]*)*")

private val RAILWAY_CATEGORIES =
    setOf(
        "IC",
        "ICE",
        "ICN",
        "IR",
        "IRE",
        "EC",
        "EN",
        "EXT",
        "NJ",
        "RE",
        "R",
        "RB",
        "S",
        "SN",
        "PE",
        "TGV",
        "RJ",
        "RJX",
        "GEX",
        "BEX",
        "VAE",
        "TER",
    )
private val TRAM_CATEGORIES = setOf("T", "TRAM", "M")
private val BOAT_CATEGORIES = setOf("BAT", "FAE", "BAV")
private val CABLE_CATEGORIES = setOf("FUN", "PB", "GB", "SL", "LB", "ASC")
private val UNPREFIXED_CATEGORIES = setOf("B", "T", "BUS", "TRAM")
private val RAIL_SPACED_CATEGORIES = setOf("R", "RE", "IR", "IC", "EC", "ICE")
private val LEADING_ZERO_RE = Regex("^0+(?=\\d)")
private val HAS_ALNUM_RE = Regex("[A-Za-z0-9]")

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
    /** The planned rides that came with its link ([sentRides]). */
    val timetable: JSONArray? = null,
)

/** A ride as the link with the timetable says it, for whoever has no way to look it up. */
internal data class SentRide(
    val line: String,
    val dep: Int,
    val from: String,
    val fromPlatform: String,
    val arr: Int,
    val to: String,
    val toPlatform: String,
)

internal fun sentRides(timetable: JSONArray?): List<SentRide> =
    List(timetable?.length() ?: 0) {
        val ride = requireNotNull(timetable).getJSONObject(it)
        val (from, to) = ride.getJSONObject("from") to ride.getJSONObject("to")
        SentRide(
            ride.getString("line"),
            ride.getLong("dep").toInt(),
            from.getString("name"),
            from.getString("platform"),
            ride.getLong("arr").toInt(),
            to.getString("name"),
            to.getString("platform"),
        )
    }

/**
 * What a ride is called wherever it is kept or sent: a new timetable does not change it, as it does a trip's number.
 */
internal fun RideLeg.rideName(): String {
    val dep = Integer.toUnsignedString(from.aimedDep)
    val called = line.name.ifEmpty { line.category }.filterNot { it.isWhitespace() || it == '|' }
    return "${from.quay.stationId}|$dep|${to.quay.stationId}|$called"
}

/** Not one on board that ends at its next stop: it starts there, and is no ride to look for. */
private fun Journey.ridesToFind(): List<RideLeg> =
    legsList
        .filter { it.hasRide() }
        .map { it.ride }
        .filterNot { it.onboard && it.from.quay.stationId == it.to.quay.stationId }

internal fun ridesOf(journey: Journey): String = journey.ridesToFind().joinToString(" ") { it.rideName() }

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

/** The saved copy can start at a different time from the route the user shares or follows. */
internal data class JourneyBookmark(val trip: SharedTrip, val dep: Int, val arr: Int)

/**
 * Keep a connection from the first boarding station when the start was a live fix or the map centre. Storing that fix
 * under "Your location" would both persist a private coordinate and mislead the user when opening the journey
 * elsewhere. An explicit user-chosen start is preserved.
 */
internal fun bookmarkFor(trip: SharedTrip, journey: Journey): JourneyBookmark? {
    if (trip.rides.isNullOrBlank()) return null
    fun said(dep: Int) = describe(journey, dep, journey.shownArr)
    if (!trip.from.isSenders()) {
        return JourneyBookmark(trip.copy(description = said(journey.dep)), journey.dep, journey.shownArr)
    }
    val index = journey.legsList.indexOfFirst { it.hasRide() }
    val call = journey.getLegs(index).ride.from
    val walk = journey.legsList.getOrNull(index - 1)?.walk?.to?.takeIf { it.hasPos() }
    val from = stop(call, walk?.pos) ?: return null
    val departure = call.departure ?: return null
    // Leave the engine a minute to board, even if the forecast is later.
    val planned = if (call.hasAimedDep()) call.aimedDep else departure
    return JourneyBookmark(
        trip.copy(from = from, at = if (trip.arriveBy) trip.at else planned - 60, description = said(departure)),
        departure,
        journey.shownArr,
    )
}

/** What is sent: [link] is null where it cannot be said in one, or this phone has no rules for it (32 bits). */
internal data class SentTrip(val description: String, val link: String?)

/**
 * [trip] for whoever opens it: not from where the sender is but from the stop where one boards, and likewise to the
 * stop where one gets off, unless a place one goes by is on that walk or is that stop. No server is asked.
 */
internal fun sentTrip(trip: SharedTrip, journey: Journey): SentTrip {
    fun StopCall.unlessVia(walks: List<Leg>) = takeIf {
        walks.none { it.walk.kind == WalkKind.WALK_KIND_TO_VIA || it.walk.kind == WalkKind.WALK_KIND_FROM_VIA } &&
            trip.vias.none { it.place.hasId() && it.place.id == quay.stationId }
    }
    val legs = journey.legsList
    val first = legs.firstOrNull { it.hasRide() }?.ride?.from?.takeIf { trip.from.isSenders() }
    val last = legs.lastOrNull { it.hasRide() }?.ride?.to?.takeIf { trip.to.isSenders() }
    val start = first?.unlessVia(legs.takeWhile { it.hasWalk() })
    val goal = last?.unlessVia(legs.takeLastWhile { it.hasWalk() })
    val sent = trip.copy(from = start?.station() ?: trip.from, to = goal?.station() ?: trip.to, at = journey.dep)
    val arr = if (goal == null) journey.shownArr else if (goal.hasArr()) goal.arr else goal.aimedArr
    return SentTrip(describe(journey, start?.departure ?: journey.dep, arr), sent.link(journey)?.let { "$SITE#$it" })
}

private fun StopCall.station(): Place =
    Place.newBuilder().setId(quay.stationId).setName(quay.stationName).setPos(quay.pos).build()

/**
 * What stands after the "#" of a link to this trip: with the timetable of [journey]'s rides in it, or without where
 * that cannot be said, as on foot.
 */
private fun SharedTrip.link(journey: Journey): String? {
    fun end(id: String, pos: Coord) =
        if (id.startsWith("st:")) JSONObject().put("id", id) else JSONObject().put("lat", pos.lat).put("lon", pos.lon)
    val trip =
        JSONObject()
            .put("from", end(from.id, from.pos))
            .put("to", end(to.id, to.pos))
            .put("via", JSONArray(vias.map { end(it.place.id, it.place.pos).put("stay", it.stayS) }))
            .put("rides", rides)
            .put("at", Integer.toUnsignedLong(at))
    fun ask(how: String, what: JSONObject) = Rules.ask("share", JSONObject().put(how, what)) as? String
    val timetable = JSONArray(journey.ridesToFind().map { it.said() })
    val schedule = JSONObject().put("from", from.sentName()).put("to", to.sentName()).put("rides", timetable)
    return ask("pack", JSONObject().put("trip", trip).put("schedule", schedule))
        ?: ask("write", JSONObject().put("trip", trip))
}

/** (the sender's, not the one's who opens it) */
private fun Place.sentName() = if (isSenders()) "Dropped pin" else name

private fun RideLeg.said(): JSONObject {
    fun StopCall.said() =
        JSONObject()
            .put("name", quay.stationName)
            .put("platform", if (hasPlannedLabel()) plannedLabel else quay.label)
            .put(
                "pos",
                if (!quay.hasPos()) null
                else JSONArray(listOf(quay.pos.latE7, quay.pos.lonE7).map { (it / 100.0).roundToInt() }),
            )
    return JSONObject()
        .put("from", from.said())
        .put("to", to.said())
        .put("dep", Integer.toUnsignedLong(from.aimedDep))
        .put("arr", Integer.toUnsignedLong(to.aimedArr))
        .put("line", line.name.ifEmpty { line.category })
        .put("towards", headsign)
        .put("stay", stayOnBoard)
}

/**
 * What a link says, by what comes after its "#", with the `timetable` where it has one; null: it is none of ours, or
 * not whole any more.
 */
internal fun readShareLink(fragment: String, nowS: Int): JSONObject? {
    fun ask(how: String, what: JSONObject) =
        Rules.ask("share", JSONObject().put(how, what.put("link", fragment))) as? JSONObject
    val trip = ask("read", JSONObject().put("now", nowS)) ?: return null
    if (!fragment.startsWith("j1.")) return trip
    return trip.put("timetable", ask("open", JSONObject())?.getJSONObject("schedule")?.getJSONArray("rides"))
}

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
        timetable = said.optJSONArray("timetable"),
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

/** What [json] wrote; null for anything else, such as rides under the names of before December 2026. */
internal fun readTrip(json: JSONObject): SharedTrip? =
    try {
        val vias = generateSequence(json.optJSONObject("via")) { it.optJSONObject("next") }
        SharedTrip(
            readEnd(json.getJSONObject("from")),
            readEnd(json.getJSONObject("to")),
            json.getLong("at").toInt(),
            json.getString("rides").takeIf(RIDES_RE::matches) ?: throw JSONException("rides"),
            vias.map { viaOf(readEnd(it), it.getInt("stayS")) }.toList(),
            json.getString("mode") == "arr",
            json.optString("description").ifEmpty { null },
            json.optJSONArray("timetable"),
        )
    } catch (_: JSONException) {
        null
    }

private fun readEnd(json: JSONObject): Place {
    val at = json.getJSONArray("lngLat")
    val (lon, lat) = at.getDouble(0) to at.getDouble(1)
    val name = json.getString("title")
    if (name.isBlank() || lat !in -90.0..90.0 || lon !in -180.0..180.0) throw JSONException("place")
    val place = Place.newBuilder().setName(name).setPos(coord(lat, lon)).setId(json.optString("kanteId")).kindOfId()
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
    val lines = rides.joinToString(" → ") { formatRideLineLabel(it.first().line) }.ifEmpty { "On foot" }
    val each = rides.map {
        val (from, to) = it.first().from to it.last().to
        "${swissTime(from.departure)} ${from.quay.stationName} → " +
            "${swissTime(if (to.hasArr()) to.arr else to.aimedArr)} ${to.quay.stationName} · " +
            formatRideLineLabel(it.first().line)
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

/** Matches `lineOf()` in `apps/web/src/engine-journey.ts` + `lineLabel()` in `apps/web/src/app/journey-steps.ts`. */
private fun formatRideLineLabel(line: Line): String {
    val appMode =
        when (line.mode) {
            Mode.MODE_RAIL,
            Mode.MODE_RACK -> "train"
            Mode.MODE_TRAM,
            Mode.MODE_METRO -> "tram"
            Mode.MODE_BOAT -> "boat"
            Mode.MODE_FUNICULAR,
            Mode.MODE_CABLEWAY,
            Mode.MODE_LIFT -> "cable"
            else -> "bus"
        }
    val rawName = line.name.trim()
    var category = line.category.uppercase(Locale.ROOT)
    var number =
        if (category.isNotEmpty() && rawName.startsWith(category, ignoreCase = true)) {
            rawName.drop(category.length).trim()
        } else {
            rawName
        }
    val catMode =
        when {
            category in RAILWAY_CATEGORIES -> "train"
            category in TRAM_CATEGORIES -> "tram"
            category in BOAT_CATEGORIES -> "boat"
            category in CABLE_CATEGORIES -> "cable"
            else -> "bus"
        }
    if (catMode != appMode) {
        category =
            when (appMode) {
                "train" -> "R"
                "tram" -> "T"
                "boat" -> "BAT"
                "cable" -> "FUN"
                else -> "B"
            }
        number = rawName
    }
    val cleanNumber =
        if (HAS_ALNUM_RE.containsMatchIn(number)) {
            number.replace(LEADING_ZERO_RE, "")
        } else {
            ""
        }
    if (cleanNumber.isEmpty()) return category
    if (category == "S" || category == "SN") return category + cleanNumber
    if (category in RAIL_SPACED_CATEGORIES) return "$category $cleanNumber"
    if (category in UNPREFIXED_CATEGORIES) return cleanNumber
    return if (category.isNotEmpty()) "$category $cleanNumber" else cleanNumber
}

private fun stopCallName(call: StopCall): String = if (call.hasQuay()) call.quay.stationName else ""

private fun sbbStopIdOf(call: StopCall): String? {
    if (!call.hasQuay()) return null
    val quay = call.quay
    if (quay.stationId.isNotEmpty()) {
        return sbbStopIdFromRaw(quay.stationId)
    }
    if (quay.sloid.isNotEmpty()) {
        SWISS_QUAY_SLOID_RE.matchEntire(quay.sloid.trim())?.let { m ->
            val num = m.groupValues[1].toIntOrNull() ?: return null
            return (8_500_000 + num).toString()
        }
    }
    return null
}

private fun sbbStopIdFromRaw(rawId: String): String? {
    val trimmed = rawId.trim()
    if (trimmed.isEmpty()) return null
    SWISS_STATION_SLOID_RE.matchEntire(trimmed)?.let { m ->
        val num = m.groupValues[1].toIntOrNull() ?: return null
        return (8_500_000 + num).toString()
    }
    SBB_SEVEN_DIGIT_RE.matchEntire(trimmed)?.let { m ->
        return m.groupValues[1]
    }
    return null
}

private fun formatSbbStop(name: String, stopId: String): String = "${name.replace(STOP_RESERVED_RE, " ")}_I$stopId"

private fun formEncoded(value: String): String = URLEncoder.encode(value, "UTF-8")
