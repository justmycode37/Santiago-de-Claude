package app.omniroute.santiago.board

import java.util.Locale
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.FormationVehicle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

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
    /**
     * Coach order not published yet (transport.opendata.ch `pending`); see
     * [FormationLoadState.Unavailable.availableFromMs].
     */
    PENDING,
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

// Matches apps/web/src/train-formation.ts EVU mapping. Austrian ÖBB is excluded BEFORE SBB
// because both names contain "Bundesbahnen".
private val EVU_PATTERNS: List<Pair<Regex, String?>> =
    listOf(
        Regex("Oensingen|\\bOeBB\\b") to "OeBB",
        Regex("[ÖO]BB\\b|sterreichische Bundesbahnen", RegexOption.IGNORE_CASE) to null,
        Regex("\\bSBB\\b|Schweizerische Bundesbahnen|\\bCFF\\b|\\bFFS\\b", RegexOption.IGNORE_CASE) to "SBBP",
        Regex("\\bBLS\\b", RegexOption.IGNORE_CASE) to "BLSP",
        Regex("S[üu]dostbahn|\\bSOB\\b", RegexOption.IGNORE_CASE) to "SOB",
        Regex("thurbo", RegexOption.IGNORE_CASE) to "THURBO",
        Regex("Rh[äa]tische|\\bRhB\\b", RegexOption.IGNORE_CASE) to "RhB",
        Regex("Zentralbahn|\\bzb\\b", RegexOption.IGNORE_CASE) to "ZB",
        Regex("\\bTPF\\b|fribourgeois", RegexOption.IGNORE_CASE) to "TPF",
        Regex("\\bTRN\\b|transN", RegexOption.IGNORE_CASE) to "TRN",
        Regex("\\bMBC\\b|Morges-Bi[èe]re", RegexOption.IGNORE_CASE) to "MBC",
        Regex("\\bSZU\\b|Sihltal", RegexOption.IGNORE_CASE) to "SZU",
        Regex("\\bVDBB\\b|Dampfbahn Bern", RegexOption.IGNORE_CASE) to "VDBB",
    )

private val SECTOR_RANGE_RE = Regex("^([A-Z])[-–]([A-Z])$")
private val WHITESPACE_RE = Regex("\\s+")
private val LOCO_TYPE_RE = Regex("^(Re|Ae|Ee|Am|Bm|Tm|Aem|Eem|Rem|Be|Ge|HGe|Gem)[\\s_\\d]", RegexOption.IGNORE_CASE)

private val SHORT_KIND_MAP: Map<String, Pair<CoachKind, Int?>> =
    mapOf(
        "1" to (CoachKind.COACH to 1),
        "2" to (CoachKind.COACH to 2),
        "12" to (CoachKind.COACH to 12),
        "FA" to (CoachKind.COACH to 2),
        "K" to (CoachKind.OTHER to null),
        "CC" to (CoachKind.SLEEPER to 2),
        "WL" to (CoachKind.SLEEPER to null),
        "WR" to (CoachKind.RESTAURANT to null),
        "W1" to (CoachKind.RESTAURANT to 1),
        "W2" to (CoachKind.RESTAURANT to 2),
        "LK" to (CoachKind.LOCO to null),
        "D" to (CoachKind.LUGGAGE to null),
    )

/** Maps a Swiss railway operator name to its Train Formation Service EVU code, or null if unsupported. */
internal fun evuOf(operator: String?): String? {
    val text = operator?.trim().orEmpty()
    if (text.isEmpty()) return null
    for ((pattern, code) in EVU_PATTERNS) {
        if (pattern.containsMatchIn(text)) return code
    }
    return null
}

/**
 * Expands platform sector strings into sorted unique single letters. Examples: `"A-D"` / `"D-A"` -> `["A", "B", "C",
 * "D"]`, `"AB"` / `"B,A"` -> `["A", "B"]`, `"N/A"` -> `[]`.
 */
