package app.omniroute.santiago.board

import app.omniroute.santiago.network.SharedHttp
import java.io.IOException
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.util.Locale
import java.util.concurrent.TimeUnit
import kante.v1.Formation
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject

// Port of the transport.opendata.ch fallbacks in apps/web/src/train-formation.ts (docs/train-formation.md,
// docs/external-services.md): the same public Train Formation Service by the engine's own trip id, and the public
// station board's per-class occupancy forecast for trains the engine has none for. Only public timetable identifiers
// (trip id, service date, station UIC, minute) are sent: no account, location or key.

// ------------------------------------------------------------------ /v1/formation answer

internal data class TripFormationCoach(
    val position: Int?,
    val sector: String?,
    val number: String?,
    val type: String?,
    val classes: Set<Int>,
    val offers: Set<String>,
    val closed: Boolean,
)

internal data class TripFormationDestination(
    val id: String?,
    val name: String?,
    val fromPosition: Int,
    val toPosition: Int,
)

internal data class TripFormationStop(
    val stationId: String?,
    val coaches: List<TripFormationCoach>,
    val destinations: List<TripFormationDestination>,
)

/** Why transport.opendata.ch has no coaches for a trip (null [stops] with one of these). */
internal enum class TripFormationMissing {
    NONE,
    UNKNOWN,
    OPERATOR,
    PENDING,
    FAILED,
}

internal data class TripFormationGot(
    val stops: List<TripFormationStop>? = null,
    val missing: TripFormationMissing? = null,
    val availableFrom: String? = null,
)

private fun JSONObject.optStringOrNull(key: String): String? =
    if (!has(key) || isNull(key)) null else opt(key)?.toString()?.takeIf { it.isNotEmpty() }

private fun JSONObject.optIntOrNull(key: String): Int? {
    if (!has(key) || isNull(key)) return null
    val v = opt(key)
    return when (v) {
        is Number -> v.toInt()
        is String -> v.toDoubleOrNull()?.toInt()
        else -> null
    }
}

private fun JSONArray?.objects(): List<JSONObject> {
    if (this == null) return emptyList()
    return (0 until length()).mapNotNull { optJSONObject(it) }
}

internal fun parseTripFormationStops(stops: JSONArray?): List<TripFormationStop> =
    stops.objects().map { s ->
        TripFormationStop(
            stationId = s.optJSONObject("station")?.optStringOrNull("id"),
            coaches =
                s.optJSONArray("coaches").objects().map { c ->
                    val classes = c.optJSONArray("classes")
                    val offers = c.optJSONArray("offers")
                    TripFormationCoach(
                        position = c.optIntOrNull("position"),
                        sector = c.optStringOrNull("sector"),
                        number = c.optStringOrNull("number"),
                        type = c.optStringOrNull("type"),
                        classes =
                            if (classes == null) emptySet()
                            else
                                (0 until classes.length())
                                    .mapNotNull {
                                        (classes.opt(it) as? Number)?.toInt() ?: classes.optString(it).toIntOrNull()
                                    }
                                    .toSet(),
                        offers =
                            if (offers == null) emptySet()
                            else (0 until offers.length()).map { offers.optString(it) }.toSet(),
                        closed = c.optBoolean("closed", false),
                    )
                },
            destinations =
                s.optJSONArray("destinations").objects().map { d ->
                    TripFormationDestination(
                        id = d.optStringOrNull("id"),
                        name = d.optStringOrNull("name"),
                        fromPosition = d.optIntOrNull("fromPosition") ?: 0,
                        toPosition = d.optIntOrNull("toPosition") ?: 0,
                    )
                },
        )
    }

