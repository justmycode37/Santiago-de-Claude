package app.omniroute.santiago.board

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.TIMETABLE_LATER
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.StationIdentity
import app.omniroute.santiago.readable
import kante.v1.Departure
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Quay
import kante.v1.QuayAccess
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

internal val BOARD_INITIAL_LIMIT: Int
    get() = boardRefresh()?.getInt("few") ?: 6
internal val BOARD_PAGE_STEP: Int
    get() = BOARD_INITIAL_LIMIT
internal val BOARD_SERVER_LIMIT: Int
    get() = boardRefresh()?.getInt("limit") ?: 200
internal val BOARD_TOP_UP_LIMIT: Int
    get() = BOARD_INITIAL_LIMIT
internal val BOARD_REFRESH_MS: Long
    get() = boardRefresh()?.getLong("everyMs") ?: 30_000L
internal val BOARD_RECENT_CACHE_MS: Long
    get() = boardRefresh()?.getLong("recentMs") ?: 60_000L

internal data class BoardRow(
    val key: String,
    val tripId: String,
    val serviceDate: String,
    val seq: Int,
    val line: Line?,
    val lineLabel: String,
    val trainNumber: String?,
    val headsign: String,
    val towards: String?,
    val depSec: Long,
    val aimedDepSec: Long?,
    val lateMin: Int,
    val live: Boolean,
    val cancelled: Boolean,
    val headwayS: Int?,
    val quayId: String,
    val quay: Quay?,
    val platformLabel: String,
    val plannedLabel: String?,
    val platformChanged: Boolean,
    val platformKey: String,
    val plannedPlatformKey: String,
    val nounKey: String,
    val sectors: String?,
    val access: QuayAccess,
    val earlyMin: Int = 0,
    val isExtra: Boolean = false,
)

internal enum class DepartureStatusKind {
    CANCELLED,
    PLATFORM_CHANGED,
    DELAYED,
    EARLY,
    EXTRA,
    LIVE_ON_TIME,
    SCHEDULED,
}

internal fun BoardRow.statusKind(): DepartureStatusKind =
    when {
        cancelled -> DepartureStatusKind.CANCELLED
        platformChanged -> DepartureStatusKind.PLATFORM_CHANGED
        lateMin > 0 -> DepartureStatusKind.DELAYED
        earlyMin > 0 -> DepartureStatusKind.EARLY
        isExtra -> DepartureStatusKind.EXTRA
        live -> DepartureStatusKind.LIVE_ON_TIME
        else -> DepartureStatusKind.SCHEDULED
    }

internal data class BoardDisruptionSummary(
    val cancelledCount: Int,
    val platformChangeCount: Int,
    val majorDelayCount: Int,
) {
    val hasAny: Boolean
        get() = cancelledCount > 0 || platformChangeCount > 0 || majorDelayCount > 0
}

internal fun summarizeBoardDisruptions(rows: List<BoardRow>): BoardDisruptionSummary {
    var cancelled = 0
    var platChanged = 0
    var majorDelay = 0
    for (r in rows) {
        if (r.cancelled) {
            cancelled++
        } else {
            if (r.platformChanged) platChanged++
            if (r.lateMin >= 5) majorDelay++
        }
    }
    return BoardDisruptionSummary(
        cancelledCount = cancelled,
        platformChangeCount = platChanged,
        majorDelayCount = majorDelay,
    )
}

internal enum class BoardGroupKind {
    IMMINENT,
    UPCOMING,
    HOUR_BLOCK,
    NEXT_DAY,
}

internal data class BoardSection(
    val key: String,
    val kind: BoardGroupKind,
    val titleKey: String?,
    val clockHeading: String? = null,
    val rows: List<BoardRow>,
)

internal data class PlatformFilterOption(
    val key: String,
    val displayLabel: String,
    val nounKey: String,
    val access: QuayAccess,
    val level: Float?,
    val sideText: String?,
)

internal data class RelatedStationOption(
    val stationId: String,
    val name: String,
)

internal data class FilteredBoardResult(
    val rows: List<BoardRow>,
    val showingOtherPlatforms: Boolean,
    val totalActiveCount: Int,
    val hasMore: Boolean,
)

