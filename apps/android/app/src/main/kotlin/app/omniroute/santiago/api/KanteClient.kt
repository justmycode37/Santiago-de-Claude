package app.omniroute.santiago.api

import app.omniroute.santiago.BuildConfig
import com.google.protobuf.MessageLite
import com.google.protobuf.Parser
import java.io.IOException
import java.util.concurrent.TimeUnit
import kante.v1.BBox
import kante.v1.Choose
import kante.v1.Coord
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.HeldJourney
import kante.v1.HeldLeg
import kante.v1.HeldRide
import kante.v1.HeldWalk
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Meta
import kante.v1.MetaRequest
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.RefreshRequest
import kante.v1.RefreshResponse
import kante.v1.ReverseRequest
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import kante.v1.Stairs
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.VehiclesRequest
import kante.v1.VehiclesResponse
import kante.v1.Via
import kante.v1.Walk
import kante.v1.WalkRequest
import kante.v1.Wanted
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.roundToInt
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** Contract for the Kante transit engine RPCs used by the Android app. */
interface KanteApi {
    val engineUrl: String

    suspend fun getMeta(request: MetaRequest = MetaRequest.getDefaultInstance()): Meta

    suspend fun search(request: SearchRequest): SearchResponse

    suspend fun reverse(request: ReverseRequest): Place

    suspend fun plan(request: PlanRequest): PlanResponse

    suspend fun planWalk(request: WalkRequest): Walk

    suspend fun departures(request: DeparturesRequest): DeparturesResponse

    suspend fun getTrip(request: TripRequest): Trip

    suspend fun refresh(request: RefreshRequest): RefreshResponse

    suspend fun vehicles(request: VehiclesRequest): VehiclesResponse
}

/**
 * gRPC-Web client for `kante.v1.Engine`.
 *
 * Enforces HTTPS by default, disables redirects/cookies/HTTP caching, and translates network and gRPC errors into
 * [KanteException].
 */
class KanteClient(
    baseUrl: String = BuildConfig.ENGINE,
    httpClient: OkHttpClient? = null,
    requireHttps: Boolean = true,
) : KanteApi {
    private val validatedBase: HttpUrl = GrpcWeb.validateBaseUrl(baseUrl, requireHttps)
    private val serviceUrl: HttpUrl = validatedBase.newBuilder().addPathSegment("kante.v1.Engine").build()

    override val engineUrl: String = validatedBase.toString().trimEnd('/')

    private val client: OkHttpClient by lazy {
        (httpClient ?: OkHttpClient())
            .newBuilder()
            .followRedirects(false)
            .followSslRedirects(false)
            .cookieJar(CookieJar.NO_COOKIES)
            .cache(null)
            .connectTimeout(8, TimeUnit.SECONDS)
            .writeTimeout(8, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    override suspend fun getMeta(request: MetaRequest): Meta =
        unary("GetMeta", request, Meta.parser(), timeoutMs = 5_000L)

    override suspend fun search(request: SearchRequest): SearchResponse =
        unary("Search", request, SearchResponse.parser(), timeoutMs = 4_000L)

    override suspend fun reverse(request: ReverseRequest): Place =
        unary("Reverse", request, Place.parser(), timeoutMs = 4_000L)

    override suspend fun plan(request: PlanRequest): PlanResponse {
        val timeout = if (request.viaCount > 1) 25_000L else 15_000L
        return unary("Plan", request, PlanResponse.parser(), timeoutMs = timeout)
    }

    override suspend fun planWalk(request: WalkRequest): Walk =
        unary("PlanWalk", request, Walk.parser(), timeoutMs = 8_000L)

    override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
        unary("Departures", request, DeparturesResponse.parser(), timeoutMs = 8_000L)

    override suspend fun getTrip(request: TripRequest): Trip =
        unary("GetTrip", request, Trip.parser(), timeoutMs = 8_000L)

    override suspend fun refresh(request: RefreshRequest): RefreshResponse =
        unary("Refresh", request, RefreshResponse.parser(), timeoutMs = 8_000L)

    override suspend fun vehicles(request: VehiclesRequest): VehiclesResponse =
        unary("Vehicles", request, VehiclesResponse.parser(), timeoutMs = 8_000L)

    private suspend fun <T : MessageLite> unary(
        method: String,
        message: MessageLite,
        parser: Parser<T>,
        timeoutMs: Long,
    ): T {
        val result =
            withTimeoutOrNull(timeoutMs) {
                executeCall(method, message, parser)
            }
        return result
            ?: throw KanteException(
                KanteException.STATUS_DEADLINE_EXCEEDED,
                "The journey request timed out.",
            )
    }

    private suspend fun <T : MessageLite> executeCall(
        method: String,
        message: MessageLite,
        parser: Parser<T>,
    ): T = suspendCancellableCoroutine { cont ->
        val request =
            Request.Builder()
                .url(serviceUrl.newBuilder().addPathSegment(method).build())
                .header("X-Grpc-Web", "1")
                .header("X-User-Agent", "santiago-android/2")
                .header("Accept", GRPC_WEB_CONTENT_TYPE)
                .header("Cache-Control", "no-store")
                .post(GrpcWebRequestBody(message))
                .build()

        val call = client.newCall(request)
        cont.invokeOnCancellation { call.cancel() }

        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) {
                        cont.resumeWithException(KanteException.from(e))
                    }
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        val decoded = response.use { it.readGrpcWebUnary(parser) }
                        if (cont.isActive) {
                            cont.resume(decoded)
                        }
                    } catch (e: IOException) {
                        if (cont.isActive) {
                            cont.resumeWithException(KanteException.from(e))
                        }
                    }
                }
            },
        )
    }
}

