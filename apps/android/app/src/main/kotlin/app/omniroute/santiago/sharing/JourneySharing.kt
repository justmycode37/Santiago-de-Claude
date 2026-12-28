package app.omniroute.santiago.sharing

import app.omniroute.santiago.journeys.shownArr
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.io.ByteArrayOutputStream
import java.math.BigDecimal
import java.math.BigInteger
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CodingErrorAction
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Coord
import kante.v1.Hills
import kante.v1.Journey
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanOptions
import kante.v1.RideLeg
import kante.v1.ShareEnd
import kante.v1.SharedJourney
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.TimeMode
import kante.v1.Walk
import kante.v1.WalkKind
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

private const val PUBLISHED_APP_URL = "https://justmycode37.github.io/Santiago-de-Claude/"
private const val SBB_OFFER_URL = "https://www.sbb.ch/en/offer?"
private const val SHORT_SEP = '~'
private const val MAX_STAY_S = 43_200L
private const val MAX_UINT32 = 0xFFFF_FFFFL
private const val FNV_OFFSET_32 = 0x811c9dc5.toInt()
private const val FNV_PRIME_32 = 0x01000193

private val SWISS_ZONE: ZoneId = ZoneId.of("Europe/Zurich")
private val SWISS_HM: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_DATE: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_TICKET_TIME: DateTimeFormatter =
    DateTimeFormatter.ofPattern("HH_mm", Locale.ROOT).withZone(SWISS_ZONE)

private val DISTANCE_SEGMENT_RE = Regex("^\\d+(?:[.,'’]\\d+)*[\\s\\u00A0\\u202F]?k?m$")
private val SHORT_TIME_RE = Regex("^[da][0-9a-z]+$")
private val SHORT_RIDES_RE = Regex("^[0-9a-z]*$")
private val SHORT_COORD_RE = Regex("^-?\\d+(\\.\\d+)?$")
private val SWISS_STATION_SLOID_RE = Regex("^st:(?:Parent)?ch:1:sloid:(\\d{1,5})$")
private val SWISS_QUAY_SLOID_RE = Regex("^ch:1:sloid:(\\d{1,5})(?::.*)?$")
private val SBB_SEVEN_DIGIT_RE = Regex("^(?:st:)?0?(\\d{7})$")
private val STOP_RESERVED_RE = Regex("[_~]")
private val CONTROL_CHARS_RE = Regex("[\\u0000-\\u001F\\u007F]+")

private val LOCAL_FEEDER_MODES =
    setOf(
        Mode.MODE_BUS,
        Mode.MODE_TRAM,
        Mode.MODE_METRO,
        Mode.MODE_ON_DEMAND,
    )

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

private val MODE_WORDS: Map<String, Mode> =
    mapOf(
        "rail" to Mode.MODE_RAIL,
        "tram" to Mode.MODE_TRAM,
        "bus" to Mode.MODE_BUS,
        "metro" to Mode.MODE_METRO,
        "boat" to Mode.MODE_BOAT,
        "funicular" to Mode.MODE_FUNICULAR,
        "cableway" to Mode.MODE_CABLEWAY,
        "rack" to Mode.MODE_RACK,
        "lift" to Mode.MODE_LIFT,
        "ondemand" to Mode.MODE_ON_DEMAND,
        "on-demand" to Mode.MODE_ON_DEMAND,
        "on_demand" to Mode.MODE_ON_DEMAND,
        "other" to Mode.MODE_OTHER,
    )

/**
 * Swiss wall-clock search query shifted and rounded outwards to a whole minute (apps/web/src/shared-journey.ts
 * sharedQuery()).
 */
data class SharedQuery(
    val arriveBy: Boolean,
    val date: String,
    val time: String,
    val epochSeconds: Long,
) {
    val atMillis: Long
        get() = epochSeconds * 1000L
}

/**
 * Builds a [SharedJourney] from the selected [journey], endpoints, time mode and routing [options], matching
 * `shownJourney()` + `journeyDescription()` in `apps/web/src/app/journey-actions.ts` and `shareRecord()` in
 * `apps/web/src/shared-journey.ts`.
 */
fun buildShare(
    from: Place,
    to: Place,
    journey: Journey,
    arriveBy: Boolean,
    options: PlanOptions,
    via: ShareEnd? = null,
    viaStayS: Int = 0,
): SharedJourney {
    val fromFallbackPos = fallbackStartPos(journey)
    val toFallbackPos = fallbackEndPos(journey)
    val fromTitle = sanitizeSingleLine(from.name).ifBlank { fallbackStartName(journey) }
    val toTitle = sanitizeSingleLine(to.name).ifBlank { fallbackEndName(journey) }

    val fromEnd =
        buildShareEnd(
            title = fromTitle,
            subtitle = if (from.hasDetail()) from.detail else null,
            pos = if (from.hasPos()) from.pos else fromFallbackPos,
            kanteId = from.id,
        )
    val toEnd =
        buildShareEnd(
            title = toTitle,
            subtitle = if (to.hasDetail()) to.detail else null,
            pos = if (to.hasPos()) to.pos else toFallbackPos,
            kanteId = to.id,
        )

    val rawAt = if (arriveBy) journey.arr else journey.dep
    val atValue =
        if (journey.dep != 0 || journey.arr != 0) {
            rawAt
        } else {
            ((if (arriveBy) fallbackJourneyArrSec(journey) else fallbackJourneyDepSec(journey)) ?: 0L).toInt()
        }

    val rides = ridesOf(journey)
    val core = coreOf(journey)
    val description = buildJourneyDescription(journey)

    val builder =
        SharedJourney.newBuilder()
            .setFrom(fromEnd)
            .setTo(toEnd)
            .setMode(if (arriveBy) TimeMode.TIME_MODE_ARRIVE else TimeMode.TIME_MODE_DEPART)
            .setAt(atValue)
            .setRides(rides)
            .setDescription(description)

    if (hasAnyOption(options)) {
        builder.setOptions(options)
    }
    if (core.isNotEmpty()) {
        builder.setCore(core)
    }
    if (via != null) builder.setVia(via).setViaStayS(viaStayS)
    return builder.build()
}

private fun String.isSenders() = this == "Your location" || this == "Map centre"

/** The saved copy can start at a different time from the route the user shares or follows. */
internal data class JourneyBookmark(val share: SharedJourney, val dep: Int, val arr: Int)

/**
 * Keep a connection from the first boarding station when the start was a live fix or the map centre. Storing that fix
 * under "Your location" would both persist a private coordinate and mislead the user when opening the journey
 * elsewhere. See saved-journeys-ui.ts toKeep. An explicit user-chosen start is preserved.
 */