/** Reads a `/v1/formation` HTTP answer as `tripFormationOf` in apps/web/src/train-formation.ts does. */
internal fun readTripFormationAnswer(status: Int, body: String?): TripFormationGot {
    val root = if (status == 200 && body != null) runCatching { JSONObject(body) }.getOrNull() else null
    if (root == null) {
        return TripFormationGot(missing = if (status == 404) TripFormationMissing.NONE else TripFormationMissing.FAILED)
    }
    val stops = parseTripFormationStops(root.optJSONArray("stops"))
    return when (root.optStringOrNull("status")) {
        "available" ->
            if (stops.isNotEmpty()) TripFormationGot(stops = stops)
            else TripFormationGot(missing = TripFormationMissing.NONE)
        "pending" ->
            TripFormationGot(
                missing = TripFormationMissing.PENDING,
                availableFrom = root.optStringOrNull("availableFrom"),
            )
        "unsupported" -> TripFormationGot(missing = TripFormationMissing.OPERATOR)
        "unknown" -> TripFormationGot(missing = TripFormationMissing.UNKNOWN)
        "none" -> TripFormationGot(missing = TripFormationMissing.NONE)
        else -> TripFormationGot(missing = TripFormationMissing.FAILED)
    }
}

private val TRIP_KIND: Map<String, CoachKind> =
    mapOf(
        "coach" to CoachKind.COACH,
        "family" to CoachKind.COACH,
        "restaurant" to CoachKind.RESTAURANT,
        "couchette" to CoachKind.SLEEPER,
        "sleeper" to CoachKind.SLEEPER,
        "baggage" to CoachKind.LUGGAGE,
        "locomotive" to CoachKind.LOCO,
    )
private val COACH_OR_FAMILY = Regex("^(coach|family)$")

/**
 * The coaches standing at stop [uic] in a `/v1/formation` answer (port of `parseTripFormation`): null when the answer
 * lacks the stop. A coach is the same at every stop by its number; one without a number by its place here.
 */
internal fun parseTripFormation(
    stops: List<TripFormationStop>?,
    uic: String,
    toUic: String? = null,
): List<TrainCoach>? {
    if (stops == null) return null
    fun at(u: String) = stops.firstOrNull { it.stationId == u }
    val here = at(uic)
    if (here == null || here.coaches.isEmpty()) return null
    val there = toUic?.let(::at)
    fun idOf(c: TripFormationCoach, u: String = uic): String =
        if (!c.number.isNullOrEmpty()) "no:${c.number}" else "pos:${c.position}@$u"
    val thereIds = there?.coaches?.filter { it.type != "parked" }?.map { idOf(it, toUic!!) }?.toSet()
    val goals = here.destinations
    val out = mutableListOf<TrainCoach>()
    for (c in here.coaches) {
        val pos = c.position?.takeIf { it != 0 } ?: (out.size + 1)
        val type = c.type.orEmpty()
        val kind =
            (if (c.classes.isNotEmpty() || !COACH_OR_FAMILY.matches(type)) TRIP_KIND[type] else null) ?: CoachKind.OTHER
        val goal = if (goals.size > 1) goals.firstOrNull { it.fromPosition <= pos && pos <= it.toPosition } else null
        val n = c.number?.toDoubleOrNull()
        val id = idOf(c)
        val reaches: Boolean? =
            when {
                toUic != null && goal != null && goal.id == toUic -> true
                thereIds == null -> null
                id in thereIds -> true
                id.startsWith("pos:") -> if (goals.size > 1) null else true
                else -> false
            }
        out.add(
            TrainCoach(
                pos = pos,
                number = n?.takeIf { it > 0 && it.isFinite() }?.toInt(),
                id = id,
                sectors = sectorList(c.sector),
                travelClass =
                    when {
                        1 in c.classes && 2 in c.classes -> 12
                        1 in c.classes -> 1
                        2 in c.classes -> 2
                        else -> null
                    },
                kind = kind,
                lengthM = if (kind == CoachKind.LOCO) 18.5f else 26.5f,
                closed = c.closed || type == "parked",
                declassed = false,
                wheelchair = "wheelchair" in c.offers,
                bike = "bicycle" in c.offers || "bicycleReservation" in c.offers,
                stroller = "stroller" in c.offers,
                family = type == "family" || "family" in c.offers,
                business = "business" in c.offers,
                lowFloor = "lowFloor" in c.offers,
                goesTo = goal?.name,
                reaches = reaches,
            ),
        )
    }
    val normalized = if (toUic != null && out.none { it.reaches == true }) out.map { it.copy(reaches = null) } else out
    return normalized.sortedBy { it.pos }
}