/** Protobuf request builders shared between the ViewModel, deep links, and tests. */
object KanteRequests {
    fun coord(lat: Double, lon: Double): Coord =
        Coord.newBuilder().setLatE7((lat * 1e7).roundToInt()).setLonE7((lon * 1e7).roundToInt()).build()

    fun bbox(south: Double, west: Double, north: Double, east: Double): BBox =
        BBox.newBuilder().setSouthWest(coord(south, west)).setNorthEast(coord(north, east)).build()

    fun placeRef(
        id: String? = null,
        name: String? = null,
        lat: Double? = null,
        lon: Double? = null,
    ): PlaceRef {
        val builder = PlaceRef.newBuilder()
        if (!id.isNullOrBlank()) builder.setId(id)
        if (!name.isNullOrBlank()) builder.setName(name)
        if (lat != null && lon != null) builder.setPos(coord(lat, lon))
        return builder.build()
    }

    fun placeRef(place: Place): PlaceRef =
        placeRef(
            id = place.id.takeIf { it.isNotBlank() },
            name = place.name.takeIf { it.isNotBlank() },
            lat = if (place.hasPos()) place.pos.latE7 / 1e7 else null,
            lon = if (place.hasPos()) place.pos.lonE7 / 1e7 else null,
        )

    fun search(
        query: String,
        nearLat: Double? = null,
        nearLon: Double? = null,
        limit: Int = 15,
    ): SearchRequest {
        val builder = SearchRequest.newBuilder().setQ(query).setLimit(limit)
        if (nearLat != null && nearLon != null) {
            builder.setNear(coord(nearLat, nearLon))
        }
        return builder.build()
    }

    fun reverse(lat: Double, lon: Double): ReverseRequest = ReverseRequest.newBuilder().setPos(coord(lat, lon)).build()

    fun reverseStation(stationId: String): ReverseRequest = ReverseRequest.newBuilder().setStation(stationId).build()

    fun plan(
        from: PlaceRef,
        to: PlaceRef,
        via: List<PlaceRef> = emptyList(),
        epochSec: Long? = null,
        arriveBy: Boolean = false,
        walkSpeed: Float = 1.0f,
        stepFree: Boolean = false,
        allowedModes: Set<Mode> = emptySet(),
        page: String? = null,
        wantedRides: String? = null,
    ): PlanRequest {
        val options =
            PlanOptions.newBuilder()
                .setWalkSpeed(walkSpeed)
                .setWheelchair(stepFree)
                .setStairs(if (stepFree) Stairs.STAIRS_NEVER else Stairs.STAIRS_OK)
        if (allowedModes.isNotEmpty()) {
            options.addAllModes(allowedModes)
        }
        val builder = PlanRequest.newBuilder().setFrom(from).setTo(to).setArriveBy(arriveBy).setOptions(options.build())

        if (epochSec != null && epochSec > 0) {
            builder.setTime(epochSec.toInt())
        }
        if (!page.isNullOrBlank()) {
            builder.setPage(page)
        }
        for (viaRef in via) {
            val viaBuilder = Via.newBuilder().setPlace(viaRef)
            if (viaRef.hasId() && viaRef.id.isNotBlank()) {
                viaBuilder.setStation(viaRef.id)
            }
            builder.addVia(viaBuilder.build())
        }
        if (!wantedRides.isNullOrBlank()) {
            builder.setChoose(
                Choose.newBuilder().setWanted(Wanted.newBuilder().setRides(wantedRides).build()).build(),
            )
        }
        return builder.build()
    }