internal fun bookmarkFor(share: SharedJourney, journey: Journey, senderTiming: Boolean): JourneyBookmark? {
    if (share.rides.isBlank()) return null
    val saved = share.toBuilder()
    if (!senderTiming) saved.clearOptions()
    var departure = journey.dep
    if (share.from.title.isSenders()) {
        val index = journey.legsList.indexOfFirst { it.hasRide() }
        if (index < 0) return null
        val call = journey.getLegs(index).ride.from
        val station = call.quay
        val start =
            when {
                station.hasPos() -> station.pos
                index > 0 && journey.getLegs(index - 1).walk.to.hasPos() -> journey.getLegs(index - 1).walk.to.pos
                else -> return null
            }
        val name =
            sanitizeSingleLine(station.stationName).ifBlank {
                return null
            }
        saved.from = buildShareEnd(name, null, start, station.stationId.takeIf { it.startsWith("st:") })
        departure = callExpectedDepSec(call)?.toInt() ?: return null
        if (share.mode != TimeMode.TIME_MODE_ARRIVE) {
            // Leave the engine a minute to board, even if the forecast is later.
            val scheduled = if (call.hasAimedDep() && call.aimedDep != 0) call.aimedDep else departure
            if (Integer.toUnsignedLong(scheduled) <= 60L) return null
            saved.at = scheduled - 60
        }
        saved.description =
            share.description.replaceFirst(Regex("^\\S+"), formatSwissHm(Integer.toUnsignedLong(departure)))
    }
    return JourneyBookmark(saved.build(), departure, journey.shownArr)
}

/**
 * [share] for whoever opens it (journeyForAll() in `apps/web/src/app/journey-actions.ts`): not from where the sender is
 * but from the stop it boards at, a minute before, and likewise to the stop it gets off at. Without such a stop (a
 * walk) the place stays, under a name that is not the reader's own location.
 */
internal fun shareForAll(share: SharedJourney, journey: Journey): SharedJourney {
    val out = (bookmarkFor(share, journey, senderTiming = true)?.share ?: share).toBuilder()
    if (out.from.title.isSenders()) out.from = out.from.toBuilder().setTitle("Shared start").build()
    if (!out.to.title.isSenders()) return out.build()
    val call = journey.legsList.lastOrNull { it.hasRide() }?.ride?.to
    val station = call?.quay
    val arrival = call?.let { if (it.hasArr()) it.arr else it.aimedArr }?.takeIf { it != 0 }
    if (station == null || !station.hasPos() || station.stationName.isBlank() || arrival == null) {
        out.to = out.to.toBuilder().setTitle("Shared destination").build()
        return out.build()
    }
    out.to =
        buildShareEnd(
            sanitizeSingleLine(station.stationName),
            null,
            station.pos,
            station.stationId.takeIf { it.startsWith("st:") },
        )
    if (share.mode == TimeMode.TIME_MODE_ARRIVE)
        out.at = (if (call.hasAimedArr() && call.aimedArr != 0) call.aimedArr else arrival) + 60
    out.description =
        out.description.replaceFirst(Regex("^(\\S+ – )\\S+"), "$1" + formatSwissHm(Integer.toUnsignedLong(arrival)))
    return out.build()
}

/**
 * Serializes [share] to a [JSONObject] compatible with web `saved-journeys-v1` `.j` and `#journey=` JSON, emitting only
 * web-standard field names (`from`, `to`, `title`, `subtitle`, `lngLat`, `kanteId`, `mode`, `at`, `rides`,
 * `description`, `options`, `core`).
 */
fun shareJson(share: SharedJourney): JSONObject {
    val out = JSONObject()
    out.put("from", shareEndToJson(share.from))
    out.put("to", shareEndToJson(share.to))
    out.put("mode", if (share.mode == TimeMode.TIME_MODE_ARRIVE) "arr" else "dep")
    out.put("at", Integer.toUnsignedLong(share.at))
    out.put("rides", share.rides)
    if (share.description.isNotEmpty()) {
        out.put("description", share.description)
    }
    if (share.hasOptions()) {
        val optsJson = planOptionsToJson(share.options)
        if (optsJson.length() > 0) {
            out.put("options", optsJson)
        }
    }
    if (share.hasCore() && share.core.isNotEmpty()) {
        out.put("core", share.core)
    }
    if (share.hasVia()) {
        out.put("via", shareEndToJson(share.via).put("stayS", share.viaStayS))
    }
    return out
}

/**
 * Parses and validates a web `SharedJourney` [JSONObject] (from `saved-journeys-v1` `.j` or `#journey=`), returning
 * `null` when any required field is missing, out of range, or of the wrong type (`valid()` in
 * `apps/web/src/shared-journey.ts`).
 */
fun parseShareJson(json: JSONObject): SharedJourney? {
    val fromObj = json.opt("from") as? JSONObject ?: return null
    val toObj = json.opt("to") as? JSONObject ?: return null
    val fromEnd = parseShareEndJson(fromObj) ?: return null
    val toEnd = parseShareEndJson(toObj) ?: return null

    val modeStr = json.opt("mode") as? String ?: return null
    val mode =
        when (modeStr) {
            "dep" -> TimeMode.TIME_MODE_DEPART
            "arr" -> TimeMode.TIME_MODE_ARRIVE
            else -> return null
        }

    val atSec = optExactUint32(json, "at") ?: return null
    val rides = json.opt("rides") as? String ?: return null

    val description =
        if (json.has("description")) {
            json.opt("description") as? String ?: return null
        } else {
            ""
        }

    val core =
        if (json.has("core")) {
            json.opt("core") as? String ?: return null
        } else {
            ""
        }

    val options =
        if (json.has("options")) {
            val rawOpts = json.opt("options") as? JSONObject ?: return null
            parsePlanOptionsJson(rawOpts)
        } else {
            null
        }

    val builder =
        SharedJourney.newBuilder().setFrom(fromEnd).setTo(toEnd).setMode(mode).setAt(atSec.toInt()).setRides(rides)

    if (description.isNotEmpty()) {
        builder.setDescription(description)
    }
    if (options != null && hasAnyOption(options)) {
        builder.setOptions(options)
    }
    if (core.isNotEmpty()) {
        builder.setCore(core)
    }
    if (json.has("via")) {
        // Several stops in between do not fit the record: such a journey is Classic's (Library keeps it as it is).
        val rawVia = json.opt("via") as? JSONObject ?: return null
        if (rawVia.has("next")) return null
        val via = parseShareEndJson(rawVia) ?: return null
        val stay = optExactLong(rawVia.opt("stayS"))?.takeIf { it in 0..MAX_STAY_S } ?: return null
        builder.setVia(via).setViaStayS(stay.toInt())
    }
    return builder.build()
}

