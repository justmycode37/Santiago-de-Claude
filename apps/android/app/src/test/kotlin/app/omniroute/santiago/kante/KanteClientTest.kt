package app.omniroute.santiago.kante

import app.omniroute.santiago.journeys.planJourneys
import com.google.protobuf.MessageLite
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kante.v1.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.toList
import okhttp3.Call
import okhttp3.EventListener
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

/** Offline tests using real OkHttp calls with an in-process response at the interceptor. */
class KanteClientTest {
    private val http = OkHttpClient()

    private fun client(answer: (Request) -> Response): KanteClient =
        KanteClient(
            "https://example.invalid/service/",
            http.newBuilder().addInterceptor { answer(it.request()) }.build(),
        )

    private fun response(request: Request, bytes: ByteArray = byteArrayOf()) =
        Response.Builder()
            .request(request)
            .protocol(Protocol.HTTP_2)
            .code(200)
            .message("OK")
            .header("Content-Type", "application/grpc-web+proto; charset=utf-8")
            .body(bytes.toResponseBody())

    private fun frame(flag: Int, payload: ByteArray): ByteArray =
        Buffer().writeByte(flag).writeInt(payload.size).write(payload).readByteArray()

    private fun data(message: MessageLite) = frame(0, message.toByteArray())

    private fun trailer(lines: String) = frame(128, lines.toByteArray())

    private val ok = trailer("grpc-status:0\r\n")
    private val meta = Meta.newBuilder().setValidFrom("2026-12-13").addFeatures("stream").build()
    private val live = StreamVehiclesRequest.getDefaultInstance()
    private val snapshot = VehiclesResponse.newBuilder().setT(1).build()

    private suspend fun failure(code: Int, block: suspend () -> Unit): KanteException {
        try {
            block()
        } catch (e: KanteException) {
            assertEquals(code, e.code)
            return e
        }
        throw AssertionError("Expected gRPC failure $code")
    }

    @Test
    fun privateQueriesDoNotFallBackToHttpWhenTheLocalEngineIsMissing() = runBlocking {
        val calls = mutableListOf<String>()
        val client = client { request ->
            calls += request.url.pathSegments.last()
            response(request, data(DueResponse.getDefaultInstance()) + ok).build()
        }
        val fix = coord(46.9488, 7.4391)
        val point = PlaceRef.newBuilder().setPos(fix)
        val plan = PlanRequest.newBuilder().setFrom(point).setTo(point).setPage("later").build()
        failure(14) { client.planJourneys(plan, cacheOnly = true) }
        failure(14) { client.cachedWalk(WalkRequest.newBuilder().setFrom(point).build()) }
        failure(14) { client.cachedRefresh(listOf(HeldJourney.getDefaultInstance())) }
        failure(14) { client.cachedVehicles(VehiclesRequest.getDefaultInstance()) }
        failure(14) { client.reverse(ReverseRequest.newBuilder().setPos(fix).build()) }
        failure(14) { client.identify(IdentifyRequest.newBuilder().setPos(fix).build()) }
        failure(14) { client.due(DueRequest.newBuilder().setNear(fix).build()) }
        client.due(DueRequest.newBuilder().setStation("st:1").build())
        assertEquals(listOf("Due"), calls)
    }

    @Test
    fun postsOneBinaryFrameAndDecodesResultAndTrailers() = runBlocking {
        lateinit var posted: Request
        val place = Place.newBuilder().setName("Bern").setPos(coord(46.9488, 7.4391)).build()
        val response = SearchResponse.newBuilder().addResults(place).build()
        val api = client {
            posted = it
            response(it, data(response) + ok).build()
        }
        val request = SearchRequest.newBuilder().setQ("Bern").setLimit(5).build()
        assertEquals(response, api.search(request))
        assertEquals("POST", posted.method)
        assertEquals("https://example.invalid/service/kante.v1.Engine/Search", posted.url.toString())
        assertEquals("1", posted.header("X-Grpc-Web"))
        assertEquals(GRPC_WEB, posted.header("Accept"))
        val body = posted.body!!
        assertEquals(GRPC_WEB, body.contentType().toString())
        assertEquals(5L + request.serializedSize, body.contentLength())
        val wire = Buffer().also { body.writeTo(it) }
        assertArrayEquals(data(request), wire.readByteArray())
    }

    @Test
    fun acceptsHeadersOnlyRefusalAndDecodesEscapedMessageWithoutChangingPluses() = runBlocking {
        val api = client {
            response(it).header("Grpc-Status", "3").header("grpc-message", "Z%C3%BCrich%20+A%2BB").build()
        }
        val error = failure(3) { api.getMeta() }
        assertTrue(error.refused)
        assertEquals("Zürich +A+B", error.message)
    }

    @Test
    fun injectedHttpCannotMoveTheProductionClockEvenAtTheDefaultUrl() = runBlocking {
        val offset = EngineClock.offsetMs.value
        val future = VehiclesResponse.newBuilder().setT(1_893_456_000).build()
        val custom =
            http
                .newBuilder()
                .addInterceptor {
                    response(it.request(), data(future) + ok).header("Date", "Tue, 01 Jan 2030 00:00:00 GMT").build()
                }
                .build()
        val request = VehiclesRequest.getDefaultInstance()
        assertEquals(future, KanteClient(http = custom).vehicles(request))
        assertEquals(offset, EngineClock.offsetMs.value)
    }