    fun departuresForStation(
        stationId: String,
        epochSec: Long? = null,
        limit: Int = 30,
    ): DeparturesRequest {
        val builder = DeparturesRequest.newBuilder().setStation(stationId).setLimit(limit)
        if (epochSec != null && epochSec > 0) {
            builder.setTime(epochSec.toInt())
        }
        return builder.build()
    }

    fun trip(tripId: String, serviceDate: String): TripRequest =
        TripRequest.newBuilder().setId(tripId).setDate(serviceDate).build()

    fun vehicles(south: Double, west: Double, north: Double, east: Double): VehiclesRequest =
        VehiclesRequest.newBuilder().setBbox(bbox(south, west, north, east)).build()

    /**
     * Builds a [HeldJourney] payload suitable for `Engine.Refresh`, preserving original planned `dep`/`arr` while
     * forwarding latest known `cancelled`, `last_dep`, `last_arr`, and `last_at` from [currentJourney].
     */
    fun heldJourney(
        plannedJourney: Journey,
        currentJourney: Journey = plannedJourney,
        lastRefreshedAtSec: Long? = null,
    ): HeldJourney {
        val builder = HeldJourney.newBuilder()
        val said =
            when {
                currentJourney.hasSaid() -> currentJourney.said
                plannedJourney.hasSaid() -> plannedJourney.said
                else -> null
            }
        if (said != null) {
            builder.setSaid(said)
        }
        for ((index, leg) in plannedJourney.legsList.withIndex()) {
            when (leg.kindCase) {
                Leg.KindCase.RIDE -> {
                    val ride = leg.ride
                    val latestRide =
                        currentJourney.legsList.getOrNull(index)?.takeIf { it.kindCase == Leg.KindCase.RIDE }?.ride
                            ?: ride
                    val heldRide =
                        HeldRide.newBuilder()
                            .setTripId(ride.tripId)
                            .setServiceDate(ride.serviceDate)
                            .setFromSeq(ride.from.seq)
                            .setToSeq(ride.to.seq)
                            .setStayOnBoard(ride.stayOnBoard)
                            .setOnboard(ride.onboard)
                            .setCancelled(latestRide.cancelled)
                    if (ride.from.hasDep()) heldRide.setDep(ride.from.dep)
                    if (ride.to.hasArr()) heldRide.setArr(ride.to.arr)
                    if (lastRefreshedAtSec != null && lastRefreshedAtSec > 0L) {
                        if (latestRide.from.hasDep()) heldRide.setLastDep(latestRide.from.dep)
                        if (latestRide.to.hasArr()) heldRide.setLastArr(latestRide.to.arr)
                        heldRide.setLastAt(lastRefreshedAtSec.toInt())
                    }
                    builder.addLegs(HeldLeg.newBuilder().setRide(heldRide.build()).build())
                }
                Leg.KindCase.WALK -> {
                    val walk = leg.walk
                    val heldWalk =
                        HeldWalk.newBuilder()
                            .setKind(walk.kind)
                            .setDep(walk.dep)
                            .setDurationS(walk.durationS)
                            .setDistanceM(walk.distanceM)
                            .setDoor(walk.hasDoor())
                            .build()
                    builder.addLegs(HeldLeg.newBuilder().setWalk(heldWalk).build())
                }
                Leg.KindCase.KIND_NOT_SET,
                null -> Unit
            }
        }
        return builder.build()
    }

    fun refresh(journeys: List<Journey>): RefreshRequest =
        RefreshRequest.newBuilder().addAllJourneys(journeys.map { heldJourney(it) }).build()

    fun refreshHeld(heldJourneys: List<HeldJourney>): RefreshRequest =
        RefreshRequest.newBuilder().addAllJourneys(heldJourneys).build()
}