/** Every stop UIC a `/v1/formation` answer has coaches at. */
internal fun tripFormationStopUics(stops: List<TripFormationStop>?): Set<String> =
    stops.orEmpty().filter { it.coaches.isNotEmpty() }.mapNotNull { it.stationId }.toCollection(linkedSetOf())

private fun parseIsoMs(iso: String): Long? =
    try {
        OffsetDateTime.parse(iso).toInstant().toEpochMilli()
    } catch (_: DateTimeParseException) {
        try {
            OffsetDateTime.parse(iso, DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ssZ", Locale.ROOT))
                .toInstant()
                .toEpochMilli()
        } catch (_: DateTimeParseException) {
            runCatching { Instant.parse(iso).toEpochMilli() }.getOrNull()
        }
    }

/**
 * When a not-yet-published coach order is due (port of `publishedFrom`): three hours before departure. The service has
 * been sending the start plus three hours; a time later than that is read six hours earlier, else dropped. Returns
 * epoch ms, or null when unknown / implausible.
 */
internal fun publishedFromMs(iso: String?, depSec: Long?): Long? {
    val at = iso?.let(::parseIsoMs) ?: return null
    if (depSec == null) return at
    val latest = depSec * 1000L - 3 * 3_600_000L + 600_000L
    if (at <= latest) return at
    val back = at - 6 * 3_600_000L
    return if (back <= latest) back else null
}

// ------------------------------------------------------------------ choosing a source (formationFor)

/**
 * Combines the engine's outcome with transport.opendata.ch's (port of `formationFor`). [alt] is asked only when the
 * engine has no formation with [uic]; pass null if it was not asked.
 */
internal fun needsTripFormationFallback(engine: FormationLoadState, uic: String?): Boolean {
    val f = (engine as? FormationLoadState.Loaded)?.formation ?: return true
    if (uic.isNullOrBlank()) return false
    return f.vehiclesList.none { v -> v.stopsList.any { it.uic == uic } }
}

internal fun combineFormationSources(
    engine: FormationLoadState,
    alt: TripFormationGot?,
    depSec: Long? = null,
): FormationLoadState {
    if (alt == null) return engine
    if (alt.stops != null) return FormationLoadState.Loaded(Formation.getDefaultInstance(), tripStops = alt.stops)
    if (engine is FormationLoadState.Loaded) return engine
    val got = (engine as? FormationLoadState.Unavailable)?.reason ?: FormationMissing.NONE
    return when (alt.missing) {
        TripFormationMissing.PENDING ->
            FormationLoadState.Unavailable(
                FormationMissing.PENDING,
                availableFromMs = publishedFromMs(alt.availableFrom, depSec),
            )
        TripFormationMissing.NONE -> FormationLoadState.Unavailable(FormationMissing.NONE)
        TripFormationMissing.UNKNOWN ->
            FormationLoadState.Unavailable(
                if (got == FormationMissing.FAILED) FormationMissing.FAILED else FormationMissing.NONE,
            )
        TripFormationMissing.FAILED ->
            FormationLoadState.Unavailable(
                if (got == FormationMissing.NONE || got == FormationMissing.FAILED || got == FormationMissing.NO_KEY) {
                    FormationMissing.FAILED
                } else {
                    got
                },
            )
        TripFormationMissing.OPERATOR,
        null ->
            FormationLoadState.Unavailable(
                if (got == FormationMissing.FAILED || got == FormationMissing.NONE) got else FormationMissing.OPERATOR,
            )
    }
}

/** Coach placement at [uic] from whichever source [state] carries (engine formation or the trip's own). */
internal fun stopFormationFor(
    state: FormationLoadState,
    uic: String?,
    fallbackSectors: String?,
    toUic: String? = null,
    arriving: Boolean = false,
): StopFormationView {
    val loaded = state as? FormationLoadState.Loaded
    val upstream = (state as? FormationLoadState.Unavailable)?.reason
    val tripStops =
        loaded?.tripStops
            ?: return extractStopFormation(loaded?.formation, uic, fallbackSectors, toUic, arriving, upstream)
    // (the trip's answer lists coaches leaving a stop; at the alighting end only the coaches there)
    val parsed = if (!uic.isNullOrBlank()) parseTripFormation(tripStops, uic, if (arriving) null else toUic) else null
    if (parsed == null) {
        return StopFormationView(null, null, sectorList(fallbackSectors), FormationMissing.NONE)
    }
    val fromCoaches = parsed.flatMap { it.sectors }.distinct().sorted()
    return if (fromCoaches.isEmpty()) {
        StopFormationView(null, parsed, sectorList(fallbackSectors), FormationMissing.UNPLACED)
    } else {
        StopFormationView(parsed, null, fromCoaches, null)
    }
}

/** Stop UICs the formation in [state] places coaches at. */
internal fun formationStateStopUics(state: FormationLoadState): Set<String> {
    val loaded = state as? FormationLoadState.Loaded ?: return emptySet()
    return loaded.tripStops?.let(::tripFormationStopUics) ?: formationStopUics(loaded.formation)
}

// ------------------------------------------------------------------ occupancy from the public station board

internal data class StationboardEntry(
    val name: String?,
    val number: String?,
    val category: String?,
    val departureMs: Long?,
    val platform: String?,
    val capacity1st: Int?,
    val capacity2nd: Int?,
)

internal fun parseStationboard(body: String?): List<StationboardEntry>? {
    val root = body?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return null
    val board = root.optJSONArray("stationboard") ?: return null
    return board.objects().map { j ->
        val stop = j.optJSONObject("stop")
        val prognosis = stop?.optJSONObject("prognosis")
        StationboardEntry(
            name = j.optStringOrNull("name"),
            number = j.optStringOrNull("number"),
            category = j.optStringOrNull("category"),
            departureMs = stop?.optStringOrNull("departure")?.let(::parseIsoMs),
            platform = stop?.optStringOrNull("platform"),
            capacity1st = prognosis?.optIntOrNull("capacity1st") ?: j.optIntOrNull("capacity1st"),
            capacity2nd = prognosis?.optIntOrNull("capacity2nd") ?: j.optIntOrNull("capacity2nd"),
        )
    }
}

private fun crowdLevel(v: Int?): OccupancyLevel =
    when (v) {
        1 -> OccupancyLevel.OCCUPANCY_LEVEL_LOW
        2 -> OccupancyLevel.OCCUPANCY_LEVEL_MEDIUM
        3 -> OccupancyLevel.OCCUPANCY_LEVEL_HIGH
        else -> OccupancyLevel.OCCUPANCY_LEVEL_UNSPECIFIED
    }

private val PLATFORM_DIGITS = Regex("[^0-9].*$")

/**
 * The station-board forecast for one train (port of `crowdAt`'s match): by train number within 3 min, else (no number,
 * same line) the same category+number at the same minute from the same platform digits. null: no forecast.
 */
internal fun matchStationboardOccupancy(
    board: List<StationboardEntry>,
    trainNumber: String?,
    depSec: Long,
    lineLabel: String?,
    platformRef: String?,
    sameLine: Boolean = true,
): Occupancy? {
    val num = trainNumber?.trim()?.toDoubleOrNull()?.takeIf { it > 0 }
    fun near(e: StationboardEntry, s: Long) =
        e.departureMs != null && kotlin.math.abs(e.departureMs / 1000L - depSec) < s
    fun plat(raw: String?) = raw.orEmpty().replace(PLATFORM_DIGITS, "")
    val hit =
        if (num != null) {
            board.firstOrNull { it.name?.toDoubleOrNull() == num && near(it, 180) }
        } else if (sameLine && !lineLabel.isNullOrBlank()) {
            val ref = plat(platformRef)
            board.firstOrNull {
                near(it, 60) &&
                    "${it.category.orEmpty()}${it.number.orEmpty()}" == lineLabel &&
                    plat(it.platform).isNotEmpty() &&
                    plat(it.platform) == ref
            }
        } else {
            null
        }
    hit ?: return null
    val first = crowdLevel(hit.capacity1st)
    val second = crowdLevel(hit.capacity2nd)
    if (first == OccupancyLevel.OCCUPANCY_LEVEL_UNSPECIFIED && second == OccupancyLevel.OCCUPANCY_LEVEL_UNSPECIFIED)
        return null
    return Occupancy.newBuilder().setFirst(first).setSecond(second).build()
}

private val SWISS_MINUTE: DateTimeFormatter =
    DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", Locale.ROOT).withZone(ZoneId.of("Europe/Zurich"))

/** "2026-11-24 14:31" in Swiss time, as the station board is asked (one minute before departure). */
internal fun swissMinute(epochSec: Long): String = SWISS_MINUTE.format(Instant.ofEpochSecond(epochSec))

// ------------------------------------------------------------------ network (public, keyless)

/** Public transport.opendata.ch reads. Tests pass a fake; [OpendataTrainSource] is the real one. */
internal interface PublicTrainSource {
    suspend fun tripFormation(tripId: String, serviceDate: String): TripFormationGot

    /** null when the board could not be asked (no answer). */
    suspend fun stationboard(uic: String, depSec: Long): List<StationboardEntry>?
}

internal class OpendataTrainSource(
    baseUrl: String = "https://transport.opendata.ch/v1/",
    http: OkHttpClient = SharedHttp.client,
) : PublicTrainSource {
    private val base: HttpUrl = baseUrl.trimEnd('/').plus('/').toHttpUrl()
    private val client =
        http.newBuilder().cookieJar(CookieJar.NO_COOKIES).cache(null).callTimeout(8, TimeUnit.SECONDS).build()

    private suspend fun get(url: HttpUrl): Pair<Int, String?> = suspendCancellableCoroutine { cont ->
        val call = client.newCall(Request.Builder().url(url).header("Accept", "application/json").build())
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resume(0 to null)
                }

                override fun onResponse(call: Call, response: Response) {
                    val result = response.use { it.code to runCatching { it.body?.string() }.getOrNull() }
                    if (cont.isActive) cont.resume(result)
                }
            },
        )
    }

    override suspend fun tripFormation(tripId: String, serviceDate: String): TripFormationGot {
        val url =
            base
                .newBuilder()
                .addPathSegment("formation")
                .addQueryParameter("id", tripId)
                .addQueryParameter("date", serviceDate)
                .build()
        val (status, body) = get(url)
        return readTripFormationAnswer(status, body)
    }

    override suspend fun stationboard(uic: String, depSec: Long): List<StationboardEntry>? {
        val url =
            base
                .newBuilder()
                .addPathSegment("stationboard")
                .addQueryParameter("id", uic)
                .addQueryParameter("datetime", swissMinute(depSec - 60))
                .addQueryParameter("limit", "40")
                .addQueryParameter("transportations[]", "train")
                .build()
        val (status, body) = get(url)
        return if (status == 200) parseStationboard(body) else null
    }
}

