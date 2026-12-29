package app.omniroute.santiago

import app.omniroute.santiago.api.GRPC_WEB_CONTENT_TYPE
import app.omniroute.santiago.api.GrpcWeb
import app.omniroute.santiago.api.KanteClient
import app.omniroute.santiago.api.KanteException
import app.omniroute.santiago.api.KanteRequests
import com.google.protobuf.MessageLite
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Meta
import kante.v1.MetaRequest
import kante.v1.Mode
import kante.v1.Place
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
import kante.v1.Walk
import kante.v1.WalkRequest
import kotlinx.coroutines.runBlocking
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class KanteClientTest {
    private data class RecordedCall(
        val path: String,
        val payload: ByteArray,
        val grpcWebHeader: String?,
        val acceptHeader: String?,
        val cacheControl: String?,
    )

    private fun clientWithHandler(
        handler: (RecordedCall) -> Pair<MessageLite?, Int>,
    ): Pair<KanteClient, MutableList<RecordedCall>> {
        val calls = mutableListOf<RecordedCall>()
        val interceptor = Interceptor { chain ->
            val request = chain.request()
            val buffer = Buffer()
            request.body?.writeTo(buffer)
            val flag = buffer.readByte().toInt()
            val len = buffer.readInt()
            assertEquals(0, flag)
            val payload = buffer.readByteArray(len.toLong())
            assertTrue(buffer.exhausted())

            val recorded =
                RecordedCall(
                    path = request.url.encodedPath,
                    payload = payload,
                    grpcWebHeader = request.header("X-Grpc-Web"),
                    acceptHeader = request.header("Accept"),
                    cacheControl = request.header("Cache-Control"),
                )
            calls.add(recorded)
            val (reply, status) = handler(recorded)
            val framed = TestFixtures.frameUnaryResponse(reply, grpcStatus = status)
            Response.Builder()
                .request(request)
                .protocol(Protocol.HTTP_2)
                .code(200)
                .message("OK")
                .header("Content-Type", GRPC_WEB_CONTENT_TYPE)
                .body(framed.toResponseBody(GRPC_WEB_CONTENT_TYPE.toMediaType()))
                .build()
        }
        val http = OkHttpClient.Builder().addInterceptor(interceptor).build()
        val client = KanteClient(baseUrl = "https://kante.example.ch:10000", httpClient = http)
        return client to calls
    }

    @Test
    fun wiresAllNineRpcsWithGrpcWebFraming() = runBlocking {
        val (client, calls) =
            clientWithHandler { call ->
                when (call.path) {
                    "/kante.v1.Engine/GetMeta" -> {
                        MetaRequest.parseFrom(call.payload)
                        TestFixtures.sampleMeta() to 0
                    }
                    "/kante.v1.Engine/Search" -> {
                        val req = SearchRequest.parseFrom(call.payload)
                        assertEquals("Bern", req.q)
                        SearchResponse.newBuilder().addResults(TestFixtures.bern).build() to 0
                    }
                    "/kante.v1.Engine/Reverse" -> {
                        val req = ReverseRequest.parseFrom(call.payload)
                        assertTrue(req.hasPos())
                        TestFixtures.bern to 0
                    }
                    "/kante.v1.Engine/Plan" -> {
                        val req = PlanRequest.parseFrom(call.payload)
                        assertEquals("8507000", req.from.id)
                        assertEquals("8503000", req.to.id)
                        assertEquals(1, req.viaCount)
                        assertEquals(Stairs.STAIRS_NEVER, req.options.stairs)
                        PlanResponse.newBuilder()
                            .setFrom(TestFixtures.bern)
                            .setTo(TestFixtures.zurich)
                            .addJourneys(TestFixtures.directJourney())
                            .setRealtime(true)
                            .build() to 0
                    }
                    "/kante.v1.Engine/PlanWalk" -> {
                        val req = WalkRequest.parseFrom(call.payload)
                        assertEquals("8507000", req.from.id)
                        Walk.newBuilder().setDurationS(420).setDistanceM(510).build() to 0
                    }
                    "/kante.v1.Engine/Departures" -> {
                        val req = DeparturesRequest.parseFrom(call.payload)
                        assertEquals("8507000", req.station)
                        TestFixtures.departuresResponse() to 0
                    }
                    "/kante.v1.Engine/GetTrip" -> {
                        val req = TripRequest.parseFrom(call.payload)
                        assertEquals("trip-ic8-1", req.id)
                        assertEquals("2025-12-29", req.date)
                        TestFixtures.sampleTrip() to 0
                    }
                    "/kante.v1.Engine/Refresh" -> {
                        val req = RefreshRequest.parseFrom(call.payload)
                        assertEquals(1, req.journeysCount)
                        assertEquals("trip-ic8-1", req.getJourneys(0).getLegs(0).ride.tripId)
                        RefreshResponse.newBuilder()
                            .addTrips(TestFixtures.sampleTrip(delaySec = 240L))
                            .setRealtime(true)
                            .build() to 0
                    }
                    "/kante.v1.Engine/Vehicles" -> {
                        val req = VehiclesRequest.parseFrom(call.payload)
                        assertTrue(req.hasBbox())
                        VehiclesResponse.newBuilder()
                            .setT(TestFixtures.BASE_EPOCH_SEC.toInt())
                            .addVehicles(TestFixtures.sampleVehicle())
                            .build() to 0
                    }
                    else -> error("Unexpected RPC path: ${call.path}")
                }
            }

        val meta: Meta = client.getMeta()
        assertEquals("2026-12-29", meta.feedVersion)

        val search: SearchResponse = client.search(KanteRequests.search("Bern", 46.95, 7.44))
        assertEquals("Bern", search.getResults(0).name)

        val reversed: Place = client.reverse(KanteRequests.reverse(46.9488, 7.4391))
        assertEquals("8507000", reversed.id)

        val plan: PlanResponse =
            client.plan(
                KanteRequests.plan(
                    from = KanteRequests.placeRef(TestFixtures.bern),
                    to = KanteRequests.placeRef(TestFixtures.zurich),
                    via = listOf(KanteRequests.placeRef(TestFixtures.olten)),
                    epochSec = TestFixtures.BASE_EPOCH_SEC,
                    stepFree = true,
                    allowedModes = setOf(Mode.MODE_RAIL, Mode.MODE_TRAM),
                ),
            )
        assertEquals(1, plan.journeysCount)
        assertTrue(plan.realtime)

        val walk: Walk =
            client.planWalk(
                WalkRequest.newBuilder()
                    .setFrom(KanteRequests.placeRef(TestFixtures.bern))
                    .setTo(KanteRequests.placeRef(TestFixtures.olten))
                    .build(),
            )
        assertEquals(510, walk.distanceM)

        val board: DeparturesResponse = client.departures(KanteRequests.departuresForStation("8507000"))
        assertEquals(2, board.departuresCount)

        val trip: Trip = client.getTrip(KanteRequests.trip("trip-ic8-1", "2025-12-29"))
        assertEquals(3, trip.callsCount)

        val refreshed: RefreshResponse = client.refresh(KanteRequests.refresh(listOf(TestFixtures.directJourney())))
        assertEquals(1, refreshed.tripsCount)

        val vehicles: VehiclesResponse = client.vehicles(KanteRequests.vehicles(46.8, 7.3, 47.4, 8.6))
        assertEquals(1, vehicles.vehiclesCount)

        assertEquals(9, calls.size)
        for (c in calls) {
            assertEquals("1", c.grpcWebHeader)
            assertEquals(GRPC_WEB_CONTENT_TYPE, c.acceptHeader)
            assertEquals("no-store", c.cacheControl)
        }
    }

    @Test
    fun propagatesGrpcErrorsFromEngine() {
        val (client, _) = clientWithHandler { null to KanteException.STATUS_NOT_FOUND }
        val err =
            assertThrows(KanteException::class.java) {
                runBlocking { client.getTrip(KanteRequests.trip("missing", "2025-12-29")) }
            }
        assertEquals(KanteException.STATUS_NOT_FOUND, err.code)
        assertTrue(err.refused)
    }

    @Test
    fun rejectsCleartextHttpBaseUrlByDefault() {
        assertThrows(IllegalArgumentException::class.java) {
            KanteClient(baseUrl = "http://insecure.example.ch:10000")
        }
    }
}