internal fun sectorList(raw: String?): List<String> {
    val cleaned = (raw ?: "").uppercase(Locale.ROOT).replace(WHITESPACE_RE, "")
    if (cleaned.isEmpty() || cleaned == "N/A") return emptyList()
    val result = linkedSetOf<String>()
    for (part in cleaned.split(',')) {
        val range = SECTOR_RANGE_RE.matchEntire(part)
        if (range != null) {
            val c1 = range.groupValues[1][0]
            val c2 = range.groupValues[2][0]
            val start = minOf(c1, c2)
            val end = maxOf(c1, c2)
            var ch = start
            while (ch <= end) {
                result.add(ch.toString())
                ch++
            }
        } else {
            for (ch in part) {
                if (ch in 'A'..'Z') result.add(ch.toString())
            }
        }
    }
    return result.sorted()
}

private fun coachKindOf(v: FormationVehicle): CoachKind {
    if (v.shortKind.isNotEmpty()) {
        return SHORT_KIND_MAP[v.shortKind]?.first ?: CoachKind.OTHER
    }
    val seats = v.seatsFirst + v.seatsSecond
    if (v.restaurantPlaces > 0 && v.restaurantPlaces >= seats) return CoachKind.RESTAURANT
    if (v.beds > 0) return CoachKind.SLEEPER
    if (seats > 0) return CoachKind.COACH
    if (LOCO_TYPE_RE.containsMatchIn(v.typeCode + " ")) return CoachKind.LOCO
    return if (v.typeCode.startsWith("D")) CoachKind.LUGGAGE else CoachKind.OTHER
}

/**
 * Parses the coaches standing at stop [uic] in formation order (faithful port of `parseFormation` in
 * `apps/web/src/train-formation.ts`, including `within` part bounds, GTW `unitEvn` disambiguation, arriving/leaving
 * filtering, split goals, and `formations_stop_based` short kinds).
 */