/**
 * Whether a `r=` link has more than one stop in between, which only the web app can open (viasOf() in
 * `apps/web/src/shared-journey.ts`).
 */
fun hasSeveralVias(fragment: String): Boolean =
    fragment.startsWith("r=") && linkFields(fragment.substring(2)).size in 21..27

/** Builds the compact engine-independent `#r=` web link (`sharedJourneyUrl()` in `apps/web/src/shared-journey.ts`). */
fun shareLink(share: SharedJourney): String {
    val modePrefix = if (share.mode == TimeMode.TIME_MODE_ARRIVE) 'a' else 'd'
    val time36 = Integer.toUnsignedLong(share.at).toString(36)
    val compactRides = if ('|' in share.rides) ridesKey(share.rides) else share.rides
    val from = share.from
    val to = share.to
    val fromSub = withoutDistance(if (from.hasSubtitle()) from.subtitle else from.subtitle.takeIf { it.isNotEmpty() })
    val toSub = withoutDistance(if (to.hasSubtitle()) to.subtitle else to.subtitle.takeIf { it.isNotEmpty() })
    val toStationId = if (to.kanteId.startsWith("st:")) to.kanteId else ""

    val vias =
        if (!share.hasVia()) emptyList()
        else
            listOf(
                encodeLinkField(share.via.title),
                encodeLinkField(share.via.kanteId.takeIf { it.startsWith("st:") }.orEmpty()),
                Integer.toUnsignedLong(share.viaStayS).toString(36),
                formatLinkCoord(share.via.pos.lon),
                formatLinkCoord(share.via.pos.lat),
            )
    val fields =
        listOf(
            "$modePrefix$time36",
            encodeLinkField(compactRides),
            encodeLinkField(from.title),
            encodeLinkField(fromSub.orEmpty()),
            encodeLinkField(to.title),
            encodeLinkField(toSub.orEmpty()),
            encodeLinkField(toStationId),
            formatLinkCoord(from.pos.lon),
            formatLinkCoord(from.pos.lat),
            formatLinkCoord(to.pos.lon),
            formatLinkCoord(to.pos.lat),
        ) + vias
    return PUBLISHED_APP_URL + "#r=" + fields.joinToString(SHORT_SEP.toString())
}

/**
 * Reads a `#r=` or `#journey=` link, either as a full URL, a `#...` fragment, or a bare `r=...` / `journey=...`
 * fragment. Returns `null` when malformed or invalid.
 */
fun readShareLink(url: String): SharedJourney? {
    if (url.isEmpty()) return null
    val fragment = extractShareFragment(url) ?: return null
    return when {
        fragment.startsWith("r=") -> readShortLinkBody(fragment.substring(2))
        fragment.startsWith("journey=") -> readLegacyJsonBody(fragment.substring("journey=".length))
        else -> null
    }
}

/**
 * Whether [journey] matches [share]: exact rides (or FNV-1a key from a `#r=` link), all shared rides in order (with an
 * extra local feeder ride before/after), or all `share.core` rides in order.
 */
fun matchesShare(journey: Journey, share: SharedJourney): Boolean {
    val rides = ridesOf(journey)
    if (makesRides(rides, share.rides)) return true
    if (share.hasCore() && share.core.isNotEmpty() && makesRides(rides, share.core)) return true
    return false
}

/** Converts [share]'s stop in between into a [Place]. */
fun shareVia(share: SharedJourney): Place = shareEndToPlace(share.via)

/** Converts [share]'s origin [ShareEnd] into a [Place]. */
fun shareFrom(share: SharedJourney): Place = shareEndToPlace(share.from)

/** Converts [share]'s destination [ShareEnd] into a [Place]. */
fun shareTo(share: SharedJourney): Place = shareEndToPlace(share.to)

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
        append("stops=").append(encodeFormComponent(stopsParam))
        append("&day=").append(encodeFormComponent(dayParam))
        append("&time=").append(encodeFormComponent(timeParam))
        append("&moment=dep")
        append("&trip=0_0")
    }
}

// ---------------------------------------------------------------------------
// Public compatibility helpers (ridesOf, ridesKey, coreOf, withoutDistance, sharedQuery, validShare, pace, selection)
// ---------------------------------------------------------------------------

/**
 * Space-separated `tripId|serviceDate|fromSeq|toSeq` for all ride legs in [journey] (`ridesOf()` in
 * `apps/web/src/engine-journey.ts`).
 */
fun ridesOf(journey: Journey): String =
    ridesOfLegs(journey.legsList.asSequence().filter { it.hasRide() }.map { it.ride }.toList())

/**
 * 32-bit FNV-1a hash of [rides] over UTF-16 code units in unsigned base-36 (`ridesKey()` in
 * `apps/web/src/shared-journey.ts`).
 */
fun ridesKey(rides: String): String {
    if (rides.isEmpty()) return ""
    var h = FNV_OFFSET_32
    for (i in 0 until rides.length) {
        h = (h xor rides[i].code) * FNV_PRIME_32
    }
    return Integer.toUnsignedLong(h).toString(36)
}

/**
 * Strips leading and trailing local feeder rides (`BUS`, `TRAM`, `METRO`, `ON_DEMAND`) when non-local rides remain in
 * between (`coreOf()` in `apps/web/src/engine-journey.ts`). Returns `""` when nothing is stripped or all rides are
 * local.
 */
fun coreOf(journey: Journey): String {
    val legs = journey.legsList.filter { it.hasRide() }.map { it.ride }
    var a = 0
    var b = legs.size
    while (a < b && legs[a].line.mode in LOCAL_FEEDER_MODES) a++
    while (b > a && legs[b - 1].line.mode in LOCAL_FEEDER_MODES) b--
    if (a >= b || (a == 0 && b == legs.size)) return ""
    return ridesOfLegs(legs.subList(a, b))
}

/** Strips sender-relative distance segments (`"Train · 158.8 km"` -> `"Train"`), returning `null` if empty. */
fun withoutDistance(subtitle: String?): String? {
    if (subtitle == null) return null
    val kept =
        subtitle.split(" · ").filter { part ->
            !DISTANCE_SEGMENT_RE.matches(part.trim())
        }
    return kept.joinToString(" · ").ifEmpty { null }
}

/**
 * Computes the shifted Swiss search time for re-planning [share] (`sharedQuery()` in `apps/web/src/shared-journey.ts`).
 * Departure queries shift earlier and round down to the minute; arrival queries shift later and round up to the minute.
 */