// ------------------------------------------------------------------ for the station view

/**
 * What the station 3D view needs to place a train at a platform: the coaches in order with their sectors, the
 * recommended ones for the traveller, and the sectors to walk to. Pure data, no source details.
 */
data class BoardingCoaches(
    val stationUic: String?,
    val platformLabel: String,
    /** Sectors the train occupies (from coaches, else the timetable's "7A-D"). */
    val sectors: List<String>,
    /** Sector letters of the recommended coaches, sorted; empty when none is recommended. */
    val pickSectors: List<String>,
    /** Coaches front to back: number (or null), class 1/2/12/null, sectors, whether recommended. */
    val coaches: List<BoardingCoach>,
    /** Coach order known, platform sectors not. */
    val unplaced: Boolean,
)

data class BoardingCoach(
    val number: Int?,
    val travelClass: Int?,
    val sectors: List<String>,
    val recommended: Boolean,
    val wheelchair: Boolean,
    val bike: Boolean,
    val closed: Boolean,
    val kind: CoachKind = CoachKind.COACH,
    val lengthM: Float = 0f,
    val declassed: Boolean = false,
    val family: Boolean = false,
)

internal fun boardingCoachesOf(
    view: StopFormationView,
    stationUic: String?,
    platformLabel: String,
    travelClass: Int,
    wheelchair: Boolean,
): BoardingCoaches {
    val list = view.coaches ?: view.unplacedCoaches.orEmpty()
    val picks = if (view.coaches != null) coachesFor(view.coaches, travelClass, wheelchair).picks else emptySet()
    return BoardingCoaches(
        stationUic = stationUic,
        platformLabel = platformLabel,
        sectors = view.sectors,
        pickSectors = picks.flatMap { list[it].sectors }.distinct().sorted(),
        coaches =
            list.mapIndexed { i, c ->
                BoardingCoach(
                    c.number,
                    c.travelClass,
                    c.sectors,
                    i in picks,
                    c.wheelchair,
                    c.bike,
                    c.closed,
                    c.kind,
                    c.lengthM,
                    c.declassed,
                    c.family,
                )
            },
        unplaced = view.coaches == null && view.unplacedCoaches != null,
    )
}