internal data class BoardUiState(
    val isLoading: Boolean = true,
    val isRefreshing: Boolean = false,
    val isLoadingLater: Boolean = false,
    val error: String? = null,
    val staleSinceMs: Long? = null,
    val resolvedStation: Place? = null,
    val realtime: Boolean = false,
    val allRows: List<BoardRow> = emptyList(),
    val quays: List<Quay> = emptyList(),
    val platformOptions: List<PlatformFilterOption> = emptyList(),
    val relatedStations: List<RelatedStationOption> = emptyList(),
    val selectedPlatformKey: String? = null,
    val wheelchairOnly: Boolean = false,
    val visibleLimit: Int = BOARD_INITIAL_LIMIT,
    val lastLoadedMs: Long? = null,
    val hasMoreServerPages: Boolean = true,
    val laterLoadFailed: Boolean = false,
    val isOffline: Boolean = false,
)

internal fun departureDedupKey(dep: Departure): String = "${dep.tripId}|${dep.serviceDate}|${dep.seq}"

internal fun toBoardRow(d: Departure, quay: Quay?): BoardRow {
    val line = if (d.hasLine()) d.line else null
    val number = if (d.hasNumber() && d.number.isNotBlank()) d.number.trim() else null
    val depSec = uint32ToLong(d.dep)
    val aimedDepSec = if (d.hasAimedDep()) uint32ToLong(d.aimedDep) else null
    val delayMin = liveDelayMinutes(aimedDepSec, depSec, d.live)
    val label = quay?.label?.trim().orEmpty()
    val planned = if (d.hasPlannedLabel() && d.plannedLabel.isNotBlank()) d.plannedLabel.trim() else null
    val changed = isPlatformChanged(label, planned)
    val mode =
        line?.mode?.takeIf { it != Mode.MODE_UNSPECIFIED }
            ?: quay?.modesList?.firstOrNull { it != Mode.MODE_UNSPECIFIED }

    return BoardRow(
        key = departureDedupKey(d),
        tripId = d.tripId,
        serviceDate = d.serviceDate,
        seq = d.seq,
        line = line,
        lineLabel = formatLineLabel(line, number),
        trainNumber = number,
        headsign = d.headsign.trim().ifEmpty { if (d.hasTowards()) d.towards.trim() else "" },
        towards = if (d.hasTowards() && d.towards.isNotBlank()) d.towards.trim() else null,
        depSec = depSec,
        aimedDepSec = aimedDepSec,
        lateMin = delayMin.coerceAtLeast(0),
        live = d.live,
        cancelled = d.cancelled,
        headwayS = if (d.hasHeadwayS() && d.headwayS > 0) d.headwayS else null,
        quayId = d.quayId,
        quay = quay,
        platformLabel = label,
        plannedLabel = planned,
        platformChanged = changed,
        platformKey = platformKey(label),
        plannedPlatformKey = platformKey(planned),
        nounKey = quayNounKey(quay?.noun ?: kante.v1.QuayNoun.QUAY_NOUN_UNSPECIFIED, mode),
        sectors = if (quay != null && quay.hasSectors() && quay.sectors.isNotBlank()) quay.sectors.trim() else null,
        access = quay?.access ?: QuayAccess.QUAY_ACCESS_UNSPECIFIED,
        earlyMin = (-delayMin).coerceAtLeast(0),
        isExtra = d.live && !d.hasAimedDep(),
    )
}

internal fun buildPlatformFilterOptions(quays: List<Quay>, rows: List<BoardRow>): List<PlatformFilterOption> {
    val rowNounByKey = rows.associate { it.platformKey to it.nounKey }
    return groupedQuays(quays).map { (key, list) ->
        val primary = list.first()
        val mode = primary.modesList.firstOrNull { it != Mode.MODE_UNSPECIFIED }
        val access =
            list.map { it.access }.firstOrNull { it != QuayAccess.QUAY_ACCESS_UNSPECIFIED }
                ?: QuayAccess.QUAY_ACCESS_UNSPECIFIED
        val level = list.firstOrNull { it.hasLevel() }?.level
        val sideText = list.firstOrNull { it.hasSide() && it.side.text.isNotBlank() }?.side?.text
        PlatformFilterOption(
            key = key,
            displayLabel = key,
            nounKey = rowNounByKey[key] ?: quayNounKey(primary.noun, mode),
            access = access,
            level = level,
            sideText = sideText,
        )
    }
}

