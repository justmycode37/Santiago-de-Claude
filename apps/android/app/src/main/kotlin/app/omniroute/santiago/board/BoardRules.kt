package app.omniroute.santiago.board

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.Locale
import kante.v1.Departure
import kante.v1.DeparturesResponse
import kante.v1.Quay
import kante.v1.QuayAccess
import org.json.JSONArray
import org.json.JSONObject

private fun boardRule(name: String, query: JSONObject): Any? = Rules.ask(RuleName.BOARD, JSONObject().put(name, query))

internal fun boardRefresh(ageMs: Long? = null, ttlMs: Long? = null, pending: Boolean = false): JSONObject? =
    boardRule("refresh", JSONObject().put("ageMs", ageMs).put("ttlMs", ttlMs).put("pending", pending)) as? JSONObject

internal fun shouldRefreshBoardOnReconnect(state: BoardUiState, nowMs: Long): Boolean =
    boardRefresh(
            ageMs = state.lastLoadedMs?.let { nowMs - it },
            pending =
                state.error != null ||
                    state.staleSinceMs != null ||
                    (state.isLoading && state.allRows.isEmpty()) ||
                    state.isRefreshing,
        )
        ?.getBoolean("reconnect") == true

internal fun nextBoardTickDelayMs(
    rows: List<BoardRow>,
    visibleLimit: Int,
    lastLoadedMs: Long?,
    nowMs: Long,
    engineNowSec: Long,
): Long? {
    val query =
        JSONObject()
            .put("times", JSONArray(rows.map { it.depSec }))
            .put("limit", visibleLimit)
            .put("ageMs", lastLoadedMs?.let { nowMs - it })
            .put("now", engineNowSec)
    return (boardRule("tick", query) as? Number)?.toLong()
}

private fun Departure.call(): JSONObject =
    JSONObject()
        .put("id", if (tripId.isEmpty()) null else departureDedupKey(this))
        .put("dep", uint32ToLong(dep))
        .put("cancelled", cancelled)
        .put("quay", quayId)

private fun <T> JSONArray.select(input: List<T>): List<T> = List(length()) { input[getInt(it)] }

/** State belongs to the board cache. The engine decides what a newer answer can reinstate. */
internal class BoardCancellations {
    private var state: JSONObject? = null

    /** Keep one request-local row array for cancellation memory and ordering. */
    fun markAndMerge(
        response: DeparturesResponse,
        nowMs: Long,
        remember: Boolean = true,
    ): Pair<DeparturesResponse, List<BoardRow>> {
        val rows: JSONArray
        val updated =
            synchronized(this) {
                rows = response.calls()
                mark(response, rows, nowMs, remember)
            }
        return updated to mergeDepartures(updated, nowMs, rows)
    }

    private fun mark(
        response: DeparturesResponse,
        rows: JSONArray,
        nowMs: Long,
        remember: Boolean,
    ): DeparturesResponse {
        val query =
            JSONObject().put("rows", rows).put("state", state).put("now", nowMs / 1000.0).put("live", response.realtime)
        val answer = boardRule("mark", query) as? JSONObject ?: return response
        if (remember) state = answer.getJSONObject("state")
        val marked = answer.getJSONArray("marked")
        if (marked.length() == 0) return response
        val indices = List(marked.length()) { marked.getInt(it) }.toSet()
        for (i in indices) rows.getJSONObject(i).put("cancelled", true)
        val result = response.toBuilder()
        response.departuresList.forEachIndexed { i, d ->
            if (i in indices) result.setDepartures(i, d.toBuilder().setCancelled(true))
        }
        var offset = response.departuresCount
        response.topUpsList.forEachIndexed { i, group ->
            val copy = group.toBuilder()
            group.departuresList.forEachIndexed { j, d ->
                if (offset + j in indices) copy.setDepartures(j, d.toBuilder().setCancelled(true))
            }
            result.setTopUps(i, copy)
            offset += group.departuresCount
        }
        return result.build()
    }
}

private fun DeparturesResponse.calls() =
    JSONArray().apply {
        departuresList.forEach { put(it.call()) }
        topUpsList.forEach { group -> group.departuresList.forEach { put(it.call()) } }
    }

/** Android preloads all platform filters from one response. */
internal fun mergeDepartures(response: DeparturesResponse, nowMs: Long? = null): List<BoardRow> =
    mergeDepartures(response, nowMs, response.calls())

private fun mergeDepartures(response: DeparturesResponse, nowMs: Long?, rows: JSONArray): List<BoardRow> {
    val quays = response.quaysList.associateBy { it.id }
    val departures =
        if (response.topUpsCount == 0) response.departuresList
        else
            response.departuresList.toMutableList().apply {
                for (group in response.topUpsList) {
                    for (d in group.departuresList) {
                        rows.getJSONObject(size).put("topUp", group.quayId)
                        add(d)
                    }
                }
            }
    val query = JSONObject().put("rows", rows).put("all", true).put("now", nowMs?.div(1000.0))
    val order = boardRule("order", query) as? JSONArray
    return (order?.select(departures) ?: response.departuresList).map { toBoardRow(it, quays[it.quayId]) }
}

