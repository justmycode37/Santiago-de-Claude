package app.omniroute.santiago.board

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.omniroute.santiago.TIMETABLE_LATER
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.readable
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.Locale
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
import kotlinx.coroutines.launch

internal const val BOARD_INITIAL_LIMIT: Int = 12
internal const val BOARD_PAGE_STEP: Int = 12
internal const val BOARD_SERVER_LIMIT: Int = 200
internal const val BOARD_TOP_UP_LIMIT: Int = 6
internal const val BOARD_REFRESH_MS: Long = 30_000L
internal const val BOARD_EXPIRE_TICK_MS: Long = 5_000L
internal const val BOARD_RECENT_CACHE_MS: Long = 60_000L
internal const val BOARD_STALE_MS: Long = 75_000L

/**
 * Exact delay until the next visible departure-board state transition: a countdown minute flip, a departed row expiring
 * at `depSec + 31 s`, or the board crossing [BOARD_STALE_MS]. Returns null when there are no active rows and no pending
 * stale boundary.
 */
internal fun nextBoardTickDelayMs(
    rows: List<BoardRow>,
    visibleLimit: Int,
    lastLoadedMs: Long?,
    nowMs: Long,
    engineNowSec: Long,
): Long? {
    var soonestMs = Long.MAX_VALUE
    if (lastLoadedMs != null) {
        val untilStale = lastLoadedMs + BOARD_STALE_MS - nowMs + 1L
        if (untilStale > 0L) soonestMs = minOf(soonestMs, untilStale)
    }
    var seen = 0
    for (row in rows) {
        if (row.depSec < engineNowSec - 30L) continue
        val diff = row.depSec - engineNowSec
        val secUntilChange =
            if (diff < 60L) {
                (row.depSec + 31L - engineNowSec).coerceAtLeast(1L)
            } else {
                (diff % 60L) + 1L
            }
        soonestMs = minOf(soonestMs, secUntilChange * 1_000L)
        if (++seen >= visibleLimit) break
    }
    return if (soonestMs == Long.MAX_VALUE) null else soonestMs.coerceIn(1_000L, 60_000L)
}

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

/**
 * Converts a [DeparturesResponse] into sorted, deduplicated [BoardRow] items, merging quay-specific `top_ups` (so
 * quieter platforms retain departures when filtered).
 */