internal fun extractRelatedStations(
    currentStationId: String,
    quays: List<Quay>,
): List<RelatedStationOption> {
    val seen = LinkedHashMap<String, String>()
    for (q in quays) {
        val sid = q.stationId.trim()
        if (sid.isEmpty() || sid == currentStationId) continue
        if (!seen.containsKey(sid)) {
            seen[sid] = q.stationName.trim().ifEmpty { sid }
        }
    }
    return seen.entries.map { RelatedStationOption(it.key, it.value) }
}

internal fun hasWheelchairAccessInfo(quays: List<Quay>): Boolean = quays.any {
    it.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED
}

/**
 * Coordinates primary board refreshes and later-departure pagination for a single [station], eliminating out-of-order
 * request races and keeping later-page failures isolated from the live board's staleness state.
 */
internal class BoardSessionController(
    private val station: Place,
    private val dataSource: BoardDataSource,
    private val initialPlatform: String? = null,
    private val cache: BoardCache = SharedBoardCache.instance,
    private val clockMs: () -> Long = System::currentTimeMillis,
    private val engineNowMs: () -> Long = EngineClock::nowMs,
) {
    var uiState by
        mutableStateOf(
            BoardUiState(
                selectedPlatformKey = resolvePlatformHint(initialPlatform, emptyList()),
            ),
        )
        private set

    private var platformHintPending: Boolean = !initialPlatform.isNullOrBlank()
    private val primary = RefreshFlow("board", clockMs)
    private val later = RefreshFlow("board", clockMs)
    private val primaryGen
        get() = primary.ticket

    private var changed by mutableStateOf(0L)

    fun schedule(): Pair<Long, Long?> = changed to primary.view()?.waitMs

    /** The [primaryGen] of the request whose answer set the board last. */
    private var answeredPrimaryGen: Long = 0L
    private var primaryJob: Job? = null
    private var laterJob: Job? = null
    private var networkOffline: Boolean = false
    private var pagedKeys: Set<String> = emptySet()
    private var moreAfterPage: Boolean? = null
    private var nextPageSec: Long? = null

    // Only the station page is contiguous. A sparse platform's top-up can be hours further ahead.
    private fun DeparturesResponse.nextPage(): Long? {
        val last = departuresList.lastOrNull()?.let { uint32ToLong(it.dep) } ?: return null
        // The local query includes its first second. Repeat a full page's boundary for simultaneous
        // departures (boardPage removes duplicates), unless the whole page was already that second.
        return if (departuresCount >= BOARD_SERVER_LIMIT && uint32ToLong(departuresList.first().dep) < last)
            last
        else last + 1
    }

    fun setNetworkOffline(offline: Boolean) {
        networkOffline = offline
        if (!offline && uiState.isOffline) {
            uiState = uiState.copy(isOffline = false)
        }
    }

    fun selectPlatform(key: String?) {
        platformHintPending = false
        uiState = uiState.copy(selectedPlatformKey = key)
    }

    fun togglePlatform(key: String) {
        platformHintPending = false
        uiState =
            uiState.copy(
                selectedPlatformKey = if (uiState.selectedPlatformKey == key) null else key,
            )
    }

    fun toggleWheelchair() {
        uiState = uiState.copy(wheelchairOnly = !uiState.wheelchairOnly)
    }

    fun clearFilters() {
        platformHintPending = false
        uiState = uiState.copy(selectedPlatformKey = null, wheelchairOnly = false)
    }

    fun cancelAll() {
        primary.cancel()
        later.cancel()
        primaryJob?.cancel()
        primaryJob = null
        laterJob?.cancel()
        laterJob = null
        uiState = uiState.afterCancelledLoad()
    }

    fun launchRefresh(
        scope: CoroutineScope,
        silent: Boolean,
        isOffline: Boolean? = null,
        onLoaded: ((Long) -> Unit)? = null,
    ): Job {
        val prev = primaryJob
        primary.cancel()
        prev?.cancel()
        val job = scope.launch {
            loadBoard(silent = silent, isOffline = isOffline)?.let { loadedAt ->
                onLoaded?.invoke(loadedAt)
            }
        }
        primaryJob = job
        return job
    }

    fun launchLater(
        scope: CoroutineScope,
        hasMoreLocal: Boolean,
        isOffline: Boolean? = null,
        forceRestart: Boolean = false,
    ): Job? {
        if (hasMoreLocal) {
            uiState =
                uiState.copy(
                    visibleLimit = uiState.visibleLimit + BOARD_PAGE_STEP,
                    laterLoadFailed = false,
                )
            return null
        }
        if (uiState.isLoadingLater && !forceRestart) return laterJob
        val prev = laterJob
        later.cancel()
        prev?.cancel()
        val job = scope.launch {
            loadLaterFromServer(isOffline = isOffline)
        }
        laterJob = job
        return job
    }

    suspend fun loadBoard(silent: Boolean, isOffline: Boolean? = null): Long? {
        val myGen = primary.start() ?: return null
        changed++
        if (!silent) {
            // A full reload supersedes any in-flight pagination request.
            later.cancel()
            laterJob?.cancel()
            laterJob = null
            val cached = cache.get(station.id, clockMs())
            if (cached != null && uiState.allRows.isEmpty()) {
                val activeCached = filterVisibleRows(cached.rows, engineNowMs() / 1000L, null, false, 1).rows
                if (activeCached.isNotEmpty()) {
                    val res = cached.response
                    nextPageSec = res.nextPage()
                    val resolved = if (res.hasStation()) res.station else station
                    val hinted =
                        if (platformHintPending && res.quaysList.isNotEmpty()) {
                            platformHintPending = false
                            resolvePlatformHint(initialPlatform, res.quaysList) ?: uiState.selectedPlatformKey
                        } else {
                            uiState.selectedPlatformKey
                        }
                    uiState =
                        uiState.copy(
                            selectedPlatformKey = hinted,
                            isLoading = false,
                            isRefreshing = true,
                            isLoadingLater = false,
                            laterLoadFailed = false,
                            error = null,
                            isOffline = false,
                            resolvedStation = resolved,
                            realtime = res.realtime,
                            allRows = cached.rows,
                            quays = res.quaysList,
                            platformOptions = buildPlatformFilterOptions(res.quaysList, cached.rows),
                            relatedStations = extractRelatedStations(resolved.id.ifEmpty { station.id }, res.quaysList),
                            lastLoadedMs = cached.atMs,
                            hasMoreServerPages = cached.hasMore,
                        )
                } else {
                    uiState =
                        uiState.copy(
                            isLoading = uiState.allRows.isEmpty(),
                            isRefreshing = uiState.allRows.isNotEmpty(),
                            isLoadingLater = false,
                            laterLoadFailed = false,
                            error = null,
                        )
                }
            } else {
                uiState =
                    uiState.copy(
                        isLoading = uiState.allRows.isEmpty(),
                        isRefreshing = uiState.allRows.isNotEmpty(),
                        isLoadingLater = false,
                        laterLoadFailed = false,
                        error = null,
                    )
            }
        } else {
            uiState = uiState.copy(isRefreshing = true)
        }

        try {
            val answer = fetchDeparturesWithFallback(dataSource, station.id)
            currentCoroutineContext().ensureActive()
            val decision = primary.finish(myGen, success = true, allowStore = true) ?: return null
            val now = engineNowMs()
            val response = cache.cancellations.mark(answer, now)
            val rows = mergeDepartures(response, now)
            val loadedAt = clockMs()
            val resolved = if (response.hasStation()) response.station else station
            val canonicalId = resolved.id.ifEmpty { station.id }
            if (!silent) moreAfterPage = null
            val page =
                boardPage(
                    current = if (silent) uiState.allRows else emptyList(),
                    tail = pagedKeys,
                    incoming = rows,
                    count = response.departuresCount,
                    nowMs = now,
                    later = false,
                    more = moreAfterPage,
                )
            if (decision.store) cache.put(station.id, response, rows, loadedAt, page.primaryMore)
            pagedKeys = page.tail
            nextPageSec =
                if (silent && pagedKeys.isNotEmpty()) listOfNotNull(nextPageSec, response.nextPage()).maxOrNull()
                else response.nextPage()
            answeredPrimaryGen = myGen
            val hintedKey =
                if (platformHintPending) {
                    platformHintPending = false
                    resolvePlatformHint(initialPlatform, response.quaysList) ?: uiState.selectedPlatformKey
                } else {
                    uiState.selectedPlatformKey
                }
            uiState =
                uiState.copy(
                    selectedPlatformKey = hintedKey,
                    isLoading = false,
                    isRefreshing = false,
                    error = null,
                    staleSinceMs = null,
                    isOffline = false,
                    laterLoadFailed = if (silent) uiState.laterLoadFailed else false,
                    resolvedStation = resolved,
                    realtime = response.realtime,
                    allRows = page.rows,
                    quays = response.quaysList,
                    platformOptions = buildPlatformFilterOptions(response.quaysList, page.rows),
                    relatedStations = extractRelatedStations(canonicalId, response.quaysList),
                    lastLoadedMs = loadedAt,
                    hasMoreServerPages = page.more,
                )
            return loadedAt
        } catch (ce: CancellationException) {
            if (primary.cancel(myGen)) {
                uiState = uiState.afterCancelledLoad()
            }
            throw ce
        } catch (err: Throwable) {
            val failure = primary.finish(myGen, success = false, kept = uiState.allRows.isNotEmpty()) ?: return null
            val offlineNow = isOffline ?: networkOffline
            uiState =
                if (failure.stale) {
                    uiState.copy(
                        isLoading = false,
                        isRefreshing = false,
                        isOffline = offlineNow,
                        staleSinceMs = uiState.staleSinceMs ?: uiState.lastLoadedMs ?: clockMs(),
                    )
                } else {
                    val why = (err as? KanteException)?.closedReason?.readable()
                    val message =
                        when {
                            // (why the app has no timetable of its own: a connection alone would not change that)
                            why != null -> why
                            offlineNow -> "No connection"
                            (err as? KanteException)?.notReady == true -> TIMETABLE_LATER
                            classifyRpcFailure(err) == RpcFailureKind.NOT_FOUND -> "Stop not found"
                            else -> "Departures could not be loaded."
                        }
                    uiState.copy(
                        isLoading = false,
                        isRefreshing = false,
                        isOffline = offlineNow,
                        error = message,
                    )
                }
            return null
        } finally {
            changed++
        }
    }

    suspend fun loadLaterFromServer(isOffline: Boolean? = null): Boolean {
        val from = nextPageSec ?: return false
        val myLaterGen = later.start() ?: return false
        val startPrimaryGen = primaryGen
        uiState = uiState.copy(isLoadingLater = true, laterLoadFailed = false)
        try {
            val extraRes =
                fetchDeparturesWithFallback(
                    dataSource = dataSource,
                    stationId = station.id,
                    fromTimeSec = from,
                    limit = BOARD_SERVER_LIMIT,
                    topUp = 0,
                )
            currentCoroutineContext().ensureActive()
            later.finish(myLaterGen, success = true) ?: return false
            val now = engineNowMs()
            val extra = cache.cancellations.mark(extraRes, now, remember = primaryGen == startPrimaryGen)
            val page =
                boardPage(
                    current = uiState.allRows,
                    tail = pagedKeys,
                    incoming = mergeDepartures(extra, now),
                    count = extraRes.departuresCount,
                    nowMs = now,
                    later = true,
                    primaryStarted = primaryGen != startPrimaryGen,
                    primaryAnswered = answeredPrimaryGen > startPrimaryGen,
                )
            pagedKeys = page.tail
            nextPageSec = listOfNotNull(nextPageSec, extra.nextPage()).maxOrNull()
            moreAfterPage = page.more
            val quays = uiState.quays.ifEmpty { extraRes.quaysList }
            val offlineNow = isOffline ?: networkOffline
            val liveReturned = extraRes.realtime && page.canRestoreLive
            uiState =
                uiState.copy(
                    isLoadingLater = false,
                    realtime = uiState.realtime || liveReturned,
                    laterLoadFailed = false,
                    isOffline = if (uiState.staleSinceMs == null) false else offlineNow,
                    allRows = page.rows,
                    quays = quays,
                    platformOptions = buildPlatformFilterOptions(quays, page.rows),
                    visibleLimit = uiState.visibleLimit + BOARD_PAGE_STEP,
                    hasMoreServerPages = page.more,
                )
            return true
        } catch (ce: CancellationException) {
            if (later.cancel(myLaterGen)) {
                uiState = uiState.copy(isLoadingLater = false)
            }
            throw ce
        } catch (_: Throwable) {
            later.finish(myLaterGen, success = false) ?: return false
            // Keep existing live rows healthy (never set staleSinceMs); surface inline pagination retry instead.
            uiState =
                uiState.copy(
                    isLoadingLater = false,
                    laterLoadFailed = true,
                )
            return false
        }
    }
}