    @Test
    fun saveShareIsOneShotAndGetShareReadsTheFullJourney() = runBlocking {
        val share =
            SharedJourney.newBuilder()
                .setFrom(ShareEnd.newBuilder().setTitle("Bern").setPos(coord(46.9488, 7.4391)))
                .setTo(ShareEnd.newBuilder().setTitle("Thun").setPos(coord(46.755, 7.629)))
                .setMode(TimeMode.TIME_MODE_ARRIVE)
                .setAt(1_800_000_000)
                .setOptions(PlanOptions.newBuilder().setWheelchair(true))
                .setRides("train|2026-12-16|1|4")
                .build()
        val saved = SaveShareResponse.newBuilder().setId("123456789A").build()
        val requests = mutableListOf<Request>()
        val api = client { request ->
            requests.add(request)
            val result = if (request.url.pathSegments.last() == "SaveShare") saved else share
            response(request, data(result) + ok).build()
        }
        val id = api.saveShare(share).id
        assertEquals(saved.id, id)
        assertEquals(share, api.getShare(GetShareRequest.newBuilder().setId(id).build()))
        assertEquals(listOf("SaveShare", "GetShare"), requests.map { it.url.pathSegments.last() })
        assertTrue(requests.first().body!!.isOneShot())
        assertFalse(requests.last().body!!.isOneShot())
    }

    @Test
    fun finalErrorSupersedesUnaryPayload() = runBlocking {
        val bytes = data(meta) + trailer("grpc-status: 11\r\ngrpc-message: beyond%20timetable")
        val api = client { response(it, bytes).build() }
        val error = failure(11) { api.getMeta() }
        assertTrue(error.refused)
        assertEquals("beyond timetable", error.message)
    }

    @Test
    fun streamCapacityRefusalCanFallBackToPolling() = runBlocking {
        val api = client { response(it).header("grpc-status", "8").build() }
        assertTrue(failure(8) { api.streamVehicles(live).toList() }.refused)
        assertFalse(failure(8) { api.getMeta() }.refused)
    }

    @Test
    fun transportErrorsAreDistinctFromRefusals() = runBlocking {
        val forbidden = client { response(it).code(403).header("Content-Type", "text/html").build() }
        val offline = client { throw IOException("offline") }
        assertFalse(failure(7) { forbidden.getMeta() }.refused)
        assertFalse(failure(14) { offline.getMeta() }.refused)
    }

    @Test
    fun rejectsMalformedFramesAndMissingOrAmbiguousStatus() = runBlocking {
        val result = data(meta)
        val invalid =
            listOf(
                byteArrayOf(),
                ok,
                result,
                result + ok + result,
                result + result + ok,
                result.copyOf(2),
                result.copyOf(result.size - 1),
                result + ok.copyOf(ok.size - 1),
                frame(1, meta.toByteArray()) + ok,
                frame(127, byteArrayOf()) + ok,
                frame(0, byteArrayOf(0)) + ok,
                result + trailer("grpc-status: bad"),
                result + trailer("grpc-status: 0\r\ngrpc-status: 5"),
                result + trailer("x-something: no status"),
                result + trailer("grpc-status"),
                Buffer().writeByte(0).writeInt(Int.MAX_VALUE).readByteArray(),
                Buffer().writeByte(0).writeInt(-1).readByteArray(),
                Buffer().writeByte(128).writeInt(Int.MAX_VALUE).readByteArray(),
            )
        for (bytes in invalid) {
            val api = client { response(it, bytes).build() }
            failure(15) { api.getMeta() }
        }
        val html = client { response(it, result + ok).header("Content-Type", "text/html").build() }
        val ambiguous = client { response(it, result + ok).header("grpc-status", "0").build() }
        failure(15) { html.getMeta() }
        failure(15) { ambiguous.getMeta() }
        Unit
    }

    @Test
    fun streamsMultipleUpdatesAndRequiresFinalStatus() = runBlocking {
        val second = snapshot.toBuilder().setT(2).build()
        val updates = data(snapshot) + data(second)
        val successive = client { response(it, updates + ok).build() }
        assertEquals(listOf(snapshot, second), successive.streamVehicles(live).toList())
        val cut = client { response(it, updates).build() }
        val seen = mutableListOf<VehiclesResponse>()
        failure(15) { cut.streamVehicles(live).toList(seen) }
        assertEquals(listOf(snapshot, second), seen)
        val empty = client { response(it).header("grpc-status", "0").build() }
        assertTrue(empty.streamVehicles(live).toList().isEmpty())
    }

    @Test
    fun cancelledCollectorsInterruptPendingCallsAndSocketReads() = runBlocking {
        for (stream in listOf(false, true)) {
            val blocked = CompletableDeferred<Unit>()
            val cancelled = CountDownLatch(1)
            val listener =
                object : EventListener() {
                    override fun canceled(call: Call) {
                        cancelled.countDown()
                    }
                }
            val transport =
                http
                    .newBuilder()
                    .eventListener(listener)
                    .addInterceptor {
                        val bytes = Buffer()
                        if (stream) bytes.write(data(snapshot))
                        val source =
                            object : ForwardingSource(bytes) {
                                override fun read(sink: Buffer, byteCount: Long): Long {
                                    if (!bytes.exhausted()) return super.read(sink, byteCount)
                                    blocked.complete(Unit)
                                    if (!cancelled.await(5, TimeUnit.SECONDS)) throw IOException("Not cancelled")
                                    throw IOException("Cancelled")
                                }
                            }
                        response(it.request()).body(source.buffer().asResponseBody()).build()
                    }
                    .build()
            val api = KanteClient(http = transport)
            withTimeout(3_000) {
                if (stream) {
                    // A snapshot arrives before any trailer. first() must tear down the live socket.
                    assertEquals(snapshot, api.streamVehicles(live).first())
                } else {
                    val search = launch { api.search(SearchRequest.getDefaultInstance()) }
                    blocked.await()
                    search.cancelAndJoin()
                    assertTrue(search.isCancelled)
                }
            }
            assertTrue(cancelled.await(1, TimeUnit.SECONDS))
        }
    }
}
