package app.omniroute.santiago.board

import app.omniroute.santiago.indoor.SignMatch
import app.omniroute.santiago.kante.EngineClock

/**
 * The live departures the board sheet last loaded for [stationId], for reading departure boards on signs
 * ([SignMatch.match]). Reads [SharedBoardCache] only: no request is made, and an empty list means none is known.
 *
 * [stationId] is the engine's station id ("st:Parentch:1:sloid:7000"), its child id ("st:ch:1:sloid:7000") or the UIC
 * number ("8507000"): these name the same Swiss station, so a board loaded under any of them counts. Other ids
 * (non-Swiss, model keys) match the board's own id only. Only departures from that station's own quays are given (not a
 * nearby bus stop the board lists alongside), and none that is cancelled or already gone. A board older than the
 * cache's TTL ([BOARD_RECENT_CACHE_MS]) is stale and gives nothing.
 */
internal fun cachedSignDepartures(stationId: String): List<SignMatch.Departure> =
    cachedSignDepartures(
        stationId,
        SharedBoardCache.instance,
        System.currentTimeMillis(),
        EngineClock.fromPhone(System.currentTimeMillis()) / 1000L,
    )

internal fun cachedSignDepartures(
    stationId: String,
    cache: BoardCache,
    phoneNowMs: Long,
    engineNowSec: Long,
): List<SignMatch.Departure> {
    val wanted = stationId.trim()
    if (wanted.isEmpty()) return emptyList()
    val wantedUic = uicOf(wanted)
    val board =
        cache
            .fresh(phoneNowMs)
            .entries
            .filter { (key, entry) ->
                val resolved = if (entry.response.hasStation()) entry.response.station.id else ""
                key == wanted ||
                    resolved == wanted ||
                    (wantedUic != null && (uicOf(key) == wantedUic || uicOf(resolved) == wantedUic))
            }
            .maxByOrNull { it.value.atMs }
            ?.value ?: return emptyList()
    val ownIds = setOfNotNull(wanted, board.response.takeIf { it.hasStation() }?.station?.id)
    return board.rows
        .asSequence()
        .filter { !it.cancelled && it.depSec >= engineNowSec - DEPARTED_GRACE_S }
        .filter { row ->
            val q = row.quay ?: return@filter true
            val quayUic = uicOf(q.stationId, q.sloid, q.id)
            when {
                wantedUic != null && quayUic != null -> quayUic == wantedUic
                q.stationId.isBlank() -> true
                else -> q.stationId in ownIds
            }
        }
        .map { row ->
            SignMatch.Departure(
                platform = row.platformLabel.ifBlank { null },
                line = row.lineLabel.ifBlank { null },
                to = row.headsign.ifBlank { null },
            )
        }
        .distinct()
        .toList()
}

/** As the board: a departure stays listed for 30 s after its time. */
private const val DEPARTED_GRACE_S = 30L
