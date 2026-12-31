package app.omniroute.santiago.board

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import kante.v1.Formation
import kante.v1.FormationRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject

enum class CoachKind {
    COACH,
    LOCO,
    RESTAURANT,
    SLEEPER,
    LUGGAGE,
    OTHER,
}

internal data class TrainCoach(
    /** Position in formation order (1-based; locomotives count). */
    val pos: Int,
    /** Reservation coach number on the car, or null when unnumbered. */
    val number: Int?,
    /** Stable vehicle identifier across stops (EVN or position fallback). */
    val id: String,
    /** Sorted platform sector letters where this coach stands at the selected stop. */
    val sectors: List<String>,
    /** 1, 2, 12 (both), or null (no passenger class: loco, luggage, classless). */
    val travelClass: Int?,
    val kind: CoachKind,
    val lengthM: Float,
    val closed: Boolean,
    val declassed: Boolean,
    val wheelchair: Boolean,
    val bike: Boolean,
    val stroller: Boolean,
    val family: Boolean,
    val business: Boolean,
    val lowFloor: Boolean,
    /** Destination of this portion when the train splits along the way, else null. */
    val goesTo: String?,
    /** Whether this coach reaches the target stop (null when unknown or no destination specified). */
    val reaches: Boolean?,
)

internal enum class FormationMissing {
    OPERATOR,
    NO_KEY,
    NONE,
    UNPLACED,
    FAILED,
}

internal enum class CoachPickMissing {
    PORTION,
    CLASS,
    WHEELCHAIR,
}

internal data class CoachPickResult(
    val picks: Set<Int>,
    val missing: CoachPickMissing?,
)

internal data class StopFormationView(
    val coaches: List<TrainCoach>?,
    val unplacedCoaches: List<TrainCoach>?,
    val sectors: List<String>,
    val missing: FormationMissing?,
)

internal fun formationRule(name: String, value: Any): Any? =
    Rules.ask(RuleName.FORMATION, JSONObject().put(name, value))

internal fun evuOf(operator: String?): String? = formationRule("evu", operator.orEmpty()) as? String

private fun JSONArray.strings(): List<String> = List(length()) { getString(it) }

internal fun sectorList(raw: String?): List<String> =
    (formationRule("sectors", raw.orEmpty()) as? JSONArray)?.strings().orEmpty()

internal fun Formation.json(): JSONObject {
    val stops = stopsList.map { stop ->
        val goals =
            stop.goalsList.map { goal ->
                JSONObject()
                    .put("fromPosition", goal.fromPosition)
                    .put("toPosition", goal.toPosition)
                    .put("destination", goal.destination)
            }
        JSONObject().put("uic", stop.uic).put("goals", JSONArray(goals))
    }
    val vehicles = vehiclesList.map { v ->
        val calls = v.stopsList.map { JSONObject().put("uic", it.uic).put("sectors", it.sectors) }
        JSONObject()
            .put("position", v.position.toUInt().toLong())
            .put("number", v.number.toUInt().toLong())
            .put("typeCode", v.typeCode)
            .put("evn", v.evn)
            .put("stops", JSONArray(calls))
            .put("fromUic", v.fromUic)
            .put("toUic", v.toUic)
            .put("lengthM", v.lengthM.takeIf { it.isFinite() })
            .put("seatsFirst", v.seatsFirst.toUInt().toLong())
            .put("seatsSecond", v.seatsSecond.toUInt().toLong())
            .put("restaurantPlaces", v.restaurantPlaces.toUInt().toLong())
            .put("beds", v.beds.toUInt().toLong())
            .put("bikePlatform", v.bikePlatform)
            .put("bikeHooks", v.bikeHooks.toUInt().toLong())
            .put("lowFloor", v.lowFloor)
            .put("closed", v.closed)
            .put("status", v.status)
            .put("wheelchairSpaces", v.wheelchairSpaces.toUInt().toLong())
            .put("wheelchair", v.wheelchair)
            .put("bike", v.bike)
            .put("stroller", v.stroller)
            .put("family", v.family)
            .put("business", v.business)
            .put("shortKind", v.shortKind)
    }
    return JSONObject().put("stops", JSONArray(stops)).put("vehicles", JSONArray(vehicles))
}

