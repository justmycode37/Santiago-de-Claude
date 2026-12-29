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
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.single
import kotlinx.coroutines.selects.select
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
 * Native client for engine/proto/kante/v1/engine.proto. The public endpoint speaks binary gRPC-Web. Requests carry
 * places and journeys, so don't follow redirects, save cookies or cache responses. The engine address is app
 * configuration, never a value from a shared link.
 */
class KanteClient
internal constructor(
    baseUrl: String = ENGINE,
    http: OkHttpClient? = null,
    /** The engine in the app, where there is one. See [EngineSides]. */
    internal val sides: EngineSides? = null,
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
            .readTimeout(25, TimeUnit.SECONDS) // StreamVehicles sends a snapshot at least every 15 s.
            .callTimeout(0, TimeUnit.SECONDS) // No overall timeout on a live stream.
            .build()
    }

    suspend fun getMeta(request: MetaRequest = MetaRequest.getDefaultInstance()): Meta =
        try {
            unary("GetMeta", request, Meta.parser(), 4_000).also { said ->
                sides?.run { withContext(Dispatchers.IO) { local.keepMeta(said.toByteArray()) } }
            }
        } catch (e: KanteException) {
            keptMeta() ?: throw e
        }

    /** For the engine in the app while the server does not answer: what it said last. */
    private suspend fun keptMeta(): Meta? {
        val local = sides?.local?.takeIf { it.isReady } ?: return null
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
        sides?.prepare(request.toByteArray(), wakes)
    }

    suspend fun search(request: SearchRequest): SearchResponse =
        unary("Search", request, SearchResponse.parser(), 3_000)

    suspend fun reverse(request: ReverseRequest): Place =
        if (!request.hasPos() && request.station.startsWith("st:")) unary("Reverse", request, Place.parser(), 3_000)
        else cached("CachedReverse", request, Place.parser())

    private val PlanRequest.timeoutMs: Long
        get() = if (viaCount > 1) 30_000L else 15_000L

    /** With what the engine is asked with again kept as it came: what is measured here never goes to it. */
    suspend fun plan(request: PlanRequest): PlanResponse =
        unary("Plan", request, PlanResponse.parser(), request.timeoutMs).held()

    /** Ask immediately so the engine can wake or decline. Opening has its own limit, as in sides.rs. */
    private suspend fun LocalEngine.planLocally(method: String, request: ByteArray): LocalEngine.Answer {
        var came: LocalEngine.Answer? = null
        var said: LocalEngine.Answer? = null
        try {
            said = coroutineScope {
                val answer = async { ask(method, request, alone = true).also { came = it } }
                val timeout = async {
                    // (the engine says itself after 55 s that it is not ready yet)
                    val opened = withTimeoutOrNull(60_000) { state.first { it == LocalEngine.State.Open } }
                    if (opened == null && closedReason.value == LocalEngine.ClosedReason.None) LocalEngine.Answer.Later
                    else {
                        if (opened != null) delay(60_000)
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

    /** No remote fallback or geographic file downloads, even if the local engine is sleeping. */
    private suspend fun <T : MessageLite> cached(
        method: String,
        request: MessageLite,
        parser: Parser<T>,
        liveOnly: Boolean = false,
    ): T {
        val local = sides?.local ?: throw KanteException(14, "No local timetable.")
        val requestBytes = withContext(Dispatchers.Default) { request.toByteArray() }
        val answer =
            if (request is PlanRequest) local.planLocally(method, requestBytes)
            else askWithin(9_000) { local.ask(method, requestBytes, alone = true) }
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
            withContext(Dispatchers.Default) { parser.parseBuffer(answer.buffer) }
        } finally {
            answer.close()
        }
    }

    internal suspend fun cachedPlan(request: PlanRequest): PlanResponse =
        cached("CachedPlan", request, PlanResponse.parser()).held()

    internal suspend fun cachedWalk(request: WalkRequest): Walk = cached("CachedWalk", request, Walk.parser())

    internal suspend fun cachedVehicles(request: VehiclesRequest, liveOnly: Boolean = true): VehiclesResponse =
        cached("CachedVehicles", request, VehiclesResponse.parser(), liveOnly = liveOnly)

    internal suspend fun cachedRefresh(journeys: List<HeldJourney>): RefreshResponse =
        cached(
            "CachedRefresh",
            RefreshRequest.newBuilder().addAllJourneys(journeys).build(),
            RefreshResponse.parser(),
            liveOnly = true,
        )

    internal suspend fun cachedDepartures(request: DeparturesRequest): DeparturesResponse =
        cached("CachedDepartures", request, DeparturesResponse.parser())

    internal suspend fun cachedTrip(request: TripRequest, liveOnly: Boolean = false): Trip =
        cached("CachedGetTrip", request, Trip.parser(), liveOnly)

    suspend fun planWalk(request: WalkRequest): Walk = unary("PlanWalk", request, Walk.parser())

    suspend fun reach(request: ReachRequest): ReachResponse = unary("Reach", request, ReachResponse.parser())

    suspend fun departures(request: DeparturesRequest): DeparturesResponse =
        unary("Departures", request, DeparturesResponse.parser())

    suspend fun getTrip(request: TripRequest): Trip = unary("GetTrip", request, Trip.parser())

    /**
     * [getTrip] for a ride whose times are known already: the timetable alone is no answer, the delay known last says
     * more.
     */
    suspend fun liveTrip(request: TripRequest): Trip {
        val said = said("GetTrip", request, Trip.parser(), 8_000, isLiveOnly = true)
        if (said.isTimetable) throw KanteException(14, "Only the timetable is there.")
        return said.value
    }

    /** What open journeys say now, with their trips; like [liveTrip] not by the timetable alone. */
    suspend fun refresh(journeys: List<HeldJourney>): RefreshResponse {
        val request = RefreshRequest.newBuilder().addAllJourneys(journeys).build()
        val said = said("Refresh", request, RefreshResponse.parser(), 8_000, isLiveOnly = true)
        if (said.isTimetable) throw KanteException(14, "Only the timetable is there.")
        return said.value
    }

    suspend fun getFormation(request: FormationRequest): Formation = unary("GetFormation", request, Formation.parser())

    suspend fun vehicles(request: VehiclesRequest): VehiclesResponse =
        unary("Vehicles", request, VehiclesResponse.parser())

    fun streamVehicles(request: StreamVehiclesRequest): Flow<VehiclesResponse> =
        call("StreamVehicles", request, VehiclesResponse.parser(), streaming = true)

    suspend fun due(request: DueRequest): DueResponse = cached("CachedDue", request, DueResponse.parser())

    suspend fun identify(request: IdentifyRequest): IdentifyResponse =
        cached("CachedIdentify", request, IdentifyResponse.parser())

    private suspend fun <T : MessageLite> unary(
        method: String,
        request: MessageLite,
        parser: Parser<T>,
        timeoutMs: Long = 8_000,
    ): T = said(method, request, parser, timeoutMs).value

    /** Of the app's engine or the server's. */
    private suspend fun <T : MessageLite> said(
        method: String,
        request: MessageLite,
        parser: Parser<T>,
        timeoutMs: Long,
        isLiveOnly: Boolean = false,
    ): Answered<T> {
        suspend fun there() =
            withTimeoutOrNull(timeoutMs) { call(method, request, parser, streaming = false).single() }
                ?: throw KanteException(4, "The journey request timed out.")
        val sides = sides ?: return Answered(there(), false)
        val vias = (request as? PlanRequest)?.viaCount ?: 0
        val requestBytes = withContext(Dispatchers.Default) { request.toByteArray() }
        return sides.answer(
            method,
            requestBytes,
            vias = vias,
            isLiveOnly = isLiveOnly,
            read = { parser.parseBuffer(it) },
            there = ::there,
        )
    }

    private fun <T : MessageLite> call(
        method: String,
        message: MessageLite,
        parser: Parser<T>,
        streaming: Boolean,
    ): Flow<T> = callbackFlow {
        val request =
            Request.Builder()
                .url(service.newBuilder().addPathSegment(method).build())
                .header("X-Grpc-Web", "1")
                .header("X-User-Agent", "santiago-android/1")
                .header("Accept", GRPC_WEB)
                .header("Cache-Control", "no-store")
                .post(GrpcBody(message))
                .build()
        val call = client.newCall(request)
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    close(KanteException.from(e))
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use { reply ->
                            val trusted =
                                syncClock &&
                                    reply.handshake != null &&
                                    reply.cacheResponse == null &&
                                    reply.networkResponse?.request?.url == request.url &&
                                    reply.request.url == request.url
                            val came = if (trusted) EngineClock.elapsedMs() else 0L
                            val date = if (trusted) reply.headers.getDate("Date")?.time else null
                            var first = true
                            reply.readGrpc(parser, streaming) { item ->
                                // Only decoded frames (a successful final status for unary calls) can set
                                // time. A vehicle stream supplies a new timestamp on each snapshot.
                                if (trusted && !call.isCanceled()) {
                                    if (first && date != null) EngineClock.note(date, came)
                                    first = false
                                    val at = if (streaming) EngineClock.elapsedMs() else came
                                    val t = liveTimestamp(message, item)
                                    if (t != null && (date == null || abs(t - date - (at - came)) <= 60_000L)) {
                                        EngineClock.note(t, at)
                                    }
                                }
                                trySendBlocking(item).isSuccess
                            }
                        }
                        close()
                    } catch (e: IOException) {
                        close(KanteException.from(e))
                    }
                }
            },
        )
        // Cancelling a type-ahead search, changing the viewport or leaving the map immediately
        // abandons queued work and interrupts any socket read. Never wait for the next frame.
        awaitClose { call.cancel() }
    }
        .buffer(1)
        .flowOn(Dispatchers.IO)
}

/** Parses a direct or heap [ByteBuffer] without copying its bytes into an intermediate [ByteArray]. */
internal fun <T : MessageLite> Parser<T>.parseBuffer(buffer: ByteBuffer): T =
    parseFrom(CodedInputStream.newInstance(buffer.duplicate()))