internal fun mergeDepartures(response: DeparturesResponse): List<BoardRow> {
    val quaysById = response.quaysList.associateBy { it.id }
    val seen = HashSet<String>()
    val merged = ArrayList<Departure>(response.departuresList.size + 16)

    for (d in response.departuresList) {
        if (seen.add(departureDedupKey(d))) {
            merged.add(d)
        }
    }
    for (topUp in response.topUpsList) {
        for (d in topUp.departuresList) {
            // Keep top-up departure only if it actually leaves from that quay (not moved elsewhere).
            if (d.quayId == topUp.quayId && seen.add(departureDedupKey(d))) {
                merged.add(d)
            }
        }
    }

    return merged.sortedBy { uint32ToLong(it.dep) }.map { d -> toBoardRow(d, quaysById[d.quayId]) }
}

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
    val grouped = LinkedHashMap<String, MutableList<Quay>>()
    for (q in quays) {
        val key = platformKey(q.label)
        if (key.isEmpty()) continue
        grouped.getOrPut(key) { mutableListOf() }.add(q)
    }
    // Also surface any planned platform keys from moved-away rows so users can filter by their platform.
    val rowNounByKey = rows.associate { it.platformKey to it.nounKey }
    return grouped.entries
        .sortedWith { a, b -> naturalPlatformComparator.compare(a.key, b.key) }
        .map { (key, list) ->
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

/**
 * Drops already-departed rows and applies platform & step-free wheelchair filtering. When filtering by a platform,
 * moved-away departures planned for that platform remain visible with their platform-change warning (matching
 * `platforms.ts`).
 */
internal fun filterVisibleRows(
    rows: List<BoardRow>,
    nowSec: Long,
    selectedPlatformKey: String?,
    wheelchairOnly: Boolean,
): FilteredBoardResult {
    // Keep rows that haven't departed yet (30 s grace matches Android widget & live boarding feel).
    val active = rows.filter { it.depSec >= nowSec - 30L }
    val afterWheelchair =
        if (wheelchairOnly) {
            active.filter { it.access == QuayAccess.QUAY_ACCESS_AUTONOMOUS }
        } else {
            active
        }

    if (selectedPlatformKey.isNullOrEmpty()) {
        return FilteredBoardResult(
            rows = afterWheelchair,
            showingOtherPlatforms = false,
            totalActiveCount = active.size,
        )
    }

    val onPlatform = afterWheelchair.filter { row ->
        row.platformKey == selectedPlatformKey || (row.platformChanged && row.plannedPlatformKey == selectedPlatformKey)
    }
    if (onPlatform.isNotEmpty() || afterWheelchair.isEmpty()) {
        return FilteredBoardResult(
            rows = onPlatform,
            showingOtherPlatforms = false,
            totalActiveCount = active.size,
        )
    }
    return FilteredBoardResult(
        rows = afterWheelchair,
        showingOtherPlatforms = true,
        totalActiveCount = active.size,
    )
}

/**
 * The platform filter for an external hint (map tap, deep link): a quay id or sloid is read as that quay's label,
 * anything else as a label ("7", "7A-D" → "7"). null when the hint is blank or names no known platform.
 */
internal fun resolvePlatformHint(hint: String?, quays: List<Quay>): String? {
    val h = hint?.trim().orEmpty()
    if (h.isEmpty()) return null
    quays
        .firstOrNull { it.id == h || (it.sloid.isNotEmpty() && it.sloid == h) }
        ?.let { q ->
            return platformKey(q.label).ifEmpty { null }
        }
    val key = platformKey(h)
    if (key.isEmpty()) return null
    return if (quays.isEmpty() || quays.any { platformKey(it.label) == key }) key else null
}

internal fun hasWheelchairAccessInfo(quays: List<Quay>): Boolean = quays.any {
    it.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED
}

internal fun combineBoardPages(existing: List<BoardRow>, extra: List<BoardRow>): List<BoardRow> {
    val byKey = LinkedHashMap<String, BoardRow>(existing.size + extra.size)
    for (row in existing) byKey[row.key] = row
    for (row in extra) byKey[row.key] = row
    return byKey.values.sortedBy { it.depSec }
}

/**
 * Groups visible chronologically-sorted departures into low-clutter time horizons in [SWISS_ZONE]:
 * - Imminent (`< 5 min`) under `"Leaves now"` when followed by later departures
 * - Near-term upcoming departures (`"Later"` after imminent, or `"Today"` when followed by next-day rows)
 * - Future clock-hour blocks (`"16:00"`, `"17:00"`) for departures >= 60 min ahead in later hours
 * - Next-day rollovers (`"Tomorrow"` or ISO date)
 *
 * When all visible departures fall into a single same-day bucket, returns one section with no heading so dense boards
 * stay completely clutter-free.
 */
internal fun groupBoardRows(rows: List<BoardRow>, nowSec: Long): List<BoardSection> {
    if (rows.isEmpty()) return emptyList()
    val nowZdt = Instant.ofEpochSecond(nowSec).atZone(SWISS_ZONE)
    val today = nowZdt.toLocalDate()
    val tomorrow = today.plusDays(1)
    val nowHourStartSec = nowZdt.truncatedTo(ChronoUnit.HOURS).toEpochSecond()

    data class BucketTag(
        val kind: BoardGroupKind,
        val key: String,
        val titleKey: String?,
        val clockHeading: String?,
    )

    var highestNearHourStartSec = nowHourStartSec
    val rawGroups = ArrayList<Pair<BucketTag, MutableList<BoardRow>>>()

    for (row in rows) {
        val zdt = Instant.ofEpochSecond(row.depSec).atZone(SWISS_ZONE)
        val date = zdt.toLocalDate()
        val delta = row.depSec - nowSec
        val hourStartSec = zdt.truncatedTo(ChronoUnit.HOURS).toEpochSecond()
        val tag =
            when {
                date.isAfter(today) -> {
                    if (date == tomorrow) {
                        BucketTag(BoardGroupKind.NEXT_DAY, "day:$date", "Tomorrow", null)
                    } else {
                        BucketTag(BoardGroupKind.NEXT_DAY, "day:$date", null, date.toString())
                    }
                }
                delta < 300L -> {
                    highestNearHourStartSec = maxOf(highestNearHourStartSec, hourStartSec)
                    BucketTag(BoardGroupKind.IMMINENT, "imminent", "Leaves now", null)
                }
                delta < 3600L || hourStartSec <= highestNearHourStartSec -> {
                    highestNearHourStartSec = maxOf(highestNearHourStartSec, hourStartSec)
                    BucketTag(BoardGroupKind.UPCOMING, "upcoming", null, null)
                }
                else -> {
                    val hourStr = String.format(Locale.ROOT, "%02d:00", zdt.hour)
                    BucketTag(BoardGroupKind.HOUR_BLOCK, "hour:$hourStartSec", null, hourStr)
                }
            }
        val last = rawGroups.lastOrNull()
        if (last != null && last.first.key == tag.key) {
            last.second.add(row)
        } else {
            rawGroups.add(tag to mutableListOf(row))
        }
    }

    if (rawGroups.size == 1) {
        val (onlyTag, list) = rawGroups[0]
        // Single same-day bucket needs no extra section title; next-day only board still names Tomorrow/date.
        val keepHeading = onlyTag.kind == BoardGroupKind.NEXT_DAY
        return listOf(
            BoardSection(
                key = onlyTag.key,
                kind = onlyTag.kind,
                titleKey = if (keepHeading) onlyTag.titleKey else null,
                clockHeading = if (keepHeading) onlyTag.clockHeading else null,
                rows = list,
            ),
        )
    }

    val hasImminent = rawGroups.any { it.first.kind == BoardGroupKind.IMMINENT }
    val hasNextDay = rawGroups.any { it.first.kind == BoardGroupKind.NEXT_DAY }
    val sameDayCount = rawGroups.count { it.first.kind != BoardGroupKind.NEXT_DAY }

    return rawGroups.map { (tag, list) ->
        val resolvedTitle =
            when {
                tag.kind == BoardGroupKind.UPCOMING && hasImminent -> "Later"
                tag.kind == BoardGroupKind.UPCOMING && hasNextDay && sameDayCount == 1 -> "Today"
                else -> tag.titleKey
            }
        BoardSection(
            key = tag.key,
            kind = tag.kind,
            titleKey = resolvedTitle,
            clockHeading = tag.clockHeading,
            rows = list,
        )
    }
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
                selectedPlatformKey = initialPlatform?.takeIf { ':' !in it }?.let(::platformKey)?.ifEmpty { null },
            ),
        )
        private set

    private var platformHintPending: Boolean = !initialPlatform.isNullOrBlank()
    private var primaryGen: Long = 0L
    /** The [primaryGen] of the request whose answer set the board last. */
    private var answeredPrimaryGen: Long = 0L
    private var laterGen: Long = 0L
    private var primaryJob: Job? = null
    private var laterJob: Job? = null
    private var networkOffline: Boolean = false
    private var pagedTailRows: List<BoardRow> = emptyList()
    private var hasLoadedLaterPages: Boolean = false
    private var serverPagesExhausted: Boolean = false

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
        primaryGen++
        laterGen++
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
        primaryGen++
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
        laterGen++
        prev?.cancel()
        val job = scope.launch {
            loadLaterFromServer(isOffline = isOffline)
        }
        laterJob = job
        return job
    }

    suspend fun loadBoard(silent: Boolean, isOffline: Boolean? = null): Long? {
        val myGen = ++primaryGen
        if (!silent) {
            // A full reload supersedes any in-flight pagination request.
            laterGen++
            laterJob?.cancel()
            laterJob = null
            val cached = cache.get(station.id, clockMs())
            if (cached != null && uiState.allRows.isEmpty()) {
                val activeCached = cached.rows.filter { it.depSec >= engineNowMs() / 1000L - 30L }
                if (activeCached.isNotEmpty()) {
                    val res = cached.response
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
                            hasMoreServerPages = res.departuresList.size >= BOARD_SERVER_LIMIT / 2,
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
            val response = fetchDeparturesWithFallback(dataSource, station.id)
            if (myGen != primaryGen) return null
            val rows = mergeDepartures(response)
            val loadedAt = clockMs()
            cache.put(station.id, response, rows, loadedAt)
            val resolved = if (response.hasStation()) response.station else station
            val canonicalId = resolved.id.ifEmpty { station.id }
            val primaryHasMore = response.departuresList.size >= BOARD_SERVER_LIMIT / 2
            val mergedRows: List<BoardRow>
            val nextHasMorePages: Boolean
            if (silent) {
                val activeCutoffSec = engineNowMs() / 1000L - 30L
                val freshKeys = rows.mapTo(HashSet(rows.size)) { it.key }
                val preservedTail = pagedTailRows.filter { it.depSec >= activeCutoffSec && it.key !in freshKeys }
                pagedTailRows = preservedTail
                // Fresh primary rows overwrite any overlapping keys from older paged pages.
                mergedRows = if (preservedTail.isEmpty()) rows else combineBoardPages(preservedTail, rows)
                nextHasMorePages =
                    when {
                        serverPagesExhausted -> false
                        hasLoadedLaterPages -> uiState.hasMoreServerPages
                        else -> primaryHasMore
                    }
            } else {
                pagedTailRows = emptyList()
                hasLoadedLaterPages = false
                serverPagesExhausted = false
                mergedRows = rows
                nextHasMorePages = primaryHasMore
            }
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
                    allRows = mergedRows,
                    quays = response.quaysList,
                    platformOptions = buildPlatformFilterOptions(response.quaysList, mergedRows),
                    relatedStations = extractRelatedStations(canonicalId, response.quaysList),
                    lastLoadedMs = loadedAt,
                    hasMoreServerPages = nextHasMorePages,
                )
            return loadedAt
        } catch (ce: CancellationException) {
            if (myGen == primaryGen) {
                uiState = uiState.afterCancelledLoad()
            }
            throw ce
        } catch (err: Throwable) {
            if (myGen != primaryGen) return null
            val offlineNow = isOffline ?: networkOffline
            val hadRows = uiState.allRows.isNotEmpty()
            uiState =
                if (hadRows) {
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
        }
    }

    suspend fun loadLaterFromServer(isOffline: Boolean? = null): Boolean {
        val lastDep = uiState.allRows.lastOrNull()?.depSec ?: return false
        val myLaterGen = ++laterGen
        val startPrimaryGen = primaryGen
        uiState = uiState.copy(isLoadingLater = true, laterLoadFailed = false)
        try {
            val extraRes =
                fetchDeparturesWithFallback(
                    dataSource = dataSource,
                    stationId = station.id,
                    fromTimeSec = lastDep + 1L,
                    limit = BOARD_SERVER_LIMIT,
                    topUp = 0,
                )
            if (myLaterGen != laterGen) return false
            val extraRows = mergeDepartures(extraRes)
            val pagedKeys = pagedTailRows.mapTo(HashSet(pagedTailRows.size)) { it.key }
            val primaryKeys =
                uiState.allRows.mapNotNullTo(HashSet(uiState.allRows.size)) { row ->
                    if (row.key in pagedKeys) null else row.key
                }
            val primaryAdvanced = primaryGen != startPrimaryGen
            val rowsToApply =
                if (primaryAdvanced) {
                    extraRows.filterNot { it.key in primaryKeys }
                } else {
                    extraRows
                }
            val combined = combineBoardPages(uiState.allRows, rowsToApply)
            val added = combined.size > uiState.allRows.size
            val tailUpdates = extraRows.filterNot { it.key in primaryKeys }
            pagedTailRows = combineBoardPages(pagedTailRows, tailUpdates)
            val morePages = added && extraRes.departuresList.size >= BOARD_SERVER_LIMIT / 2
            hasLoadedLaterPages = true
            serverPagesExhausted = !morePages
            val quays = uiState.quays.ifEmpty { extraRes.quaysList }
            val offlineNow = isOffline ?: networkOffline
            // Live data can be back before the next refresh: the header says so once such a page is on the board. A
            // page
            // never takes it away (the rows above keep their live times until a refresh answers), and one asked before
            // the answer now shown has nothing newer to say.
            val liveReturned = extraRes.realtime && rowsToApply.isNotEmpty() && answeredPrimaryGen <= startPrimaryGen
            uiState =
                uiState.copy(
                    isLoadingLater = false,
                    realtime = uiState.realtime || liveReturned,
                    laterLoadFailed = false,
                    isOffline = if (uiState.staleSinceMs == null) false else offlineNow,
                    allRows = combined,
                    quays = quays,
                    platformOptions = buildPlatformFilterOptions(quays, combined),
                    visibleLimit = uiState.visibleLimit + BOARD_PAGE_STEP,
                    hasMoreServerPages = morePages,
                )
            return true
        } catch (ce: CancellationException) {
            if (myLaterGen == laterGen) {
                uiState = uiState.copy(isLoadingLater = false)
            }
            throw ce
        } catch (_: Throwable) {
            if (myLaterGen != laterGen) return false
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
)

internal class BoardCache(
    private val ttlMs: Long = BOARD_RECENT_CACHE_MS,
    private val maxEntries: Int = 50,
) {
    private val entries = LinkedHashMap<String, CachedBoard>()

    @Synchronized
    fun get(stationId: String, nowMs: Long): CachedBoard? {
        val entry = entries[stationId] ?: return null
        if (nowMs - entry.atMs >= ttlMs) {
            entries.remove(stationId)
            return null
        }
        return entry
    }

    /** Every entry still within its TTL, keyed by the station id it was loaded for (expired ones are dropped). */
    @Synchronized
    fun fresh(nowMs: Long): Map<String, CachedBoard> {
        entries.entries.removeAll { nowMs - it.value.atMs >= ttlMs }
        return LinkedHashMap(entries)
    }

    @Synchronized
    fun put(stationId: String, response: DeparturesResponse, rows: List<BoardRow>, nowMs: Long) {
        if (entries.size >= maxEntries && !entries.containsKey(stationId)) {
            val oldest = entries.keys.firstOrNull()
            if (oldest != null) entries.remove(oldest)
        }
        entries[stationId] = CachedBoard(response, rows, nowMs)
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
        val builder = DeparturesRequest.newBuilder().setStation(id).setLimit(limit).setTopUp(topUp)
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
        if ("Parent" in stationId && classifyRpcFailure(firstError) == RpcFailureKind.NOT_FOUND) {
            val fallbackId = stationId.replace("Parent", "")
            dataSource.departures(buildReq(fallbackId))
        } else {
            throw firstError
        }
    }
}