fun sharedQuery(share: SharedJourney, shiftMinutes: Int = 0): SharedQuery {
    val arriveBy = share.mode == TimeMode.TIME_MODE_ARRIVE
    val atSec = Integer.toUnsignedLong(share.at)
    val shiftedSec = if (arriveBy) atSec + shiftMinutes * 60L else atSec - shiftMinutes * 60L
    val roundedSec =
        if (arriveBy) {
            -Math.floorDiv(-shiftedSec, 60L) * 60L
        } else {
            Math.floorDiv(shiftedSec, 60L) * 60L
        }
    val instant = Instant.ofEpochSecond(roundedSec)
    return SharedQuery(
        arriveBy = arriveBy,
        date = SWISS_DATE.format(instant),
        time = SWISS_HM.format(instant),
        epochSeconds = roundedSec,
    )
}

/**
 * Validates and normalizes a [SharedJourney] protobuf (e.g. from `GetShare`, `sharedFromRecord()` in
 * `apps/web/src/shared-journey.ts`).
 */
fun validShare(share: SharedJourney?): SharedJourney? {
    if (share == null || !share.hasFrom() || !share.hasTo()) return null
    if (share.mode != TimeMode.TIME_MODE_DEPART && share.mode != TimeMode.TIME_MODE_ARRIVE) return null
    val cleanFrom = validateAndCleanEnd(share.from) ?: return null
    val cleanTo = validateAndCleanEnd(share.to) ?: return null

    val builder =
        SharedJourney.newBuilder()
            .setFrom(cleanFrom)
            .setTo(cleanTo)
            .setMode(share.mode)
            .setAt(share.at)
            .setRides(share.rides)

    if (share.description.isNotEmpty()) {
        builder.setDescription(share.description)
    }
    if (share.hasOptions() && hasAnyOption(share.options)) {
        builder.setOptions(share.options)
    }
    if (share.hasCore() && share.core.isNotEmpty()) {
        builder.setCore(share.core)
    }
    if (share.hasVia()) {
        builder.setVia(validateAndCleanEnd(share.via) ?: return null).setViaStayS(share.viaStayS)
    }
    return builder.build()
}

/**
 * Merges the sender's routing pace (`walkSpeed`, `maxWalkMin`, `transferMarginS`, `modes`) onto [base] while keeping
 * the receiver's own accessibility options (`stairs`, `wheelchair`, `escalators`, `hills`, `flatterChanges`), matching
 * `paceOf()` in `apps/web/src/app/pill.ts`. Returns `null` if [share] carries no usable pace settings.
 */
fun sharePaceOptions(
    share: SharedJourney,
    base: PlanOptions = PlanOptions.getDefaultInstance(),
): PlanOptions? {
    if (!share.hasOptions()) return null
    val src = share.options
    val out = base.toBuilder()
    var any = false

    if (src.hasWalkSpeed() && src.walkSpeed.isFinite() && src.walkSpeed in 0.3f..3.0f) {
        out.setWalkSpeed(src.walkSpeed)
        any = true
    }
    if (src.hasMaxWalkMin() && src.maxWalkMin.isFinite() && src.maxWalkMin in 1.0f..180.0f) {
        out.setMaxWalkMin(src.maxWalkMin.roundToInt().toFloat())
        any = true
    }
    if (src.hasTransferMarginS() && src.transferMarginS in 0..1800) {
        out.setTransferMarginS(src.transferMarginS)
        any = true
    }
    if (src.modesCount > 0) {
        val modes = src.modesList
        if (modes.all { it != Mode.MODE_UNSPECIFIED && it != Mode.UNRECOGNIZED }) {
            out.clearModes().addAllModes(modes)
            any = true
        }
    } else if (base.modesCount > 0) {
        out.clearModes()
    }
    return if (any) out.build() else null
}

/**
 * Picks the best matching [Journey] for [share] using the web priority order (`findShared()` in
 * `apps/web/src/engine-journey.ts`): exact rides first, then all shared rides in order, then core rides in order,
 * breaking ties by routing cost.
 */
fun selectSharedJourney(
    journeys: Iterable<Journey>,
    share: SharedJourney,
    walkOnly: Journey? = null,
): Journey? {
    if (share.rides.isEmpty()) {
        return walkOnly ?: journeys.firstOrNull { ridesOf(it).isEmpty() }
    }
    val arriveBy = share.mode == TimeMode.TIME_MODE_ARRIVE
    fun cost(j: Journey): Long {
        val primary = if (arriveBy) -Integer.toUnsignedLong(j.dep) else Integer.toUnsignedLong(j.arr)
        return primary + Integer.toUnsignedLong(j.transfers) * 180L
    }
    val all = journeys.toList()
    all.filter { sameRides(ridesOf(it), share.rides) }
        .minByOrNull(::cost)
        ?.let {
            return it
        }
    all.filter { makesRides(ridesOf(it), share.rides) }
        .minByOrNull(::cost)
        ?.let {
            return it
        }
    if (share.hasCore() && share.core.isNotEmpty()) {
        all.filter { makesRides(ridesOf(it), share.core) }
            .minByOrNull(::cost)
            ?.let {
                return it
            }
    }
    return null
}

// ---------------------------------------------------------------------------
// Internal implementation helpers
// ---------------------------------------------------------------------------

private fun ridesOfLegs(legs: List<RideLeg>): String =
    legs.joinToString(" ") { leg ->
        val fromSeq = Integer.toUnsignedString(leg.from.seq)
        val toSeq = Integer.toUnsignedString(leg.to.seq)
        "${leg.tripId}|${leg.serviceDate}|$fromSeq|$toSeq"
    }

private fun sameRides(rides: String, shared: String): Boolean =
    if ('|' in shared) rides == shared else ridesKey(rides) == shared

private fun makesRides(rides: String, shared: String): Boolean {
    if (sameRides(rides, shared)) return true
    if ('|' !in shared) return false
    if (rides.isEmpty()) return false
    val have = rides.split(' ')
    var at = 0
    for (want in shared.split(' ')) {
        var found = -1
        for (i in at until have.size) {
            if (have[i] == want) {
                found = i
                break
            }
        }
        if (found < 0) return false
        at = found + 1
    }
    return true
}

private fun sanitizeSingleLine(value: String): String = value.replace(CONTROL_CHARS_RE, " ")

private fun buildShareEnd(
    title: String,
    subtitle: String?,
    pos: Coord?,
    kanteId: String?,
): ShareEnd {
    val builder = ShareEnd.newBuilder().setTitle(title)
    withoutDistance(subtitle)?.let { builder.setSubtitle(it) }
    if (pos != null) builder.setPos(pos)
    if (!kanteId.isNullOrEmpty()) builder.setKanteId(kanteId)
    return builder.build()
}