/** The call in [calls] matching an external platform/station hint (quay id, sloid, station id or UIC). */
internal fun callSeqForHint(trip: kante.v1.Trip, hint: String?): Int? {
    val h = hint?.trim().orEmpty()
    if (h.isEmpty()) return null
    val calls = trip.callsList.filterNot { it.skipped }
    calls
        .firstOrNull { it.hasQuay() && (it.quay.id == h || it.quay.sloid == h) }
        ?.let {
            return it.seq
        }
    val uic = uicOf(h, h)
    return calls
        .firstOrNull { c ->
            c.hasQuay() && (c.quay.stationId == h || (uic != null && uicOf(c.quay.stationId, c.quay.sloid) == uic))
        }
        ?.seq
}

// ------------------------------------------------------------------ loading with the fallback

/** Kept answers of the public source: a failure is not kept, `pending` 5 s, the rest three minutes (`keepFor`). */
internal class PublicAnswerCache<T>(private val maxEntries: Int = 64) {
    private data class Entry<T>(val value: T, val untilMs: Long)

    private val entries = LinkedHashMap<String, Entry<T>>()

    @Synchronized
    fun get(key: String, nowMs: Long): T? {
        val e = entries[key] ?: return null
        if (nowMs >= e.untilMs) {
            entries.remove(key)
            return null
        }
        return e.value
    }