internal data class CachedBoard(
    val response: DeparturesResponse,
    val rows: List<BoardRow>,
    val atMs: Long,
    val hasMore: Boolean = false,
)

internal class BoardCache(
    private val ttlMs: Long = BOARD_RECENT_CACHE_MS,
    private val maxEntries: Int = 50,
) {
    private val entries = LinkedHashMap<String, CachedBoard>()
    val cancellations = BoardCancellations()

    private fun recent(ageMs: Long): Boolean = boardRefresh(ageMs, ttlMs)?.getBoolean("recent") == true

    @Synchronized
    fun get(stationId: String, nowMs: Long): CachedBoard? {
        val entry = entries[stationId] ?: return null
        if (!recent(nowMs - entry.atMs)) {
            entries.remove(stationId)
            return null
        }
        return entry
    }

    /** Every entry still within its TTL, keyed by the station id it was loaded for (expired ones are dropped). */
    @Synchronized
    fun fresh(nowMs: Long): Map<String, CachedBoard> {
        entries.entries.removeAll { !recent(nowMs - it.value.atMs) }
        return LinkedHashMap(entries)
    }

    @Synchronized
    fun put(
        stationId: String,
        response: DeparturesResponse,
        rows: List<BoardRow>,
        nowMs: Long,
        hasMore: Boolean = false,
    ) {
        if (entries.size >= maxEntries && !entries.containsKey(stationId)) {
            val oldest = entries.keys.firstOrNull()
            if (oldest != null) entries.remove(oldest)
        }
        entries[stationId] = CachedBoard(response, rows, nowMs, hasMore)
    }
}