private fun validateAndCleanEnd(end: ShareEnd): ShareEnd? {
    if (end.title.trim().isEmpty() || !end.hasPos()) return null
    val pos = end.pos
    if (pos.latE7 !in -900_000_000..900_000_000 || pos.lonE7 !in -1_800_000_000..1_800_000_000) return null
    return buildShareEnd(
        title = end.title,
        subtitle = if (end.hasSubtitle()) end.subtitle else null,
        pos = pos,
        kanteId = if (end.hasKanteId()) end.kanteId else null,
    )
}

private fun shareEndToPlace(end: ShareEnd): Place {
    val builder = Place.newBuilder().setName(end.title)
    if (end.hasPos()) {
        builder.setPos(end.pos)
    }
    if (end.hasSubtitle()) {
        withoutDistance(end.subtitle)?.let { builder.setDetail(it) }
    }
    if (end.hasKanteId() && end.kanteId.isNotEmpty()) {
        val id = end.kanteId
        builder.setId(id)
        when {
            id.startsWith("st:") -> builder.setKind(PlaceKind.PLACE_KIND_STATION)
            id.startsWith("addr:") -> builder.setKind(PlaceKind.PLACE_KIND_ADDRESS)
            id.startsWith("poi:") -> builder.setKind(PlaceKind.PLACE_KIND_POI)
        }
    }
    return builder.build()
}

private fun shareEndToJson(end: ShareEnd): JSONObject {
    val obj = JSONObject()
    obj.put("title", end.title)
    val sub = withoutDistance(if (end.hasSubtitle()) end.subtitle else end.subtitle.takeIf { it.isNotEmpty() })
    if (sub != null) {
        obj.put("subtitle", sub)
    }
    obj.put("lngLat", JSONArray().put(end.pos.lon).put(end.pos.lat))
    if (end.hasKanteId() && end.kanteId.isNotEmpty()) {
        obj.put("kanteId", end.kanteId)
    }
    return obj
}

private fun parseShareEndJson(obj: JSONObject): ShareEnd? {
    val title = obj.opt("title") as? String ?: return null
    if (title.trim().isEmpty()) return null

    val lngLat = obj.opt("lngLat") as? JSONArray ?: return null
    if (lngLat.length() != 2) return null
    val lon = optFiniteDouble(lngLat.opt(0)) ?: return null
    val lat = optFiniteDouble(lngLat.opt(1)) ?: return null
    if (abs(lon) > 180.0 || abs(lat) > 90.0) return null

    val subtitle =
        if (obj.has("subtitle")) {
            obj.opt("subtitle") as? String ?: return null
        } else {
            null
        }

    val kanteId =
        if (obj.has("kanteId")) {
            obj.opt("kanteId") as? String ?: return null
        } else {
            null
        }

    return buildShareEnd(
        title = title,
        subtitle = subtitle,
        pos = coord(lat = lat, lon = lon),
        kanteId = kanteId,
    )
}

private fun hasAnyOption(options: PlanOptions): Boolean =
    options.hasWalkSpeed() ||
        (options.stairs != Stairs.STAIRS_UNSPECIFIED && options.stairs != Stairs.UNRECOGNIZED) ||
        options.hasEscalators() ||
        options.hasWheelchair() ||
        (options.hills != Hills.HILLS_UNSPECIFIED && options.hills != Hills.UNRECOGNIZED) ||
        options.hasFlatterChanges() ||
        options.hasTransferMarginS() ||
        options.hasMaxWalkMin() ||
        options.modesList.any { it != Mode.MODE_UNSPECIFIED && it != Mode.UNRECOGNIZED } ||
        options.hasMaxTransfers()

private fun planOptionsToJson(options: PlanOptions): JSONObject {
    val obj = JSONObject()
    if (options.hasWalkSpeed() && options.walkSpeed.isFinite()) {
        putCleanFloat(obj, "walkSpeed", options.walkSpeed)
    }
    if (options.stairs != Stairs.STAIRS_UNSPECIFIED && options.stairs != Stairs.UNRECOGNIZED) {
        obj.put("stairs", options.stairs.number)
    }
    if (options.hasEscalators()) {
        obj.put("escalators", options.escalators)
    }
    if (options.hasWheelchair()) {
        obj.put("wheelchair", options.wheelchair)
    }
    if (options.hills != Hills.HILLS_UNSPECIFIED && options.hills != Hills.UNRECOGNIZED) {
        obj.put("hills", options.hills.number)
    }
    if (options.hasFlatterChanges()) {
        obj.put("flatterChanges", options.flatterChanges)
    }
    if (options.hasTransferMarginS()) {
        obj.put("transferMarginS", options.transferMarginS)
    }
    if (options.hasMaxWalkMin() && options.maxWalkMin.isFinite()) {
        putCleanFloat(obj, "maxWalkMin", options.maxWalkMin)
    }
    val validModes = options.modesList.filter { it != Mode.MODE_UNSPECIFIED && it != Mode.UNRECOGNIZED }
    if (validModes.isNotEmpty()) {
        val arr = JSONArray()
        for (m in validModes) arr.put(m.number)
        obj.put("modes", arr)
    }
    if (options.hasMaxTransfers()) {
        obj.put("maxTransfers", Integer.toUnsignedLong(options.maxTransfers))
    }
    return obj
}

private fun putCleanFloat(obj: JSONObject, key: String, value: Float) {
    // Convert via Float.toString() (Ryu shortest decimal) so 1.2f serializes as 1.2 rather than 1.2000000476837158.
    val dec = value.toString().toDouble()
    if (dec >= Long.MIN_VALUE.toDouble() && dec <= Long.MAX_VALUE.toDouble()) {
        val asLong = dec.toLong()
        if (dec == asLong.toDouble()) {
            obj.put(key, asLong)
            return
        }
    }
    obj.put(key, dec)
}

private fun parsePlanOptionsJson(obj: JSONObject): PlanOptions {
    val out = PlanOptions.newBuilder()
    optFiniteDouble(obj.opt("walkSpeed"))?.let { out.setWalkSpeed(it.toFloat()) }
    parseStairsOption(obj.opt("stairs"))?.let { out.setStairs(it) }
    (obj.opt("escalators") as? Boolean)?.let { out.setEscalators(it) }
    (obj.opt("wheelchair") as? Boolean)?.let { out.setWheelchair(it) }
    parseHillsOption(obj.opt("hills"))?.let { out.setHills(it) }
    (obj.opt("flatterChanges") as? Boolean)?.let { out.setFlatterChanges(it) }
    optExactLong(obj.opt("transferMarginS"))
        ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }
        ?.let { out.setTransferMarginS(it.toInt()) }
    optFiniteDouble(obj.opt("maxWalkMin"))?.let { out.setMaxWalkMin(it.toFloat()) }
    (obj.opt("modes") as? JSONArray)?.let { arr ->
        val modes = ArrayList<Mode>(arr.length())
        for (i in 0 until arr.length()) {
            val m = parseModeOption(arr.opt(i))
            if (m != null && m != Mode.MODE_UNSPECIFIED) {
                modes.add(m)
            }
        }
        if (modes.isNotEmpty()) {
            out.addAllModes(modes)
        }
    }
    optExactLong(obj.opt("maxTransfers"))?.takeIf { it in 0L..MAX_UINT32 }?.let { out.setMaxTransfers(it.toInt()) }
    return out.build()
}

