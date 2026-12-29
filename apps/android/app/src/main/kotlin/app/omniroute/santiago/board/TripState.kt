package app.omniroute.santiago.board

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.kante.EngineClock
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

internal const val TRIP_REFRESH_MS: Long = 30_000L
internal const val TRIP_TICK_MS: Long = 5_000L
internal const val TRIP_STALE_MS: Long = 75_000L

internal data class TripStopItem(
    val call: StopCall,
    val index: Int,
    val totalCount: Int,
    val seq: Int,
    val stationName: String,
    val quay: Quay?,
    val uic: String?,
    val arrSec: Long?,
    val depSec: Long?,
    val aimedArrSec: Long?,
    val aimedDepSec: Long?,
    val arrDelayMin: Int,
    val depDelayMin: Int,
    val platformLabel: String,
    val plannedLabel: String?,
    val platformChanged: Boolean,
    val sectors: String?,
    val nounKey: String,
    val access: QuayAccess,
    val skipped: Boolean,
    val onRequest: Boolean,
    val live: Boolean,
    val occupancy: Occupancy?,
    val isOrigin: Boolean,
    val isDestination: Boolean,
    val isPassed: Boolean,
    val isCurrent: Boolean,
    val isNext: Boolean,
    val vehicleBetweenAfter: Boolean,
    val vehicleBetweenFrac: Float,
    val hasFormationAtStop: Boolean,
)

internal data class TripUiState(
    val isLoading: Boolean = true,
    val isRefreshing: Boolean = false,
    val error: String? = null,
    val trip: Trip? = null,
    val lastLoadedMs: Long? = null,
    val refreshFailed: Boolean = false,
    val isOffline: Boolean = false,
    val selectedFormationSeq: Int? = null,
    val formationState: FormationLoadState = FormationLoadState.Idle,
    val selectedTravelClass: Int = 2,
    val wheelchairRequired: Boolean = false,
)

internal fun tripRequestKey(request: TripRequest): String =
    "${request.id}|${request.date}|${if (request.hasT()) request.t else ""}"

/**
 * Coordinates trip loads and silent refreshes for a single [requestKey], cancelling superseded or disposed requests and
 * guarding [onLoaded] callbacks against stale trip completions on switches.
 */
internal class TripSessionController(
    private val request: TripRequest,
    val requestKey: String = tripRequestKey(request),
    private val dataSource: BoardDataSource,
    private val initialPlatform: String? = null,
    private val clockMs: () -> Long = System::currentTimeMillis,
    private val engineFromPhoneMs: (Long) -> Long = EngineClock::fromPhone,
) {
    var uiState by mutableStateOf(TripUiState())
        private set

    private var loadGen: Long = 0L
    private var activeJob: Job? = null
    private var disposed: Boolean = false
    private var networkOffline: Boolean = false

    fun setNetworkOffline(offline: Boolean) {
        if (disposed) return
        networkOffline = offline
        if (!offline && uiState.isOffline) {
            uiState = uiState.copy(isOffline = false)
        }
    }

    fun selectFormationStop(seq: Int?) {
        if (disposed) return
        uiState = uiState.copy(selectedFormationSeq = seq)
    }

    fun selectTravelClass(travelClass: Int) {
        if (disposed) return
        uiState = uiState.copy(selectedTravelClass = travelClass)
    }

    fun toggleWheelchair() {
        if (disposed) return
        uiState = uiState.copy(wheelchairRequired = !uiState.wheelchairRequired)
    }

    fun setFormationState(state: FormationLoadState) {
        if (disposed) return
        uiState = uiState.copy(formationState = state)
    }

    fun cancelAll() {
        disposed = true
        loadGen++
        activeJob?.cancel()
        activeJob = null
        uiState = uiState.afterCancelledLoad()
    }

    fun launchLoad(
        scope: CoroutineScope,
        silent: Boolean,
        isOffline: Boolean? = null,
        onLoaded: ((Trip, Long) -> Unit)? = null,
    ): Job {
        if (disposed) return Job().apply { complete() }
        val prev = activeJob
        loadGen++
        prev?.cancel()
        val job = scope.launch {
            loadTrip(silent = silent, isOffline = isOffline, onLoaded = onLoaded)
        }
        activeJob = job
        return job
    }

    suspend fun loadTrip(
        silent: Boolean,
        isOffline: Boolean? = null,
        onLoaded: ((Trip, Long) -> Unit)? = null,
    ): Trip? {
        if (disposed) return null
        val myGen = ++loadGen
        uiState =
            if (silent) {
                uiState.copy(isRefreshing = true)
            } else {
                uiState.copy(
                    isLoading = uiState.trip == null,
                    isRefreshing = uiState.trip != null,
                    error = null,
                    isOffline = false,
                )
            }
        try {
            val loaded = if (uiState.trip == null) dataSource.getTrip(request) else dataSource.liveTrip(request)
            if (disposed || myGen != loadGen) return null
            val loadedAt = clockMs()
            val engineNowSec = engineFromPhoneMs(loadedAt) / 1000L
            val pos =
                if (loaded.hasPosition()) {
                    advancePosition(loaded.position, loaded.callsList, engineNowSec)
                } else {
                    null
                }
            val nextFormationSeq =
                uiState.selectedFormationSeq?.takeIf { seq ->
                    loaded.callsList.any { it.seq == seq }
                }
                    ?: (if (uiState.trip == null) callSeqForHint(loaded, initialPlatform) else null)
                    ?: defaultFormationStopSeq(loaded, pos, engineNowSec)

            uiState =
                uiState.copy(
                    isLoading = false,
                    isRefreshing = false,
                    error = null,
                    trip = loaded,
                    lastLoadedMs = loadedAt,
                    refreshFailed = false,
                    isOffline = false,
                    selectedFormationSeq = nextFormationSeq,
                )
            onLoaded?.invoke(loaded, loadedAt)
            return loaded
        } catch (ce: CancellationException) {
            if (!disposed && myGen == loadGen) {
                uiState = uiState.afterCancelledLoad()
            }
            throw ce
        } catch (_: Throwable) {
            if (disposed || myGen != loadGen) return null
            val offlineNow = isOffline ?: networkOffline
            uiState =
                if (uiState.trip != null) {
                    uiState.copy(
                        isLoading = false,
                        isRefreshing = false,
                        refreshFailed = true,
                        isOffline = offlineNow,
                    )
                } else {
                    uiState.copy(
                        isLoading = false,
                        isRefreshing = false,
                        isOffline = offlineNow,
                        error = if (offlineNow) "No connection" else "Trip could not be loaded.",
                    )
                }
            return null
        }
    }
}