internal fun parseFormation(
    formation: Formation?,
    uic: String,
    toUic: String? = null,
    arriving: Boolean = false,
): List<TrainCoach>? {
    if (formation == null || uic.isBlank()) return null
    val stop = formation.stopsList.firstOrNull { it.uic == uic }
    val goals = stop?.goalsList.orEmpty()
    fun goalOf(pos: Int): String? {
        if (goals.size < 2) return null
        val g = goals.firstOrNull { it.fromPosition <= pos && pos <= it.toPosition }
        return g?.destination?.takeIf { it.isNotEmpty() }
    }

    val order = HashMap<String, Int>(formation.stopsList.size)
    formation.stopsList.forEachIndexed { idx, s -> order[s.uic] = idx }
    fun within(v: FormationVehicle, u: String): Boolean {
        val i = order[u] ?: return true
        val a = if (v.fromUic.isNotEmpty()) order[v.fromUic] else null
        val b = if (v.toUic.isNotEmpty()) order[v.toUic] else null
        return (a == null || a <= i) && (b == null || i <= b)
    }

    data class Candidate(
        val v: FormationVehicle,
        val sectors: String,
        val ends: Boolean,
        val starts: Boolean,
    )

    val cands = mutableListOf<Candidate>()
    for (v in formation.vehiclesList) {
        val at = v.stopsList.firstOrNull { it.uic == uic } ?: continue
        if (!within(v, uic)) continue
        cands.add(
            Candidate(
                v = v,
                sectors = at.sectors,
                ends = v.toUic == uic,
                starts = v.fromUic == uic,
            ),
        )
    }
    if (cands.isEmpty()) return null

    // Multi-part units (e.g. Thurbo GTW) share one EVN across different positions in the same part.
    val placesByEvnPart = HashMap<String, MutableSet<Int>>()
    for (v in formation.vehiclesList) {
        if (v.evn.isEmpty()) continue
        val key = "${v.evn}|${v.fromUic}|${v.toUic}"
        placesByEvnPart.getOrPut(key) { mutableSetOf() }.add(v.position)
    }
    val unitEvns = placesByEvnPart.entries.filter { it.value.size > 1 }.map { it.key.substringBefore('|') }.toSet()

    fun evnOf(v: FormationVehicle): String {
        if (v.evn.isEmpty()) {
            return if (v.shortKind.isNotEmpty() && v.hasNumber() && v.number > 0) "no:${v.number}" else ""
        }
        if (v.evn !in unitEvns) return v.evn
        val same =
            formation.vehiclesList
                .filter {
                    it.evn == v.evn && it.typeCode == v.typeCode && it.fromUic == v.fromUic && it.toUic == v.toUic
                }
                .sortedBy { it.position }
        val idx = same.indexOfFirst { it === v }.coerceAtLeast(0)
        return "${v.evn}/${v.typeCode}${if (idx > 0) "#$idx" else ""}"
    }

    val filtered =
        if (arriving) {
            val arrivingOnly = cands.filter { !it.starts }
            (arrivingOnly.ifEmpty { cands }).sortedByDescending { it.ends }
        } else {
            val leavingOnly = cands.filter { !it.ends }
            (leavingOnly.ifEmpty { cands }).sortedByDescending { it.starts }
        }

    val seen = HashSet<String>()
    val out = mutableListOf<TrainCoach>()
    for (cand in filtered) {
        val v = cand.v
        val pos = v.position
        val evn = evnOf(v)
        val dedupKey = if (evn.isNotEmpty()) "evn|$evn" else "pos|$pos"
        if (!seen.add(dedupKey)) continue

        val kind = coachKindOf(v)
        val hasShort = v.shortKind.isNotEmpty()
        val shortClass = if (hasShort) SHORT_KIND_MAP[v.shortKind]?.second else null
        val c1 = if (hasShort) shortClass == 1 || shortClass == 12 else v.seatsFirst > 0
        val c2 = if (hasShort) shortClass == 2 || shortClass == 12 else v.seatsSecond > 0
        val travelClass =
            when {
                c1 && c2 -> 12
                c1 -> 1
                c2 -> 2
                else -> null
            }
        val status = v.status.ifEmpty { "Normal" }
        val reaches =
            if (toUic == null) {
                null
            } else {
                v.stopsList.any { it.uic == toUic } && within(v, toUic)
            }
        out.add(
            TrainCoach(
                pos = pos,
                number = if (v.hasNumber() && v.number > 0) v.number else null,
                id = evn.ifEmpty { "pos:$pos" },
                sectors = sectorList(cand.sectors),
                travelClass = travelClass,
                kind = kind,
                lengthM =
                    if (v.lengthM > 8f && v.lengthM < 40f) v.lengthM else if (kind == CoachKind.LOCO) 18.5f else 26.5f,
                closed = v.closed || status.startsWith("Geschlossen"),
                declassed = "Deklassiert" in status,
                wheelchair = v.wheelchair || v.wheelchairSpaces > 0,
                bike = v.bike || v.bikePlatform || v.bikeHooks > 0,
                stroller = v.stroller,
                family = v.family,
                business = v.business,
                lowFloor = v.lowFloor,
                goesTo = goalOf(pos),
                reaches = reaches,
            ),
        )
    }

    if (out.isEmpty()) return null
    // If no coach claims to reach `toUic` (formation lacks per-stop detail), treat reaches as unknown.
    val normalized =
        if (toUic != null && out.none { it.reaches == true }) {
            out.map { it.copy(reaches = null) }
        } else {
            out
        }
    return normalized.sortedBy { it.pos }
}

/**
 * Extracts the displayable formation state at [uic], separating placed coaches (with sectors) from unplaced coaches
 * (known order, unknown platform sectors) and falling back to timetable sectors.
 */
internal fun extractStopFormation(
    formation: Formation?,
    uic: String?,
    fallbackSectors: String?,
    toUic: String? = null,
    arriving: Boolean = false,
    upstreamMissing: FormationMissing? = null,
): StopFormationView {
    val parsed =
        if (formation != null && !uic.isNullOrBlank()) {
            parseFormation(formation, uic, toUic, arriving)
        } else {
            null
        }
    if (parsed != null) {
        val fromCoaches = parsed.flatMap { it.sectors }.distinct().sorted()
        return if (fromCoaches.isEmpty()) {
            StopFormationView(
                coaches = null,
                unplacedCoaches = parsed,
                sectors = sectorList(fallbackSectors),
                missing = FormationMissing.UNPLACED,
            )
        } else {
            StopFormationView(
                coaches = parsed,
                unplacedCoaches = null,
                sectors = fromCoaches,
                missing = null,
            )
        }
    }
    return StopFormationView(
        coaches = null,
        unplacedCoaches = null,
        sectors = sectorList(fallbackSectors),
        missing = if (formation != null) FormationMissing.NONE else upstreamMissing ?: FormationMissing.NONE,
    )
}