private fun parseStairsOption(raw: Any?): Stairs? =
    when (raw) {
        is Number -> optExactLong(raw)?.toInt()?.let(Stairs::forNumber)?.takeIf { it != Stairs.STAIRS_UNSPECIFIED }
        is String ->
            when (raw.trim().lowercase(Locale.ROOT).removePrefix("stairs_")) {
                "ok" -> Stairs.STAIRS_OK
                "avoid" -> Stairs.STAIRS_AVOID
                "never" -> Stairs.STAIRS_NEVER
                else -> null
            }
        else -> null
    }

private fun parseHillsOption(raw: Any?): Hills? =
    when (raw) {
        is Number -> optExactLong(raw)?.toInt()?.let(Hills::forNumber)?.takeIf { it != Hills.HILLS_UNSPECIFIED }
        is String ->
            when (raw.trim().lowercase(Locale.ROOT).removePrefix("hills_")) {
                "ignore" -> Hills.HILLS_IGNORE
                "normal" -> Hills.HILLS_NORMAL
                "avoid" -> Hills.HILLS_AVOID
                else -> null
            }
        else -> null
    }

private fun parseModeOption(raw: Any?): Mode? =
    when (raw) {
        is Number -> optExactLong(raw)?.toInt()?.let(Mode::forNumber)?.takeIf { it != Mode.MODE_UNSPECIFIED }
        is String -> MODE_WORDS[raw.trim().lowercase(Locale.ROOT).removePrefix("mode_")]
        else -> null
    }

private fun optFiniteDouble(raw: Any?): Double? {
    val num = raw as? Number ?: return null
    val d = num.toDouble()
    return if (d.isFinite()) d else null
}

private fun optExactLong(raw: Any?): Long? {
    val num = raw as? Number ?: return null
    return when (num) {
        is Byte,
        is Short,
        is Int,
        is Long -> num.toLong()
        is BigInteger -> if (num.bitLength() <= 63) num.toLong() else null
        is BigDecimal ->
            try {
                num.longValueExact()
            } catch (_: ArithmeticException) {
                null
            }
        is Double -> {
            if (
                !num.isFinite() || num % 1.0 != 0.0 || num < -9_007_199_254_740_991.0 || num > 9_007_199_254_740_991.0
            ) {
                null
            } else {
                num.toLong()
            }
        }
        is Float -> {
            if (!num.isFinite() || num % 1.0f != 0.0f) null else num.toLong()
        }
        else -> {
            val d = num.toDouble()
            if (!d.isFinite() || d % 1.0 != 0.0) null else num.toLong()
        }
    }
}

private fun optExactUint32(obj: JSONObject, key: String): Long? =
    optExactLong(obj.opt(key))?.takeIf { it in 0L..MAX_UINT32 }

private fun extractShareFragment(url: String): String? {
    if (url.startsWith("#r=") || url.startsWith("#journey=")) return url.substring(1)
    if (url.startsWith("r=") || url.startsWith("journey=")) return url
    val hashIdx = url.indexOf('#')
    if (hashIdx <= 0) return null
    for (i in 0 until hashIdx) {
        if (url[i].isWhitespace()) return null
    }
    return url.substring(hashIdx + 1)
}

/** Some apps escape every separator of a link they pass on. */
private fun linkFields(body: String): List<String> =
    (if (SHORT_SEP in body) body else body.replace("%7E", "~", ignoreCase = true)).split(SHORT_SEP)

private fun readShortLinkBody(body: String): SharedJourney? {
    val f = linkFields(body).toMutableList()
    // With a stop in between: the start's station, where only that tells the two apart, and five fields for the stop.
    val fromKanteId =
        if (f.size == 12 || f.size == 17) {
            percentDecode(f.removeAt(7), plusAsSpace = true)?.takeIf { it.startsWith("st:") } ?: return null
        } else null
    if (f.size != 11 && f.size != 16) return null
    if (!SHORT_TIME_RE.matches(f[0]) || !SHORT_RIDES_RE.matches(f[1])) return null

    val atSec = f[0].substring(1).toLongOrNull(36)?.takeIf { it in 0L..MAX_UINT32 } ?: return null
    val hasVia = f.size == 16
    val coords = DoubleArray(if (hasVia) 6 else 4)
    for (i in coords.indices) {
        val raw = f[if (i < 4) 7 + i else 10 + i]
        if (!SHORT_COORD_RE.matches(raw)) return null
        val parsed = raw.toDoubleOrNull()?.takeIf { it.isFinite() } ?: return null
        coords[i] = parsed
    }
    val flng = coords[0]
    val flat = coords[1]
    val tlng = coords[2]
    val tlat = coords[3]
    if (abs(flng) > 180.0 || abs(flat) > 90.0 || abs(tlng) > 180.0 || abs(tlat) > 90.0) return null

    val fromTitle = percentDecode(f[2], plusAsSpace = true) ?: return null
    if (fromTitle.trim().isEmpty()) return null
    val fromSubtitle = percentDecode(f[3], plusAsSpace = true) ?: return null
    val toTitle = percentDecode(f[4], plusAsSpace = true) ?: return null
    if (toTitle.trim().isEmpty()) return null
    val toSubtitle = percentDecode(f[5], plusAsSpace = true) ?: return null
    val toKanteId = percentDecode(f[6], plusAsSpace = true) ?: return null

    val fromEnd =
        buildShareEnd(
            title = fromTitle,
            subtitle = fromSubtitle.ifEmpty { null },
            pos = coord(lat = flat, lon = flng),
            kanteId = fromKanteId,
        )
    val toEnd =
        buildShareEnd(
            title = toTitle,
            subtitle = toSubtitle.ifEmpty { null },
            pos = coord(lat = tlat, lon = tlng),
            kanteId = toKanteId.ifEmpty { null },
        )
    val mode = if (f[0][0] == 'a') TimeMode.TIME_MODE_ARRIVE else TimeMode.TIME_MODE_DEPART

    return SharedJourney.newBuilder()
        .setFrom(fromEnd)
        .setTo(toEnd)
        .setMode(mode)
        .setAt(atSec.toInt())
        .setRides(f[1])
        .apply {
            if (!hasVia) return@apply
            if (abs(coords[4]) > 180.0 || abs(coords[5]) > 90.0) return null
            val title = percentDecode(f[11], plusAsSpace = true)?.takeIf { it.isNotBlank() } ?: return null
            val id = percentDecode(f[12], plusAsSpace = true) ?: return null
            val stay = f[13].toLongOrNull(36)?.takeIf { it in 0..MAX_STAY_S } ?: return null
            setVia(buildShareEnd(title, null, coord(lat = coords[5], lon = coords[4]), id.ifEmpty { null }))
                .setViaStayS(stay.toInt())
        }
        .build()
}