internal object SharedBoardCache {
    val instance: BoardCache = BoardCache()
}

/**
 * Fetches departures for [stationId], falling back to the non-`Parent` station ID when the engine refuses a
 * `st:Parentch:1:sloid:...` ID (matching `engine-departures.ts`).
 */
internal suspend fun fetchDeparturesWithFallback(
    dataSource: BoardDataSource,
    stationId: String,
    fromTimeSec: Long? = null,
    limit: Int = BOARD_SERVER_LIMIT,
    topUp: Int = BOARD_TOP_UP_LIMIT,
): DeparturesResponse {
    fun buildReq(id: String): DeparturesRequest {
        val builder = DeparturesRequest.newBuilder().setStation(id).setLimit(limit)
        if (topUp > 0) builder.setTopUp(topUp)
        if (fromTimeSec != null) {
            builder.setTime(fromTimeSec.toInt())
        }
        return builder.build()
    }

    return try {
        dataSource.departures(buildReq(stationId))
    } catch (ce: CancellationException) {
        throw ce
    } catch (firstError: Throwable) {
        if (classifyRpcFailure(firstError) == RpcFailureKind.NOT_FOUND) {
            val fallbackId = StationIdentity.alternateId(stationId) ?: throw firstError
            dataSource.departures(buildReq(fallbackId))
        } else {
            throw firstError
        }
    }
}