/**
 * Chooses recommended coach indices for the traveller's class and wheelchair need (port of `coachesFor` in
 * `apps/web/src/train-formation.ts`).
 */
internal fun coachesFor(
    coaches: List<TrainCoach>,
    travelClass: Int,
    wheelchair: Boolean,
): CoachPickResult {
    val hasAnySectors = coaches.any { it.sectors.isNotEmpty() }
    var pool =
        coaches
            .mapIndexed { index, coach -> index to coach }
            .filter { (_, c) ->
                !c.closed &&
                    c.kind != CoachKind.LOCO &&
                    c.kind != CoachKind.LUGGAGE &&
                    c.kind != CoachKind.OTHER &&
                    c.kind != CoachKind.RESTAURANT &&
                    (!hasAnySectors || c.sectors.isNotEmpty())
            }
    val portions = coaches.mapNotNull { it.goesTo }.toSet()
    if (pool.any { (_, c) -> c.reaches == true }) {
        pool = pool.filter { (_, c) -> c.reaches == true }
    } else if (portions.size > 1) {
        return CoachPickResult(emptySet(), CoachPickMissing.PORTION)
    }
    pool = pool.filter { (_, c) ->
        c.travelClass == 12 || c.travelClass == travelClass || (travelClass == 2 && c.declassed)
    }
    if (pool.isEmpty()) return CoachPickResult(emptySet(), CoachPickMissing.CLASS)
    if (wheelchair) {
        pool = pool.filter { (_, c) -> c.wheelchair }
        if (pool.isEmpty()) return CoachPickResult(emptySet(), CoachPickMissing.WHEELCHAIR)
    }
    return CoachPickResult(pool.map { it.first }.toSet(), null)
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

internal val FORMATION_RETRY_DELAYS_MS: LongArray = longArrayOf(2_000L, 6_000L, 15_000L, 40_000L)
internal const val FORMATION_CACHE_TTL_MS: Long = 180_000L

internal sealed interface FormationLoadState {
    data object Idle : FormationLoadState

    data class Loading(val retrying: Boolean = false) : FormationLoadState

    /** [tripStops] set: the trip's own coaches from transport.opendata.ch ([formation] is then empty). */
    data class Loaded(
        val formation: Formation,
        val tripStops: List<TripFormationStop>? = null,
    ) : FormationLoadState

    /** [availableFromMs]: when a [FormationMissing.PENDING] coach order is due (epoch ms), if known. */
    data class Unavailable(
        val reason: FormationMissing,
        val availableFromMs: Long? = null,
    ) : FormationLoadState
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
        // (not published yet: kept until it is due, 5–30 s, as it may come out earlier)
        val heldMs =
            if (state is FormationLoadState.Unavailable && state.reason == FormationMissing.PENDING) {
                val due = state.availableFromMs?.let { it - nowMs } ?: 0L
                due.coerceIn(5_000L, 30_000L)
            } else {
                null
            }
        if (entries.size >= maxEntries && !entries.containsKey(key)) {
            val oldest = entries.keys.firstOrNull()
            if (oldest != null) entries.remove(oldest)
        }
        // (an entry held shorter than ttl is stored back-dated so it expires after heldMs)
        entries[key] = Entry(state, if (heldMs != null) nowMs - (ttlMs - heldMs) else nowMs)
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
    // Avoid suspend-lambda defaults here. Kotlin 2.4.20 can lose their
    // continuation while lowering the two formation loaders together.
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
    if (forceRefresh) {
        cache.invalidate(cacheKey)
    } else {
        cache.get(cacheKey, clockMs())?.let { cached ->
            onState(cached)
            return cached
        }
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
