package app.omniroute.santiago.board

import kante.v1.Departure
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Quay
import kante.v1.QuayAccess
import kotlinx.coroutines.CancellationException

internal const val BOARD_INITIAL_LIMIT: Int = 12
internal const val BOARD_PAGE_STEP: Int = 12
internal const val BOARD_SERVER_LIMIT: Int = 200
internal const val BOARD_TOP_UP_LIMIT: Int = 6
internal const val BOARD_REFRESH_MS: Long = 30_000L
internal const val BOARD_EXPIRE_TICK_MS: Long = 5_000L
internal const val BOARD_RECENT_CACHE_MS: Long = 60_000L
internal const val BOARD_STALE_MS: Long = 75_000L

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
)

internal fun departureDedupKey(dep: Departure): String =
    "${dep.tripId}|${dep.serviceDate}|${dep.seq}"

/**
 * Converts a [DeparturesResponse] into sorted, deduplicated [BoardRow] items,
 * merging quay-specific `top_ups` (so quieter platforms retain departures when filtered).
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

    return merged
        .sortedBy { uint32ToLong(it.dep) }
        .map { d -> toBoardRow(d, quaysById[d.quayId]) }
}

internal fun toBoardRow(d: Departure, quay: Quay?): BoardRow {
    val line = if (d.hasLine()) d.line else null
    val number = if (d.hasNumber() && d.number.isNotBlank()) d.number.trim() else null
    val depSec = uint32ToLong(d.dep)
    val aimedDepSec = if (d.hasAimedDep()) uint32ToLong(d.aimedDep) else null
    val label = quay?.label?.trim().orEmpty()
    val planned = if (d.hasPlannedLabel() && d.plannedLabel.isNotBlank()) d.plannedLabel.trim() else null
    val changed = isPlatformChanged(label, planned)
    val mode = line?.mode?.takeIf { it != Mode.MODE_UNSPECIFIED }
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
        lateMin = delayMinutesFloor(depSec, aimedDepSec, d.live),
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
            val access = list.map { it.access }
                .firstOrNull { it != QuayAccess.QUAY_ACCESS_UNSPECIFIED }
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
 * Drops already-departed rows and applies platform & step-free wheelchair filtering.
 * When filtering by a platform, moved-away departures planned for that platform remain visible
 * with their platform-change warning (matching `platforms.ts`).
 */
internal fun filterVisibleRows(
    rows: List<BoardRow>,
    nowSec: Long,
    selectedPlatformKey: String?,
    wheelchairOnly: Boolean,
): FilteredBoardResult {
    // Keep rows that haven't departed yet (30 s grace matches Android widget & live boarding feel).
    val active = rows.filter { it.depSec >= nowSec - 30L }
    val afterWheelchair = if (wheelchairOnly) {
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
        row.platformKey == selectedPlatformKey ||
            (row.platformChanged && row.plannedPlatformKey == selectedPlatformKey)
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
    quays.firstOrNull { it.id == h || (it.sloid.isNotEmpty() && it.sloid == h) }?.let { q ->
        return platformKey(q.label).ifEmpty { null }
    }
    val key = platformKey(h)
    if (key.isEmpty()) return null
    return if (quays.isEmpty() || quays.any { platformKey(it.label) == key }) key else null
}

internal fun hasWheelchairAccessInfo(quays: List<Quay>): Boolean =
    quays.any { it.access != QuayAccess.QUAY_ACCESS_UNSPECIFIED }

internal fun combineBoardPages(existing: List<BoardRow>, extra: List<BoardRow>): List<BoardRow> {
    val byKey = LinkedHashMap<String, BoardRow>(existing.size + extra.size)
    for (row in existing) byKey[row.key] = row
    for (row in extra) byKey[row.key] = row
    return byKey.values.sortedBy { it.depSec }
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
 * Fetches departures for [stationId], falling back to the non-`Parent` station ID when the engine
 * refuses a `st:Parentch:1:sloid:...` ID (matching `engine-departures.ts`).
 */
internal suspend fun fetchDeparturesWithFallback(
    dataSource: BoardDataSource,
    stationId: String,
    fromTimeSec: Long? = null,
    limit: Int = BOARD_SERVER_LIMIT,
    topUp: Int = BOARD_TOP_UP_LIMIT,
): DeparturesResponse {
    fun buildReq(id: String): DeparturesRequest {
        val builder = DeparturesRequest.newBuilder()
            .setStation(id)
            .setLimit(limit)
            .setTopUp(topUp)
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