private fun readLegacyJsonBody(encodedJson: String): SharedJourney? {
    val decoded = percentDecode(encodedJson, plusAsSpace = false) ?: return null
    val trimmed = decoded.trim()
    if (!trimmed.startsWith("{") || !trimmed.endsWith("}")) return null
    val obj =
        try {
            JSONObject(trimmed)
        } catch (_: JSONException) {
            return null
        }
    return parseShareJson(obj)
}

/**
 * Matches `enc()` in `apps/web/src/shared-journey.ts`: `encodeURIComponent(s).replace(/%2C/g, ',').replace(/%3A/g,
 * ':').replace(/%2F/g, '/').replace(/%20/g, '+').replace(/~/g, '%7E')`.
 */
private fun encodeLinkField(value: String): String {
    if (value.isEmpty()) return ""
    val bytes = value.toByteArray(Charsets.UTF_8)
    val out = StringBuilder(bytes.size + 8)
    for (b in bytes) {
        val u = b.toInt() and 0xFF
        when {
            u == ' '.code -> out.append('+')
            isUnescapedLinkByte(u) -> out.append(u.toChar())
            else -> appendPercentHex(out, u)
        }
    }
    return out.toString()
}

private fun isUnescapedLinkByte(u: Int): Boolean =
    u in 'A'.code..'Z'.code ||
        u in 'a'.code..'z'.code ||
        u in '0'.code..'9'.code ||
        u == '-'.code ||
        u == '_'.code ||
        u == '.'.code ||
        u == '!'.code ||
        u == '*'.code ||
        u == '\''.code ||
        u == '('.code ||
        u == ')'.code ||
        u == ','.code ||
        u == ':'.code ||
        u == '/'.code

/** Matches WHATWG `URLSearchParams` (`application/x-www-form-urlencoded`) byte serializer used for SBB ticket URLs. */
private fun encodeFormComponent(value: String): String {
    if (value.isEmpty()) return ""
    val bytes = value.toByteArray(Charsets.UTF_8)
    val out = StringBuilder(bytes.size + 8)
    for (b in bytes) {
        val u = b.toInt() and 0xFF
        when {
            u == ' '.code -> out.append('+')
            u in 'A'.code..'Z'.code ||
                u in 'a'.code..'z'.code ||
                u in '0'.code..'9'.code ||
                u == '*'.code ||
                u == '-'.code ||
                u == '.'.code ||
                u == '_'.code -> out.append(u.toChar())
            else -> appendPercentHex(out, u)
        }
    }
    return out.toString()
}

private const val HEX_UPPER = "0123456789ABCDEF"

private fun appendPercentHex(out: StringBuilder, byteVal: Int) {
    out.append('%')
    out.append(HEX_UPPER[(byteVal ushr 4) and 0x0F])
    out.append(HEX_UPPER[byteVal and 0x0F])
}

/**
 * Strict UTF-8 percent-decoder matching ECMAScript `decodeURIComponent` (with optional `+` -> space for `#r=` fields).
 * Returns `null` on truncated/non-hex `%` sequences, lone UTF-16 surrogates, or invalid UTF-8 byte sequences.
 */
private fun percentDecode(input: String, plusAsSpace: Boolean): String? {
    if (input.isEmpty()) return ""
    val buf = ByteArrayOutputStream(input.length)
    val utf8Encoder =
        Charsets.UTF_8.newEncoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
    var i = 0
    while (i < input.length) {
        val c = input[i]
        when {
            c == '+' && plusAsSpace -> {
                buf.write(' '.code)
                i++
            }
            c == '%' -> {
                if (i + 2 >= input.length) return null
                val hi = hexDigit(input[i + 1])
                val lo = hexDigit(input[i + 2])
                if (hi < 0 || lo < 0) return null
                buf.write((hi shl 4) or lo)
                i += 3
            }
            c.code < 0x80 -> {
                buf.write(c.code)
                i++
            }
            else -> {
                val end =
                    if (Character.isHighSurrogate(c)) {
                        if (i + 1 >= input.length || !Character.isLowSurrogate(input[i + 1])) return null
                        i + 2
                    } else if (Character.isLowSurrogate(c)) {
                        return null
                    } else {
                        i + 1
                    }
                val encoded =
                    try {
                        utf8Encoder.encode(CharBuffer.wrap(input, i, end))
                    } catch (_: Exception) {
                        return null
                    }
                val arr = ByteArray(encoded.remaining())
                encoded.get(arr)
                buf.write(arr)
                i = end
            }
        }
    }
    val decoder =
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
    return try {
        decoder.decode(ByteBuffer.wrap(buf.toByteArray())).toString()
    } catch (_: Exception) {
        null
    }
}

private fun hexDigit(c: Char): Int =
    when (c) {
        in '0'..'9' -> c.code - '0'.code
        in 'A'..'F' -> c.code - 'A'.code + 10
        in 'a'..'f' -> c.code - 'a'.code + 10
        else -> -1
    }

/**
 * Formats [degrees] rounded to 6 decimal places without trailing zeros or scientific notation, matching JS
 * `String(Math.round(n * 1e6) / 1e6)` (`coord()` in `apps/web/src/shared-journey.ts`).
 */
private fun formatLinkCoord(degrees: Double): String {
    if (!degrees.isFinite()) return "NaN"
    val micro = floor(degrees * 1_000_000.0 + 0.5).toLong()
    if (micro == 0L) return "0"
    return BigDecimal.valueOf(micro, 6).stripTrailingZeros().toPlainString()
}

// ---------------------------------------------------------------------------
// Journey description & SBB ticket helpers
// ---------------------------------------------------------------------------

private data class GroupedRide(val legs: List<RideLeg>) {
    val first: RideLeg
        get() = legs.first()

    val from: StopCall
        get() = first.from