private fun JSONObject.coach() =
    TrainCoach(
        pos = getInt("pos"),
        number = if (isNull("number")) null else getInt("number"),
        id = getString("id"),
        sectors = getJSONArray("sectors").strings(),
        travelClass = if (isNull("cls")) null else getInt("cls"),
        kind = CoachKind.valueOf(getString("kind").uppercase()),
        lengthM = getDouble("len").toFloat(),
        closed = getBoolean("closed"),
        declassed = getBoolean("declassed"),
        wheelchair = getBoolean("wheelchair"),
        bike = getBoolean("bike"),
        stroller = getBoolean("stroller"),
        family = getBoolean("family"),
        business = getBoolean("business"),
        lowFloor = getBoolean("lowFloor"),
        goesTo = if (isNull("goesTo")) null else getString("goesTo"),
        reaches = if (isNull("reaches")) null else getBoolean("reaches"),
    )

internal fun parseFormation(
    formation: Formation?,
    uic: String,
    toUic: String? = null,
    arriving: Boolean = false,
): List<TrainCoach>? {
    val at = extractStopFormation(formation, uic, null, toUic, arriving)
    return at.coaches ?: at.unplacedCoaches
}

internal fun extractStopFormation(
    formation: Formation?,
    uic: String?,
    fallbackSectors: String?,
    toUic: String? = null,
    arriving: Boolean = false,
    upstreamMissing: FormationMissing? = null,
    section: String? = null,
): StopFormationView {
    val at =
        if (formation != null && !uic.isNullOrBlank()) {
            val query =
                JSONObject().put("uic", uic).put("toUic", toUic).put("arriving", arriving).put("section", section)
            query.put("formation", formation.json())
            formationRule("at", query) as? JSONObject
        } else null
    if (at == null) {
        val reason = if (formation != null) FormationMissing.NONE else upstreamMissing ?: FormationMissing.NONE
        return StopFormationView(null, null, sectorList(fallbackSectors), reason)
    }
    val list = at.getJSONArray("coaches")
    val coaches = List(list.length()) { list.getJSONObject(it).coach() }
    val sectors = at.getJSONArray("sectors").strings()
    return if (sectors.isEmpty()) {
        StopFormationView(null, coaches, sectorList(fallbackSectors), FormationMissing.UNPLACED)
    } else StopFormationView(coaches, null, sectors, null)
}

internal fun coachesFor(
    coaches: List<TrainCoach>,
    travelClass: Int,
    wheelchair: Boolean,
): CoachPickResult {
    val cars = coaches.map { c ->
        JSONObject()
            .put("id", c.id)
            .put("kind", c.kind.name.lowercase())
            .put("cls", c.travelClass)
            .put("sectors", JSONArray(c.sectors))
            .put("closed", c.closed)
            .put("wheelchair", c.wheelchair)
            .put("declassed", c.declassed)
            .put("goesTo", c.goesTo)
            .put("reaches", c.reaches)
    }
    val request = JSONObject().put("coaches", JSONArray(cars)).put("cls", travelClass).put("wheelchair", wheelchair)
    val result = formationRule("picks", request) as? JSONObject ?: return CoachPickResult(emptySet(), null)
    val indices = result.getJSONArray("picks")
    val missing =
        if (result.isNull("missing")) null else CoachPickMissing.valueOf(result.getString("missing").uppercase())
    return CoachPickResult(List(indices.length()) { indices.getInt(it) }.toSet(), missing)
}

internal fun formationStopUics(formation: Formation?): Set<String> {
    if (formation == null) return emptySet()
    val set = linkedSetOf<String>()
    formation.stopsList.forEach { if (it.uic.isNotEmpty()) set.add(it.uic) }
    formation.vehiclesList.forEach { v ->
        v.stopsList.forEach { if (it.uic.isNotEmpty()) set.add(it.uic) }
    }
    return set
}

internal fun stopFormationFor(
    state: FormationLoadState,
    uic: String?,
    fallbackSectors: String?,
    toUic: String? = null,
    arriving: Boolean = false,
    section: String? = null,
): StopFormationView {
    val loaded = state as? FormationLoadState.Loaded
    return extractStopFormation(
        loaded?.formation,
        uic,
        fallbackSectors,
        if (arriving) null else toUic,
        arriving,
        (state as? FormationLoadState.Unavailable)?.reason,
        if (arriving) null else section,
    )
}

/** Stop UICs the formation in [state] places coaches at. */
internal fun formationStateStopUics(state: FormationLoadState): Set<String> {
    val loaded = state as? FormationLoadState.Loaded ?: return emptySet()
    return formationStopUics(loaded.formation)
}

internal val FORMATION_RETRY_DELAYS_MS: LongArray = longArrayOf(2_000L, 6_000L, 15_000L, 40_000L)
internal const val FORMATION_CACHE_TTL_MS: Long = 180_000L

internal sealed interface FormationLoadState {
    data object Idle : FormationLoadState

    data class Loading(val retrying: Boolean = false) : FormationLoadState

