package app.omniroute.santiago.board

import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.Trip
import kante.v1.TripRequest

/**
 * Thin abstraction over [KanteClient] limited strictly to the RPCs needed by the departure board, trip detail, and
 * train formation views. Keeping this internal allows unit tests to exercise caching, retry, fallback, and live refresh
 * logic without instantiating network transports.
 */
internal interface BoardDataSource {
    suspend fun departures(request: DeparturesRequest): DeparturesResponse

    suspend fun getTrip(request: TripRequest): Trip

    /** For a ride whose times are known: not by the timetable alone. */
    suspend fun liveTrip(request: TripRequest): Trip = getTrip(request)

    suspend fun getFormation(request: FormationRequest): Formation
}

internal class KanteBoardDataSource(
    private val client: KanteClient,
) : BoardDataSource {
    override suspend fun departures(request: DeparturesRequest): DeparturesResponse = client.departures(request)

    override suspend fun getTrip(request: TripRequest): Trip = client.getTrip(request)

    override suspend fun liveTrip(request: TripRequest): Trip = client.liveTrip(request)

    override suspend fun getFormation(request: FormationRequest): Formation = client.getFormation(request)
}

internal enum class RpcFailureKind {
    /** Engine has no formation key or does not implement the RPC (FAILED_PRECONDITION / UNIMPLEMENTED). */
    NO_KEY,
    /** Requested station, trip, or formation does not exist (NOT_FOUND / INVALID_ARGUMENT). */
    NOT_FOUND,
    /** Transient network, timeout, unavailable, or rate-limit failure worth retrying. */
    TRANSIENT,
}

/**
 * Classifies gRPC / transport failures using [KanteException.code] when available (gRPC codes: 3=INVALID_ARGUMENT,
 * 5=NOT_FOUND, 9=FAILED_PRECONDITION, 12=UNIMPLEMENTED), falling back to status-name matching on generic throwables.
 */
internal fun classifyRpcFailure(throwable: Throwable): RpcFailureKind {
    var current: Throwable? = throwable
    var depth = 0
    while (current != null && depth < 6) {
        if (current is KanteException) {
            return when (current.code) {
                9,
                12 -> RpcFailureKind.NO_KEY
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
        "FAILED_PRECONDITION" in combined || "FAILEDPRECONDITION" in combined || "UNIMPLEMENTED" in combined ->
            RpcFailureKind.NO_KEY
        "NOT_FOUND" in combined ||
            "NOTFOUND" in combined ||
            "INVALID_ARGUMENT" in combined ||
            "INVALIDARGUMENT" in combined -> RpcFailureKind.NOT_FOUND
        else -> RpcFailureKind.TRANSIENT
    }
}