internal fun hasOccupancyData(occupancy: Occupancy?): Boolean =
    occupancy != null &&
        (occupancy.first != OccupancyLevel.OCCUPANCY_LEVEL_UNSPECIFIED ||
            occupancy.second != OccupancyLevel.OCCUPANCY_LEVEL_UNSPECIFIED)

/**
 * Builds the vertical timeline stop items for [trip], marking passed, current, next, and in-transit (between two stops)
 * indicators from [advancedPos] or fallback stop times.
 */
internal fun buildStopItems(
    trip: Trip,
    advancedPos: AdvancedPosition?,
    nowSec: Long,
    formationUics: Set<String> = emptySet(),
): List<TripStopItem> {
    val calls = trip.callsList
    if (calls.isEmpty()) return emptyList()
    val lineMode = if (trip.hasLine()) trip.line.mode else null

    val currentSeq: Int? =
        when (advancedPos?.state) {
            PositionState.POSITION_STATE_AT -> advancedPos.seq
            else -> null
        }
    val betweenFromSeq: Int? =
        when (advancedPos?.state) {
            PositionState.POSITION_STATE_BETWEEN -> advancedPos.seq
            else -> null
        }
    val nextSeq: Int? =
        when (advancedPos?.state) {
            PositionState.POSITION_STATE_BETWEEN ->
                advancedPos.nextSeq ?: calls.firstOrNull { it.seq > advancedPos.seq && !it.skipped }?.seq
            PositionState.POSITION_STATE_BEFORE_START -> calls.firstOrNull { !it.skipped }?.seq
            PositionState.POSITION_STATE_AT -> calls.firstOrNull { it.seq > advancedPos.seq && !it.skipped }?.seq
            PositionState.POSITION_STATE_ENDED -> null
            else -> onboardNextCall(trip, null, nowSec)?.seq
        }

    val ended = advancedPos?.state == PositionState.POSITION_STATE_ENDED
    val beforeStart = advancedPos?.state == PositionState.POSITION_STATE_BEFORE_START

    return calls.mapIndexed { index, call ->
        val quay = if (call.hasQuay()) call.quay else null
        val uic = if (quay != null) uicOf(quay.stationId, quay.sloid) else null
        val arrSec = if (call.hasArr()) uint32ToLong(call.arr) else null
        val depSec = if (call.hasDep()) uint32ToLong(call.dep) else null
        val aimedArrSec = if (call.hasAimedArr()) uint32ToLong(call.aimedArr) else null
        val aimedDepSec = if (call.hasAimedDep()) uint32ToLong(call.aimedDep) else null
        val platformLabel = quay?.label?.trim().orEmpty()
        val plannedLabel =
            if (call.hasPlannedLabel() && call.plannedLabel.isNotBlank()) {
                call.plannedLabel.trim()
            } else {
                null
            }
        val sectors =
            if (quay != null && quay.hasSectors() && quay.sectors.isNotBlank()) {
                quay.sectors.trim()
            } else {
                null
            }
        val isCurrent = currentSeq != null && call.seq == currentSeq
        val isNext = nextSeq != null && call.seq == nextSeq
        val isPassed =
            when {
                ended -> true
                beforeStart -> false
                currentSeq != null -> call.seq < currentSeq
                betweenFromSeq != null -> call.seq <= betweenFromSeq
                else -> {
                    val reference = depSec ?: arrSec
                    reference != null && reference < nowSec
                }
            }
        val mode =
            lineMode?.takeIf { it != kante.v1.Mode.MODE_UNSPECIFIED }
                ?: quay?.modesList?.firstOrNull { it != kante.v1.Mode.MODE_UNSPECIFIED }

        TripStopItem(
            call = call,
            index = index,
            totalCount = calls.size,
            seq = call.seq,
            stationName = quay?.stationName?.trim().orEmpty(),
            quay = quay,
            uic = uic,
            arrSec = arrSec,
            depSec = depSec,
            aimedArrSec = aimedArrSec,
            aimedDepSec = aimedDepSec,
            arrDelayMin = liveDelayMinutes(aimedArrSec, arrSec, call.live).coerceAtLeast(0),
            depDelayMin = liveDelayMinutes(aimedDepSec, depSec, call.live).coerceAtLeast(0),
            platformLabel = platformLabel,
            plannedLabel = plannedLabel,
            platformChanged = isPlatformChanged(platformLabel, plannedLabel),
            sectors = sectors,
            nounKey = quayNounKey(quay?.noun ?: kante.v1.QuayNoun.QUAY_NOUN_UNSPECIFIED, mode),
            access = quay?.access ?: QuayAccess.QUAY_ACCESS_UNSPECIFIED,
            skipped = call.skipped,
            onRequest = call.onRequest,
            live = call.live,
            occupancy = if (call.hasOccupancy() && hasOccupancyData(call.occupancy)) call.occupancy else null,
            isOrigin = index == 0,
            isDestination = index == calls.lastIndex,
            isPassed = isPassed,
            isCurrent = isCurrent,
            isNext = isNext,
            vehicleBetweenAfter = betweenFromSeq != null && call.seq == betweenFromSeq,
            vehicleBetweenFrac =
                if (betweenFromSeq != null && call.seq == betweenFromSeq) {
                    advancedPos?.frac ?: 0.5f
                } else {
                    0f
                },
            hasFormationAtStop = uic != null && uic in formationUics,
        )
    }
}