    @Synchronized
    fun put(key: String, value: T, keepMs: Long, nowMs: Long) {
        if (keepMs <= 0) {
            entries.remove(key)
            return
        }
        if (entries.size >= maxEntries && !entries.containsKey(key))
            entries.keys.firstOrNull()?.let { entries.remove(it) }
        entries[key] = Entry(value, nowMs + keepMs)
    }

    @Synchronized
    fun invalidate(key: String) {
        entries.remove(key)
    }
}

internal fun tripFormationKeepMs(got: TripFormationGot): Long =
    when (got.missing) {
        TripFormationMissing.FAILED -> 0L
        TripFormationMissing.PENDING -> 5_000L
        else -> FORMATION_CACHE_TTL_MS
    }

internal object SharedPublicCaches {
    val tripFormations = PublicAnswerCache<TripFormationGot>()
    val crowds = PublicAnswerCache<Occupancy>()
    val noCrowd = PublicAnswerCache<Boolean>()
}

/**
 * The engine's formation ([loadFormationWithRetries]), else the trip's own from [publicSource] when the engine has none
 * with [uic] (port of `formationFor`). Intermediate engine outcomes are not shown while the fallback is asked.
 */
internal suspend fun loadFormationWithFallback(
    dataSource: BoardDataSource,
    operator: String?,
    serviceDate: String,
    trainNumber: String?,
    tripId: String?,
    uic: String?,
    depSec: Long?,
    publicSource: PublicTrainSource?,
    forceRefresh: Boolean = false,
    cache: FormationCache = SharedFormationCache.instance,
    tripCache: PublicAnswerCache<TripFormationGot> = SharedPublicCaches.tripFormations,
    retryDelaysMs: LongArray = FORMATION_RETRY_DELAYS_MS,
    clockMs: () -> Long = { System.currentTimeMillis() },
    delayFn: (suspend (Long) -> Unit)? = null,
    onState: (FormationLoadState) -> Unit,
): FormationLoadState {
    val canFallBack = publicSource != null && !tripId.isNullOrBlank() && serviceDate.isNotBlank()
    val engine =
        loadFormationWithRetries(
            dataSource = dataSource,
            operator = operator,
            serviceDate = serviceDate,
            trainNumber = trainNumber,
            forceRefresh = forceRefresh,
            cache = cache,
            retryDelaysMs = retryDelaysMs,
            clockMs = clockMs,
            delayFn = delayFn,
            onState = { if (!canFallBack || it is FormationLoadState.Loading) onState(it) },
        )
    if (!canFallBack || !needsTripFormationFallback(engine, uic)) {
        if (canFallBack) onState(engine)
        return engine
    }
    val key = "$tripId|$serviceDate"
    if (forceRefresh) tripCache.invalidate(key)
    val alt =
        tripCache.get(key, clockMs())
            ?: run {
                onState(FormationLoadState.Loading(retrying = false))
                val got =
                    try {
                        publicSource!!.tripFormation(tripId!!, serviceDate)
                    } catch (ce: kotlinx.coroutines.CancellationException) {
                        throw ce
                    } catch (_: Throwable) {
                        TripFormationGot(missing = TripFormationMissing.FAILED)
                    }
                tripCache.put(key, got, tripFormationKeepMs(got), clockMs())
                got
            }
    val combined = combineFormationSources(engine, alt, depSec)
    onState(combined)
    return combined
}