internal fun resolvePlatformHint(hint: String?, quays: List<Quay>): String? {
    if (hint == null) return null
    val places = quays.map { JSONObject().put("id", it.id).put("sloid", it.sloid).put("label", it.label) }
    return boardRule("hint", JSONObject().put("hint", hint).put("quays", JSONArray(places))) as? String
}

internal fun groupedQuays(quays: List<Quay>): List<Pair<String, List<Quay>>> {
    val query = JSONObject().put("keys", JSONArray(quays.map { it.label }))
    val groups = boardRule("platforms", query) as? JSONArray ?: return emptyList()
    return List(groups.length()) { i ->
        val group = groups.getJSONObject(i)
        group.getString("key") to group.getJSONArray("indices").select(quays)
    }
}

internal fun filterVisibleRows(
    rows: List<BoardRow>,
    nowSec: Long,
    selectedPlatformKey: String?,
    wheelchairOnly: Boolean,
    limit: Int? = null,
): FilteredBoardResult {
    val items = rows.map { row ->
        JSONObject()
            .put("dep", row.depSec)
            .put("label", row.platformLabel)
            .put("planned", row.plannedLabel)
            .put("stepFree", row.access == QuayAccess.QUAY_ACCESS_AUTONOMOUS)
    }
    val query =
        JSONObject()
            .put("rows", JSONArray(items))
            .put("now", nowSec)
            .put("limit", limit)
            .put("wheelchair", wheelchairOnly)
    if (!selectedPlatformKey.isNullOrEmpty()) query.put("edge", JSONObject().put("key", selectedPlatformKey))
    val page = boardRule("list", query) as? JSONObject ?: return FilteredBoardResult(emptyList(), false, 0, false)
    val visible = page.getJSONArray("rows")
    return FilteredBoardResult(
        rows = List(visible.length()) { rows[visible.getJSONObject(it).getInt("index")] },
        showingOtherPlatforms = page.getBoolean("others"),
        totalActiveCount = page.getInt("active"),
        hasMore = page.getBoolean("more"),
    )
}

private fun clock(sec: Long) = Instant.ofEpochSecond(sec).atZone(SWISS_ZONE)

private fun sectionTime(sec: Long): JSONObject {
    val zdt = clock(sec)
    return JSONObject()
        .put("dep", sec)
        .put("day", zdt.toLocalDate().toEpochDay())
        .put("hour", zdt.truncatedTo(ChronoUnit.HOURS).toEpochSecond())
}

internal fun groupBoardRows(rows: List<BoardRow>, nowSec: Long): List<BoardSection> {
    val query = JSONObject().put("now", sectionTime(nowSec)).put("rows", JSONArray(rows.map { sectionTime(it.depSec) }))
    val groups = boardRule("sections", query) as? JSONArray ?: return emptyList()
    return List(groups.length()) { i ->
        val group = groups.getJSONObject(i)
        val first = group.getInt("start")
        val title = group.getString("title")
        BoardSection(
            key = group.getString("key"),
            kind = BoardGroupKind.valueOf(group.getString("kind")),
            titleKey =
                when (title) {
                    "tomorrow" -> "Tomorrow"
                    "today" -> "Today"
                    "now" -> "Leaves now"
                    "later" -> "Later"
                    else -> null
                },
            clockHeading =
                when (title) {
                    "date" -> clock(rows[first].depSec).toLocalDate().toString()
                    "hour" -> String.format(Locale.ROOT, "%02d:00", clock(rows[first].depSec).hour)
                    else -> null
                },
            rows = rows.subList(first, group.getInt("end")),
        )
    }
}

internal data class BoardPage(
    val rows: List<BoardRow>,
    val tail: Set<String>,
    val more: Boolean,
    val primaryMore: Boolean,
    val canRestoreLive: Boolean,
)

internal fun boardPage(
    current: List<BoardRow>,
    tail: Set<String>,
    incoming: List<BoardRow>,
    count: Int,
    nowMs: Long,
    later: Boolean,
    more: Boolean? = null,
    primaryStarted: Boolean = false,
    primaryAnswered: Boolean = false,
): BoardPage {
    fun call(row: BoardRow) = JSONObject().put("id", row.key).put("dep", row.depSec)
    val query =
        JSONObject()
            .put("current", JSONArray(current.map { call(it).put("tail", it.key in tail) }))
            .put("incoming", JSONArray(incoming.map(::call)))
            .put("count", count)
            .put("now", nowMs / 1000.0)
            .put("later", later)
            .put("more", more)
            .put("primaryStarted", primaryStarted)
            .put("primaryAnswered", primaryAnswered)
    val page = boardRule("page", query) as? JSONObject ?: return BoardPage(incoming, emptySet(), false, false, false)
    val rows = current + incoming
    return BoardPage(
        page.getJSONArray("rows").select(rows),
        page.getJSONArray("tail").select(rows).mapTo(mutableSetOf()) { it.key },
        page.getBoolean("more"),
        page.getBoolean("primaryMore"),
        page.getBoolean("canRestoreLive"),
    )
}
