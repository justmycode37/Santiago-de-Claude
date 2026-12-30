package app.omniroute.santiago.kante

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.network.SharedHttp
import com.google.protobuf.CodedInputStream
import com.google.protobuf.MessageLite
import com.google.protobuf.Parser
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit
import kante.v1.*
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** The server: shared/server.json, or what a developer gave a debug build (build.gradle). */
internal const val ENGINE = BuildConfig.ENGINE

internal fun usesEngineClock(baseUrl: String, customHttp: Boolean): Boolean =
    !customHttp && baseUrl.trimEnd('/') == ENGINE

/**
 * Transit queries use the on-device engine. Metadata and coach formations use binary gRPC-Web on the configured host.
 * The transport rejects redirects and never stores cookies or responses.
 */
class KanteClient
internal constructor(
    baseUrl: String = ENGINE,
    http: OkHttpClient? = null,
    internal val local: LocalEngine? = null,
) {
    // A custom URL, trust configuration or interceptor must never set the shared transit clock.
    private val syncClock = usesEngineClock(baseUrl, customHttp = http != null)
    private val service = baseUrl.trimEnd('/').toHttpUrl().newBuilder().addPathSegment("kante.v1.Engine").build()
    // Defer OkHttp/TLS initialization until the first network call on Dispatchers.IO.
    private val client by lazy {
        (http ?: SharedHttp.client)
            .newBuilder()
            .followRedirects(false)
            .followSslRedirects(false)
            .cookieJar(CookieJar.NO_COOKIES)
            .cache(null)
            .connectTimeout(8, TimeUnit.SECONDS)
            .writeTimeout(8, TimeUnit.SECONDS)
            .readTimeout(EnginePolicy.RPC_MS, TimeUnit.MILLISECONDS)
            .build()
    }

    suspend fun getMeta(request: MetaRequest = MetaRequest.getDefaultInstance()): Meta =
        try {
            remote(request, Meta.parser(), EnginePolicy.META_MS).also { said ->
                local?.let { engine -> withContext(Dispatchers.IO) { engine.keepMeta(said.toByteArray()) } }
            }
        } catch (e: KanteException) {
            keptMeta() ?: throw e
        }

    /** For the engine in the app while the server does not answer: what it said last. */
    private suspend fun keptMeta(): Meta? {
        val local = local?.takeIf { it.isReady } ?: return null
        val kept =
            try {
                withContext(Dispatchers.IO) { local.meta }?.let(Meta::parseFrom) ?: return null
            } catch (_: IOException) {
                return null
            }
        return kept.toBuilder().clearRealtime().build()
    }

    /**
     * A trip from or to these places is likely to be asked for next: the engine in the app gets ready for it. [wakes]:
     * also when it sleeps because nobody has asked for a while.
     */
    internal fun prepare(request: PlanRequest, wakes: Boolean) {
        if (local?.isReady == true) local.prepare(request.toByteArray(), wakes)
    }

    suspend fun search(request: SearchRequest): SearchResponse = query("Search", request, SearchResponse.parser())

    suspend fun reverse(request: ReverseRequest): Place =
        query(if (request.canLoadStationData()) "Reverse" else EnginePolicy.cachedReverse, request, Place.parser())

    /** With what the engine is asked with again kept as it came: what is measured here never goes to it. */
    internal suspend fun plan(approved: PublicPlan): PlanResponse =
        query("Plan", approved.request, PlanResponse.parser()).held()

    /** Ask immediately so the engine can wake or decline. Opening has its own limit. */
    private suspend fun LocalEngine.planLocally(method: String, request: ByteArray): LocalEngine.Answer {
        var came: LocalEngine.Answer? = null
        var said: LocalEngine.Answer? = null
        try {
            said = coroutineScope {
                val answer = async { ask(method, request, alone = true).also { came = it } }
                val timeout = async {
                    // (the engine says itself after 55 s that it is not ready yet)
                    val opened =
                        withTimeoutOrNull(EnginePolicy.REOPEN_PLAN_MS) { state.first { it == LocalEngine.State.Open } }
                    if (opened == null && closedReason.value == LocalEngine.ClosedReason.None) LocalEngine.Answer.Later
                    else {
                        if (opened != null) delay(EnginePolicy.LOCAL_PLAN_MS)
                        LocalEngine.Answer.None
                    }
                }
                try {
                    select<LocalEngine.Answer> {
                        answer.onAwait { it }
                        timeout.onAwait { it }
                    }
                } finally {
                    answer.cancel()
                    timeout.cancel()
                }
            }
            return said
        } finally {
            // (one that came when nobody waited any more)
            if (came !== said) came?.close()
        }
    }

    private val timetable = Channel<Unit>(Channel.CONFLATED)
    internal val timetableOnly = timetable.receiveAsFlow()
    private var withoutLive = false

    @Synchronized
    private fun note(answer: LocalEngine.Answer.Done) {
        if (answer.isLate && !withoutLive) timetable.trySend(Unit)
        if (answer.isLive || answer.isLate) withoutLive = !answer.isLive
    }

    /** All transit queries stay in Rust. Cached methods additionally forbid requesting missing geographic files. */
    private suspend fun <T : MessageLite> query(
        method: String,
        request: MessageLite,
        parser: Parser<T>,
        liveOnly: Boolean = false,
    ): T {
        val local = local ?: throw KanteException(14, "No local timetable.")
        if (!local.isReady) local.again()
        val requestBytes = withContext(Dispatchers.Default) { request.toByteArray() }
        val answer =
            if (request is PlanRequest) local.planLocally(method, requestBytes)
            else askWithin(EnginePolicy.LOCAL_QUERY_MS) { local.ask(method, requestBytes, alone = true) }
        val reason = local.closedReason.value
        when (answer) {
            is LocalEngine.Answer.Refused -> throw KanteException(answer.code, answer.said)
            LocalEngine.Answer.PathsLater ->
                throw KanteException(PATHS_NOT_READY, "The paths without stairs are still loading.")
            LocalEngine.Answer.PathsHeld -> throw KanteException(NO_PATHS, "The paths without stairs are missing.")
            LocalEngine.Answer.Later ->
                throw KanteException(NOT_READY, "The timetable is still loading.", closedReason = reason)
            else -> {}
        }
        if (answer == null && local.state.value != LocalEngine.State.Open && reason == LocalEngine.ClosedReason.None)
            throw KanteException(NOT_READY, "The timetable is still loading.")
        if (answer !is LocalEngine.Answer.Done) throw KanteException(14, "No cached answer.", closedReason = reason)
        if (liveOnly && !answer.isLive) {
            answer.close()
            throw KanteException(14, "No cached answer.")
        }
        return try {
            withContext(Dispatchers.Default) { parser.parseBuffer(answer.buffer) }.also { note(answer) }
        } catch (e: IOException) {
            throw KanteException.from(e)
        } finally {
            answer.close()
        }
    }

    internal suspend fun cachedPlan(request: PlanRequest): PlanResponse =
        query(EnginePolicy.cachedPlan, request, PlanResponse.parser()).held()

    internal suspend fun cachedWalk(request: WalkRequest): Walk = query(EnginePolicy.cachedWalk, request, Walk.parser())

    internal suspend fun cachedVehicles(request: VehiclesRequest, liveOnly: Boolean = true): VehiclesResponse =
        query(EnginePolicy.cachedVehicles, request, VehiclesResponse.parser(), liveOnly = liveOnly)

    internal suspend fun cachedRefresh(journeys: List<HeldJourney>): RefreshResponse =
        query(
            EnginePolicy.cachedRefresh,
            RefreshRequest.newBuilder().addAllJourneys(journeys).build(),
            RefreshResponse.parser(),
            liveOnly = true,
        )

    internal suspend fun cachedDepartures(request: DeparturesRequest): DeparturesResponse =
        query(EnginePolicy.cachedDepartures, request, DeparturesResponse.parser())

    internal suspend fun cachedTrip(request: TripRequest, liveOnly: Boolean = false): Trip =
        query(EnginePolicy.cachedGetTrip, request, Trip.parser(), liveOnly)

    suspend fun planWalk(request: WalkRequest): Walk = query("PlanWalk", request, Walk.parser())

    suspend fun reach(request: ReachRequest): ReachResponse = query("Reach", request, ReachResponse.parser())

    suspend fun departures(request: DeparturesRequest): DeparturesResponse =
        query("Departures", request, DeparturesResponse.parser())

    suspend fun getTrip(request: TripRequest): Trip = query("GetTrip", request, Trip.parser())

    /**
     * [getTrip] for a ride whose times are known already: the timetable alone is no answer, the delay known last says
     * more.
     */
    suspend fun liveTrip(request: TripRequest): Trip = query("GetTrip", request, Trip.parser(), liveOnly = true)

    suspend fun refresh(journeys: List<HeldJourney>): RefreshResponse =
        query(
            "Refresh",
            RefreshRequest.newBuilder().addAllJourneys(journeys).build(),
            RefreshResponse.parser(),
            liveOnly = true,
        )

    suspend fun getFormation(request: FormationRequest): Formation =
        remote(request, Formation.parser(), EnginePolicy.RPC_MS)

    suspend fun vehicles(request: VehiclesRequest): VehiclesResponse =
        query("Vehicles", request, VehiclesResponse.parser(), liveOnly = true)

    suspend fun due(request: DueRequest): DueResponse = query(EnginePolicy.cachedDue, request, DueResponse.parser())

    suspend fun identify(request: IdentifyRequest): IdentifyResponse =
        query(EnginePolicy.cachedIdentify, request, IdentifyResponse.parser())

    /** The only remote RPCs. A local request has no route into this transport, even on a cold start. */
    private suspend fun <T : MessageLite> remote(message: MessageLite, parser: Parser<T>, timeoutMs: Long): T {
        val method =
            when (message) {
                is MetaRequest -> "GetMeta"
                is FormationRequest -> "GetFormation"
                else -> error("Unsupported remote message")
            }
        return withTimeoutOrNull(timeoutMs) {
            withContext(Dispatchers.IO) {
                val request =
                    Request.Builder()
                        .url(service.newBuilder().addPathSegment(method).build())
                        .header("X-Grpc-Web", "1")
                        .header("X-User-Agent", "santiago-android/1")
                        .header("Accept", GRPC_WEB)
                        .header("Cache-Control", "no-store")
                        .post(GrpcBody(message))
                        .build()
                suspendCancellableCoroutine<T> { result ->
                    val call = client.newCall(request)
                    result.invokeOnCancellation { call.cancel() }
                    call.enqueue(
                        object : Callback {
                            override fun onFailure(call: Call, e: IOException) {
                                result.resumeWithException(KanteException.from(e))
                            }

                            override fun onResponse(call: Call, response: Response) {
                                try {
                                    val value = response.use { reply ->
                                        val trusted =
                                            syncClock &&
                                                reply.handshake != null &&
                                                reply.cacheResponse == null &&
                                                reply.networkResponse?.request?.url == request.url &&
                                                reply.request.url == request.url
                                        val came = if (trusted) EngineClock.elapsedMs() else 0L
                                        val date = if (trusted) reply.headers.getDate("Date")?.time else null
                                        reply.readGrpc(parser).also {
                                            if (date != null && !call.isCanceled()) EngineClock.note(date, came)
                                        }
                                    }
                                    result.resume(value)
                                } catch (e: IOException) {
                                    result.resumeWithException(KanteException.from(e))
                                }
                            }
                        },
                    )
                }
            }
        } ?: throw KanteException(4, "The journey request timed out.")
    }
}

/** Parses a direct or heap [ByteBuffer] without copying its bytes into an intermediate [ByteArray]. */
internal fun <T : MessageLite> Parser<T>.parseBuffer(buffer: ByteBuffer): T =
    parseFrom(CodedInputStream.newInstance(buffer.duplicate()))