/**
 * The public station board's forecast for a train with no engine occupancy (port of `crowdAt`). null: none, or the
 * board could not be asked (a failure is not kept, so it is asked again next time).
 */
internal suspend fun loadStationboardOccupancy(
    publicSource: PublicTrainSource,
    uic: String,
    depSec: Long,
    trainNumber: String?,
    lineLabel: String?,
    platformRef: String?,
    crowdCache: PublicAnswerCache<Occupancy> = SharedPublicCaches.crowds,
    noneCache: PublicAnswerCache<Boolean> = SharedPublicCaches.noCrowd,
    clockMs: () -> Long = { System.currentTimeMillis() },
): Occupancy? =
    loadStationboardCrowd(
            publicSource,
            uic,
            depSec,
            trainNumber,
            lineLabel,
            platformRef,
            crowdCache,
            noneCache,
            clockMs,
        )
        .occupancy

/** A station-board forecast, or why there is none: [failed] the board could not be asked (try again), else none. */
internal data class StationboardCrowd(val occupancy: Occupancy?, val failed: Boolean)

/** [loadStationboardOccupancy] that tells a failed ask (`crowdFailed` on the web) from no forecast for the train. */
internal suspend fun loadStationboardCrowd(
    publicSource: PublicTrainSource,
    uic: String,
    depSec: Long,
    trainNumber: String?,
    lineLabel: String?,
    platformRef: String?,
    crowdCache: PublicAnswerCache<Occupancy> = SharedPublicCaches.crowds,
    noneCache: PublicAnswerCache<Boolean> = SharedPublicCaches.noCrowd,
    clockMs: () -> Long = { System.currentTimeMillis() },
): StationboardCrowd {
    val key = "$uic|$depSec|${trainNumber.orEmpty()}|${lineLabel.orEmpty()}"
    val now = clockMs()
    crowdCache.get(key, now)?.let {
        return StationboardCrowd(it, failed = false)
    }
    if (noneCache.get(key, now) == true) return StationboardCrowd(null, failed = false)
    val board =
        try {
            publicSource.stationboard(uic, depSec)
        } catch (ce: kotlinx.coroutines.CancellationException) {
            throw ce
        } catch (_: Throwable) {
            null
        } ?: return StationboardCrowd(null, failed = true)
    val hit = matchStationboardOccupancy(board, trainNumber, depSec, lineLabel, platformRef)
    if (hit != null) crowdCache.put(key, hit, FORMATION_CACHE_TTL_MS, clockMs())
    else noneCache.put(key, true, FORMATION_CACHE_TTL_MS, clockMs())
    return StationboardCrowd(hit, failed = false)
}