    data class Loaded(val formation: Formation) : FormationLoadState

    data class Unavailable(val reason: FormationMissing) : FormationLoadState
}

internal class FormationCache(
    private val ttlMs: Long = FORMATION_CACHE_TTL_MS,
    private val maxEntries: Int = 64,
) {
    private data class Entry(val state: FormationLoadState, val atMs: Long)

    private val entries = LinkedHashMap<String, Entry>()

    @Synchronized
    fun get(key: String, nowMs: Long): FormationLoadState? {
        val entry = entries[key] ?: return null
        if (nowMs - entry.atMs >= ttlMs) {
            entries.remove(key)
            return null
        }
        return entry.state
    }

    @Synchronized
    fun put(key: String, state: FormationLoadState, nowMs: Long) {
        if (state is FormationLoadState.Unavailable && state.reason == FormationMissing.FAILED) {
            entries.remove(key)
            return
        }
        if (entries.size >= maxEntries && !entries.containsKey(key)) {
            val oldest = entries.keys.firstOrNull()
            if (oldest != null) entries.remove(oldest)
        }
        entries[key] = Entry(state, nowMs)
    }

    @Synchronized
    fun invalidate(key: String) {
        entries.remove(key)
    }
}

internal object SharedFormationCache {
    val instance: FormationCache = FormationCache()
}

/**
 * Loads a train's formation from [dataSource] with 3-minute caching and the web boarding strip's transient retry
 * schedule (`2s, 6s, 15s, 40s`), emitting state updates via [onState].
 */
internal suspend fun loadFormationWithRetries(
    dataSource: BoardDataSource,
    operator: String?,
    serviceDate: String,
    trainNumber: String?,
    forceRefresh: Boolean = false,
    cache: FormationCache = SharedFormationCache.instance,
    retryDelaysMs: LongArray = FORMATION_RETRY_DELAYS_MS,
    clockMs: () -> Long = { System.currentTimeMillis() },
    delayFn: (suspend (Long) -> Unit)? = null,
    onState: (FormationLoadState) -> Unit,
): FormationLoadState {
    val evu = evuOf(operator)
    val cleanNumber =
        trainNumber?.trim().orEmpty().let { raw ->
            raw.toIntOrNull()?.takeIf { it > 0 }?.toString() ?: raw
        }
    if (evu == null || cleanNumber.isEmpty() || serviceDate.isBlank()) {
        val unavailable = FormationLoadState.Unavailable(FormationMissing.OPERATOR)
        onState(unavailable)
        return unavailable
    }

    val cacheKey = "$evu|$serviceDate|$cleanNumber"
    if (forceRefresh && !dataSource.localOnly) {
        cache.invalidate(cacheKey)
    } else {
        cache.get(cacheKey, clockMs())?.let { cached ->
            onState(cached)
            return cached
        }
    }

    // A private trip can reuse a cached formation. A cache miss must not trigger a request
    // or suppress a later lookup for a public journey.
    if (dataSource.localOnly) {
        val unavailable = FormationLoadState.Unavailable(FormationMissing.NONE)
        onState(unavailable)
        return unavailable
    }

    val request = FormationRequest.newBuilder().setEvu(evu).setDate(serviceDate).setTrain(cleanNumber).build()

    var attempt = 0
    while (true) {
        onState(FormationLoadState.Loading(retrying = attempt > 0))
        val outcome =
            try {
                val formation = dataSource.getFormation(request)
                if (formation.vehiclesList.isEmpty()) {
                    FormationLoadState.Unavailable(FormationMissing.NONE)
                } else {
                    FormationLoadState.Loaded(formation)
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (t: Throwable) {
                val missing =
                    when (classifyRpcFailure(t)) {
                        RpcFailureKind.NO_KEY -> FormationMissing.NO_KEY
                        RpcFailureKind.NOT_FOUND -> FormationMissing.NONE
                        RpcFailureKind.TRANSIENT -> FormationMissing.FAILED
                    }
                FormationLoadState.Unavailable(missing)
            }

        val isTransientFailure = outcome is FormationLoadState.Unavailable && outcome.reason == FormationMissing.FAILED
        if (!isTransientFailure || attempt >= retryDelaysMs.size) {
            cache.put(cacheKey, outcome, clockMs())
            onState(outcome)
            return outcome
        }

        // Wait before next automatic retry while keeping UI aware we're retrying.
        onState(FormationLoadState.Loading(retrying = true))
        if (delayFn == null) delay(retryDelaysMs[attempt]) else delayFn(retryDelaysMs[attempt])
        attempt++
    }
}