/**
 * Chooses the default stop whose train formation and occupancy should be shown: the stop the vehicle is at, or the next
 * upcoming stop, or the first non-skipped stop.
 */
internal fun defaultFormationStopSeq(
    trip: Trip,
    advancedPos: AdvancedPosition?,
    nowSec: Long,
): Int? {
    val active = trip.callsList.filterNot { it.skipped }
    if (active.isEmpty()) return null
    if (advancedPos?.state == PositionState.POSITION_STATE_AT) {
        active
            .firstOrNull { it.seq == advancedPos.seq }
            ?.let {
                return it.seq
            }
    }
    return onboardNextCall(trip, advancedPos, nowSec)?.seq ?: active.first().seq
}

/**
 * Returns occupancy forecast at [selectedSeq], or falls back to the first stop on [trip] that carries an occupancy
 * forecast.
 */
internal fun occupancyForStop(trip: Trip, selectedSeq: Int?): Occupancy? {
    if (selectedSeq != null) {
        val chosen = trip.callsList.firstOrNull { it.seq == selectedSeq }
        if (chosen != null && chosen.hasOccupancy() && hasOccupancyData(chosen.occupancy)) {
            return chosen.occupancy
        }
    }
    return trip.callsList.firstOrNull { it.hasOccupancy() && hasOccupancyData(it.occupancy) }?.occupancy
}

internal fun isTripEnded(trip: Trip?, advancedPos: AdvancedPosition?): Boolean =
    trip != null && advancedPos?.state == PositionState.POSITION_STATE_ENDED

/**
 * Exact delay until the next visible trip-sheet update: 5 s while the vehicle moves between stops, minute/departure
 * boundaries while waiting at or before a stop, and null when unloaded or ended.
 */
internal fun nextTripTickDelayMs(
    trip: Trip?,
    advancedPos: AdvancedPosition?,
    lastLoadedMs: Long?,
    nowMs: Long,
    engineNowSec: Long,
): Long? {
    if (trip == null || isTripEnded(trip, advancedPos)) return null
    if (advancedPos?.state == PositionState.POSITION_STATE_BETWEEN) return TRIP_TICK_MS
    var soonestMs = 60_000L - (((nowMs % 60_000L) + 60_000L) % 60_000L)
    if (lastLoadedMs != null) {
        val untilStale = lastLoadedMs + TRIP_STALE_MS - nowMs + 1L
        if (untilStale > 0L) soonestMs = minOf(soonestMs, untilStale)
    }
    val nextDeparture = advancedPos?.depSec ?: trip.callsList.firstOrNull { !it.skipped }?.let(::callExpectedDepSec)
    // advancePosition lets a vehicle leave only once the clock is past its departure second.
    if (nextDeparture != null && nextDeparture >= engineNowSec) {
        soonestMs = minOf(soonestMs, (nextDeparture - engineNowSec + 1L) * 1_000L)
    }
    return soonestMs.coerceIn(1_000L, 60_000L)
}

internal fun canBoardTrip(trip: Trip?, advancedPos: AdvancedPosition?, nowSec: Long): Boolean {
    if (trip == null || trip.cancelled) return false
    if (advancedPos?.state == PositionState.POSITION_STATE_ENDED) return false
    return onboardNextCall(trip, advancedPos, nowSec) != null
}