    val to: StopCall
        get() = legs.last().to

    val label: String
        get() = formatRideLineLabel(first.line)
}

private fun groupJourneyParts(journey: Journey): Pair<List<GroupedRide>, List<Walk>> {
    val rides = ArrayList<GroupedRide>()
    val trailingWalks = ArrayList<Walk>()
    var currentRide: MutableList<RideLeg>? = null
    for (leg in journey.legsList) {
        when {
            leg.hasRide() -> {
                trailingWalks.clear()
                val r = leg.ride
                if (r.stayOnBoard && currentRide != null) {
                    currentRide.add(r)
                } else {
                    val group = mutableListOf(r)
                    currentRide = group
                    rides.add(GroupedRide(group))
                }
            }
            leg.hasWalk() -> {
                currentRide = null
                val w = leg.walk
                if (
                    w.kind == WalkKind.WALK_KIND_TRANSFER && w.distanceM == 0 && w.durationS <= 0 && w.stepsCount == 0
                ) {
                    continue
                }
                if (rides.isNotEmpty()) {
                    trailingWalks.add(w)
                }
            }
            else -> currentRide = null
        }
    }
    return rides to trailingWalks
}

private fun shownWalkSeconds(walk: Walk): Int = if (walk.distanceM >= 10) max(30, walk.durationS) else walk.durationS

private fun callExpectedDepSec(call: StopCall): Long? =
    when {
        call.hasDep() -> Integer.toUnsignedLong(call.dep)
        call.hasAimedDep() -> Integer.toUnsignedLong(call.aimedDep)
        else -> null
    }

private fun callExpectedArrSec(call: StopCall): Long? =
    when {
        call.hasArr() -> Integer.toUnsignedLong(call.arr)
        call.hasAimedArr() -> Integer.toUnsignedLong(call.aimedArr)
        else -> null
    }

private fun formatSwissHm(epochSec: Long?): String =
    if (epochSec == null) "--:--" else SWISS_HM.format(Instant.ofEpochSecond(epochSec))

private fun buildJourneyDescription(journey: Journey): String {
    val (rides, trailingWalks) = groupJourneyParts(journey)
    val startSec = if (journey.dep != 0) Integer.toUnsignedLong(journey.dep) else fallbackJourneyDepSec(journey)
    val endSec = computeDisplayedArrivalSec(journey, rides, trailingWalks)

    val linesSummary =
        if (rides.isEmpty()) {
            "On foot"
        } else {
            rides.joinToString(" → ") { it.label }
        }
    val headline = "${formatSwissHm(startSec)} – ${formatSwissHm(endSec)} · $linesSummary"
    if (rides.isEmpty()) return headline

    return buildString(headline.length + rides.size * 48) {
        append(headline)
        for (ride in rides) {
            append('\n')
            append(formatSwissHm(callExpectedDepSec(ride.from)))
            append(' ')
            append(stopCallName(ride.from))
            append(" → ")
            append(formatSwissHm(callExpectedArrSec(ride.to)))
            append(' ')
            append(stopCallName(ride.to))
            append(" · ")
            append(ride.label)
        }
    }
}

private fun computeDisplayedArrivalSec(
    journey: Journey,
    rides: List<GroupedRide>,
    trailingWalks: List<Walk>,
): Long? {
    if (rides.isEmpty()) {
        return if (journey.arr != 0) Integer.toUnsignedLong(journey.arr) else fallbackJourneyArrSec(journey)
    }
    val lastRideArr = callExpectedArrSec(rides.last().to)
    if (lastRideArr != null) {
        if (trailingWalks.isNotEmpty()) {
            val walkMinutes = trailingWalks.sumOf { (shownWalkSeconds(it) / 60.0).roundToInt() }
            if (walkMinutes > 0 || trailingWalks.last().hasDoor()) {
                val walkSec = trailingWalks.sumOf { it.durationS }.toLong()
                return ((lastRideArr + walkSec) / 60.0).roundToLong() * 60L
            }
        }
        return lastRideArr
    }
    return if (journey.arr != 0) Integer.toUnsignedLong(journey.arr) else null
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

private fun fallbackStartPos(journey: Journey): Coord? {
    val first = journey.legsList.firstOrNull() ?: return null
    return when {
        first.hasWalk() && first.walk.hasFrom() && first.walk.from.hasPos() -> first.walk.from.pos
        first.hasRide() && first.ride.hasFrom() && first.ride.from.hasQuay() && first.ride.from.quay.hasPos() ->
            first.ride.from.quay.pos
        else -> null
    }
}

private fun fallbackEndPos(journey: Journey): Coord? {
    val last = journey.legsList.lastOrNull() ?: return null
    return when {
        last.hasWalk() && last.walk.hasTo() && last.walk.to.hasPos() -> last.walk.to.pos
        last.hasRide() && last.ride.hasTo() && last.ride.to.hasQuay() && last.ride.to.quay.hasPos() ->
            last.ride.to.quay.pos
        else -> null
    }
}

private fun fallbackStartName(journey: Journey): String {
    val first = journey.legsList.firstOrNull()
    val fromLeg =
        when {
            first == null -> ""
            first.hasWalk() && first.walk.hasFrom() -> sanitizeSingleLine(first.walk.from.name)
            first.hasRide() && first.ride.hasFrom() -> sanitizeSingleLine(stopCallName(first.ride.from))
            else -> ""
        }
    return fromLeg.ifBlank { "Dropped pin" }
}

private fun fallbackEndName(journey: Journey): String {
    val last = journey.legsList.lastOrNull()
    val fromLeg =
        when {
            last == null -> ""
            last.hasWalk() && last.walk.hasTo() -> sanitizeSingleLine(last.walk.to.name)
            last.hasRide() && last.ride.hasTo() -> sanitizeSingleLine(stopCallName(last.ride.to))
            else -> ""
        }
    return fromLeg.ifBlank { "Dropped pin" }
}

private fun fallbackJourneyDepSec(journey: Journey): Long? {
    val first = journey.legsList.firstOrNull() ?: return null
    return when {
        first.hasWalk() && first.walk.dep != 0 -> Integer.toUnsignedLong(first.walk.dep)
        first.hasRide() && first.ride.hasFrom() -> callExpectedDepSec(first.ride.from)
        else -> null
    }
}

private fun fallbackJourneyArrSec(journey: Journey): Long? {
    val last = journey.legsList.lastOrNull() ?: return null
    return when {
        last.hasWalk() && last.walk.arr != 0 -> Integer.toUnsignedLong(last.walk.arr)
        last.hasRide() && last.ride.hasTo() -> callExpectedArrSec(last.ride.to)
        else -> null
    }
}
