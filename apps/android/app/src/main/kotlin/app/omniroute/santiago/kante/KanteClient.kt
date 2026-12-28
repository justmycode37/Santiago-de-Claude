package app.omniroute.santiago.kante

import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.network.SharedHttp
import com.google.protobuf.MessageLite
import com.google.protobuf.Parser
import java.io.IOException
import java.util.concurrent.TimeUnit
import kante.v1.*
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.single
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** The hosted engine; in "Santiago Test" the one its build was given (build.gradle, the build type `own`). */
internal const val ENGINE = BuildConfig.ENGINE

internal fun usesEngineClock(baseUrl: String, customHttp: Boolean): Boolean =
    !customHttp && baseUrl.trimEnd('/') == ENGINE

/**
 * Native client for engine/proto/kante/v1/engine.proto. The public endpoint speaks binary gRPC-Web. Requests carry
 * places and journeys, so don't follow redirects, save cookies or cache responses. The engine address is app
 * configuration, never a value from a shared link.
 */
class KanteClient(
    baseUrl: String = ENGINE,
    http: OkHttpClient? = null,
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
            .readTimeout(30, TimeUnit.SECONDS) // StreamVehicles sends a snapshot at least every 15 s.
            .callTimeout(0, TimeUnit.SECONDS) // No overall timeout on a live stream.
            .build()
    }

    /** Known to choose the list itself (`choose` in its features): nothing is searched for here on top. */
    @Volatile
    var chooses = false
        internal set

    suspend fun getMeta(request: MetaRequest = MetaRequest.getDefaultInstance()): Meta =
        unary("GetMeta", request, Meta.parser(), 4_000).also { chooses = "choose" in it.featuresList }

    suspend fun search(request: SearchRequest): SearchResponse =
        unary("Search", request, SearchResponse.parser(), 3_000)

    suspend fun reverse(request: ReverseRequest): Place = unary("Reverse", request, Place.parser(), 3_000)

    suspend fun plan(request: PlanRequest): PlanResponse = unary("Plan", request, PlanResponse.parser(), 15_000)

    suspend fun planWalk(request: WalkRequest): Walk = unary("PlanWalk", request, Walk.parser())

    suspend fun reach(request: ReachRequest): ReachResponse = unary("Reach", request, ReachResponse.parser())

    suspend fun departures(request: DeparturesRequest): DeparturesResponse =
        unary("Departures", request, DeparturesResponse.parser())

    suspend fun getTrip(request: TripRequest): Trip = unary("GetTrip", request, Trip.parser())

    suspend fun getFormation(request: FormationRequest): Formation = unary("GetFormation", request, Formation.parser())

    suspend fun vehicles(request: VehiclesRequest): VehiclesResponse =
        unary("Vehicles", request, VehiclesResponse.parser())

    fun streamVehicles(request: StreamVehiclesRequest): Flow<VehiclesResponse> =
        call("StreamVehicles", request, VehiclesResponse.parser(), streaming = true)

    suspend fun due(request: DueRequest): DueResponse = unary("Due", request, DueResponse.parser(), 6_000)

    suspend fun identify(request: IdentifyRequest): IdentifyResponse =
        unary("Identify", request, IdentifyResponse.parser())

    suspend fun match(request: MatchRequest): MatchResponse = unary("Match", request, MatchResponse.parser())

    suspend fun saveShare(request: SharedJourney): SaveShareResponse =
        unary("SaveShare", request, SaveShareResponse.parser(), 2_500)

    suspend fun getShare(request: GetShareRequest): SharedJourney = unary("GetShare", request, SharedJourney.parser())

    private suspend fun <T : MessageLite> unary(
        method: String,
        request: MessageLite,
        parser: Parser<T>,
        timeoutMs: Long = 8_000,
    ): T =
        withTimeoutOrNull(timeoutMs) {
            call(method, request, parser, streaming = false).single()
        } ?: throw KanteException(4, "The journey request timed out.")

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
