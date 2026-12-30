package app.omniroute.santiago.board

import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Thin abstraction over [KanteClient] limited strictly to the RPCs needed by the departure board, trip detail, and
 * train formation views. Keeping this internal allows unit tests to exercise caching, retry and live refresh logic
 * without instantiating network transports.
 */
internal interface BoardDataSource {
    val localOnly: Boolean
        get() = false

    /** How often the engine in the app was opened, where a board waits for that. */
    val opened: StateFlow<Int>?
        get() = null

    /** It should be open: it is tried again, unless that was just done. */
    fun reopen() {}

    suspend fun departures(request: DeparturesRequest): DeparturesResponse

    suspend fun getTrip(request: TripRequest): Trip

    /** For a ride whose times are known: not by the timetable alone. */
    suspend fun liveTrip(request: TripRequest): Trip = getTrip(request)

    suspend fun getFormation(request: FormationRequest): Formation
}

internal class KanteBoardDataSource(
    private val client: KanteClient,
    override val localOnly: Boolean = false,
) : BoardDataSource {
    private val local = client.local

    override val opened = local?.opened

    override fun reopen() {
        if (local?.isReady == false) local.again()
    }

    override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
        if (localOnly) client.cachedDepartures(request) else client.departures(request)

    override suspend fun getTrip(request: TripRequest): Trip =
        if (localOnly) client.cachedTrip(request) else client.getTrip(request)

    override suspend fun liveTrip(request: TripRequest): Trip =
        if (localOnly) client.cachedTrip(request, liveOnly = true) else client.liveTrip(request)

    override suspend fun getFormation(request: FormationRequest): Formation {
        if (localOnly) throw KanteException(9, "No local train formation.")
        return client.getFormation(request)
    }
}

internal enum class RpcFailureKind {
    /** The engine cannot ask for formations: it has no key (FAILED_PRECONDITION). */
    NO_KEY,
    /** Requested station, trip, or formation does not exist (NOT_FOUND / INVALID_ARGUMENT). */
    NOT_FOUND,
    /** Transient network, timeout, unavailable, or rate-limit failure worth retrying. */
    TRANSIENT,
}

/**
 * Classifies gRPC / transport failures using [KanteException.code] when available (gRPC codes: 3=INVALID_ARGUMENT,
 * 5=NOT_FOUND, 9=FAILED_PRECONDITION), falling back to status-name matching on generic throwables.
 */
internal fun classifyRpcFailure(throwable: Throwable): RpcFailureKind {
    var current: Throwable? = throwable
    var depth = 0
    while (current != null && depth < 6) {
        if (current is KanteException) {
            return when (current.code) {
                9 -> RpcFailureKind.NO_KEY
                3,
                5 -> RpcFailureKind.NOT_FOUND
                else -> RpcFailureKind.TRANSIENT
            }
        }
        current = current.cause
        depth++
    }

    current = throwable
    val combined = buildString {
        var d = 0
        while (current != null && d < 6) {
            append(current.javaClass.name).append(' ')
            current.message?.let { append(it).append(' ') }
            current = current.cause
            d++
        }
    }
        .uppercase()

    return when {
        "FAILED_PRECONDITION" in combined || "FAILEDPRECONDITION" in combined -> RpcFailureKind.NO_KEY
        "NOT_FOUND" in combined ||
            "NOTFOUND" in combined ||
            "INVALID_ARGUMENT" in combined ||
            "INVALIDARGUMENT" in combined -> RpcFailureKind.NOT_FOUND
        else -> RpcFailureKind.TRANSIENT
    }
}

/**
 * While a board waits for the timetable of the app ([isWaiting]) it is loaded again now and then, for a minute. After
 * that it is left to who looks at it, and to the engine: once that was opened it is loaded again.
 */
internal suspend fun awaitTimetable(source: BoardDataSource, isWaiting: () -> Boolean, load: suspend () -> Unit) {
    var seen = source.opened?.value ?: 0
    var pause = AGAIN_MS
    var left = AGAIN_FOR_MS
    while (isWaiting()) {
        if (left <= 0) (source.opened ?: return).first { it > seen }
        else {
            withTimeoutOrNull(pause) { source.opened?.first { it > seen } ?: awaitCancellation() }
            left -= pause
            pause = (pause * 2).coerceAtMost(AGAIN_MOST_MS)
        }
        seen = source.opened?.value ?: 0
        source.reopen()
        load()
    }
}

private const val AGAIN_MS = 2_000L
private const val AGAIN_MOST_MS = 16_000L
private const val AGAIN_FOR_MS = 60_000L
