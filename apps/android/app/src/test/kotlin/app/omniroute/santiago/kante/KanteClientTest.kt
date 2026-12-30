package app.omniroute.santiago.kante

import app.omniroute.santiago.board.FormationCache
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.FormationMissing
import app.omniroute.santiago.board.KanteBoardDataSource
import app.omniroute.santiago.board.loadFormationWithRetries
import app.omniroute.santiago.community.repoRoot
import app.omniroute.santiago.journeys.JourneyQuery
import app.omniroute.santiago.journeys.PlanFlow
import app.omniroute.santiago.journeys.boardingFormationSource
import app.omniroute.santiago.journeys.planJourneys
import com.google.protobuf.MessageLite
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kante.v1.*
import kotlinx.coroutines.*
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
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Offline tests using real OkHttp calls with an in-process response at the interceptor. */
class KanteClientTest {
    @get:org.junit.Rule val rules = SharedRules.use()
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
    fun privateFormationReadsOnlyExistingAnswersAndNeverSuppressesAPublicLookup() = runBlocking {
        val calls = mutableListOf<String>()
        val formation = Formation.newBuilder().addVehicles(FormationVehicle.newBuilder().setPosition(1)).build()
        val client = client { request ->
            calls += request.url.pathSegments.last()
            response(request, data(formation) + ok).build()
        }
        val cache = FormationCache()
        suspend fun ask(localOnly: Boolean, force: Boolean = false) =
            loadFormationWithRetries(
                dataSource = boardingFormationSource(client, localOnly).data,
                operator = "Schweizerische Bundesbahnen SBB",
                serviceDate = "2026-12-16",
                trainNumber = "1083",
                forceRefresh = force,
                cache = cache,
                retryDelaysMs = longArrayOf(),
            ) {}
        assertEquals(FormationLoadState.Unavailable(FormationMissing.NONE), ask(localOnly = true))
        assertTrue(calls.isEmpty())
        assertEquals(FormationLoadState.Loaded(formation), ask(localOnly = false))
        assertEquals(FormationLoadState.Loaded(formation), ask(localOnly = true, force = true))
        assertEquals(listOf("GetFormation"), calls)
    }

    @Test
    fun noTransitOperationUsesHttpWhenTheLocalEngineIsMissing() = runBlocking {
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
        val nearby = KanteBoardDataSource(client, localOnly = true)
        failure(14) { nearby.departures(DeparturesRequest.getDefaultInstance()) }
        failure(14) { nearby.getTrip(TripRequest.getDefaultInstance()) }
        failure(14) { nearby.liveTrip(TripRequest.getDefaultInstance()) }
        failure(9) { nearby.getFormation(FormationRequest.getDefaultInstance()) }
        failure(14) { client.due(DueRequest.newBuilder().setStation("st:1").build()) }
        failure(14) { client.search(SearchRequest.getDefaultInstance()) }
        failure(14) { client.planWalk(WalkRequest.getDefaultInstance()) }
        failure(14) { client.reach(ReachRequest.getDefaultInstance()) }
        failure(14) { client.vehicles(VehiclesRequest.getDefaultInstance()) }
        failure(14) { client.refresh(emptyList()) }
        failure(14) { client.getTrip(TripRequest.getDefaultInstance()) }
        failure(14) { client.liveTrip(TripRequest.getDefaultInstance()) }
        failure(14) { client.departures(DeparturesRequest.getDefaultInstance()) }
        assertTrue(calls.isEmpty())
    }

    @Test
    fun deniedPageAndLateRepliesStayPrivateThroughRetryAndCancellation() {
        val flow = PlanFlow()
        val plan = PlanResponse.newBuilder().setEarlier("one").setLater("two").build()
        val tickets = mutableMapOf<String, PlanFlow.Ticket>()
        val steps = JSONArray(File(checkNotNull(repoRoot()), "shared/plan-flow.json").readText())
        for (i in 0 until steps.length()) {
            val step = steps.getJSONObject(i)
            val allowed = step.optBoolean("allowed")
            val event = step.getString("event")
            val outcome =
                when (event) {
                    "start",
                    "retry",
                    "earlier",
                    "later" -> {
                        val ticket =
                            if (event == "start" || event == "retry") flow.begin(event == "retry", allowed)
                            else flow.page(event == "earlier", allowed)
                        if (ticket == null) "rejected"
                        else {
                            tickets[step.getString("ticket")] = ticket
                            if (ticket.remote) "public" else "local"
                        }
                    }
                    "success",
                    "failure" ->
                        if (
                            flow.finish(
                                tickets.getValue(step.getString("ticket")),
                                plan.takeIf { event == "success" },
                            )
                        )
                            "accepted"
                        else "rejected"
                    "refresh" -> if (flow.refresh(allowed)) "public" else "local"
                    "cancel" -> {
                        flow.cancel()
                        "accepted"
                    }
                    "restore" -> {
                        flow.restore(plan, allowed)
                        "accepted"
                    }
                    else -> error(event)
                }
            if (outcome == "accepted" && (event == "success" || event == "failure"))
                assertFalse(flow.finish(tickets.getValue(step.getString("ticket")), plan))
            val expect = step.getString("expect")
            assertEquals("step $i $event", expect, outcome)
        }
    }

    @Test
    fun aReusedRustIdCannotSettleAnotherOperation() {
        val real = Rules.forTests
        val flow = PlanFlow()
        val plan = PlanResponse.newBuilder().setLater("two").build()
        val first = checkNotNull(flow.begin(retry = false, allowed = true))
        Rules.forTests = { """{"is":{"accepted":true,"remote":true}}""" }
        try {
            flow.cancel()
            assertFalse(flow.publicTrip)
            assertNull(flow.begin(retry = false, allowed = true))
            assertNull(flow.page(earlier = false, allowed = true))
        } finally {
            Rules.forTests = real
        }
        val second = checkNotNull(flow.begin(retry = false, allowed = false))
        assertEquals(first.id, second.id)
        assertFalse(flow.finish(first, plan))
        assertTrue(flow.finish(second, plan))
        assertFalse(flow.refresh(allowed = true))
    }

    @Test
    fun savedPlacesAndReversedPrivateTripsNeverAcquireDirectoryPermission() {
        fun point(id: String) = kante.v1.Place.newBuilder().setId(id).build()
        val a = point("st:a")
        val b = point("st:b")
        val c = point("pl:c")
        val privateEnds = TripEnds(a, b, false)
        assertEquals(false, privateEnds.boundTo(b, a))
        assertEquals(false, privateEnds.boundTo(c, b))
        assertNull(TripEnds(a, b, true).boundTo(c, b))
        fun fresh(prior: Boolean?, saved: kante.v1.Place? = null) =
            CatalogueSelection(b, a, emptyList(), prior) { it == saved }.query(false, false, false)
        assertTrue(fresh(null))
        assertFalse(fresh(privateEnds.boundTo(b, a)))
        assertFalse(fresh(null, a))
        assertFalse(fresh(null, b))
        assertFalse(CatalogueSelection(a, b, emptyList(), null) { error("unavailable") }.resume(true, emptyList()))
    }

    @Test
    fun matchingPublicGrantsUseTheSameEligibilityOnEveryPlatform() {
        val cases = JSONArray(File(checkNotNull(repoRoot()), "shared/plan-privacy.json").readText())
        fun point(p: JSONObject) =
            PlaceRef.newBuilder()
                .apply {
                    if (p.has("id")) id = p.getString("id")
                    exact = p.optBoolean("exact")
                    if (p.optBoolean("positioned")) pos = coord(47.0, 8.0)
                    if (p.has("name")) name = p.getString("name")
                }
                .build()
        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val request =
                PlanRequest.newBuilder()
                    .setPage("next")
                    .setFrom(point(case.getJSONObject("from")))
                    .setTo(point(case.getJSONObject("to")))
            val via = case.optJSONArray("via") ?: JSONArray()
            for (i in 0 until via.length()) {
                request.addVia(Via.newBuilder().setPlace(point(via.getJSONObject(i))))
            }
            if (case.optBoolean("wanted"))
                request.setChoose(Choose.newBuilder().setWanted(Wanted.newBuilder().setRides("r")))
            val source = PlanSource.valueOf(case.getString("source").uppercase())
            val query = request.build()
            val grant = PublicPlan.check(query, source)
            assertEquals(case.getString("name"), case.getBoolean("allow"), grant != null)
            assertFalse(JourneyQuery(query, cacheOnly = true, source = source).publicTrip)
            // Android's planner attests only station vias. The shared rule can also handle a
            // directory via if a selection owner can establish its provenance independently.
            if (query.viaList.any { it.place.hasPos() }) {
                assertFalse(JourneyQuery(query, cacheOnly = false, source = source).publicTrip)
            }
        }
    }

    @Test
    fun unknownDataCannotRideOnAnApprovedQueryOrPage() {
        val unknown = byteArrayOf(0x78, 1)
        val station = PlaceRef.newBuilder().setId("st:Bern")
        val base =
            PlanRequest.newBuilder()
                .setFrom(station.setExact(true))
                .setTo(PlaceRef.newBuilder().setId("st:Thun"))
                .setOptions(PlanOptions.newBuilder().setWalkSpeed(1f))
                .setChoose(
                    Choose.newBuilder().setShown(Choice.newBuilder().addOffers(Offer.newBuilder().setId("best"))),
                )
                .build()
        assertNotNull(PublicPlan.check(base, PlanSource.STATIONS))
        val via = Via.newBuilder().setPlace(PlaceRef.newBuilder().setId("st:Spiez")).build()
        assertNotNull(PublicPlan.check(base.toBuilder().addVia(via).build(), PlanSource.STATIONS))
        val retiredField = byteArrayOf(0x0a, 4) + "home".toByteArray()
        val offer = Offer.parseFrom(base.choose.shown.getOffers(0).toByteArray() + unknown)
        val shown = base.choose.shown.toBuilder().setOffers(0, offer)
        val coordinate = Coord.parseFrom(coord(47.0, 8.0).toByteArray() + unknown)
        for (changed in
            listOf(
                PlanRequest.parseFrom(base.toByteArray() + unknown),
                base.toBuilder().addVia(Via.getDefaultInstance()).build(),
                base.toBuilder().addVia(Via.parseFrom(retiredField)).build(),
                base.toBuilder().addVia(Via.parseFrom(via.toByteArray() + retiredField)).build(),
                base.toBuilder().setOptions(PlanOptions.parseFrom(base.options.toByteArray() + unknown)).build(),
                base.toBuilder().setChoose(base.choose.toBuilder().setShown(shown)).build(),
                base.toBuilder().setTo(PlaceRef.newBuilder().setPos(coordinate)).build(),
            )) assertNull(PublicPlan.check(changed, PlanSource.DIRECTORY))
    }

    @Test
    fun planPermissionIsCheckedAgainForEveryPageAndVia() = runBlocking {
        val sent = mutableListOf<String>()
        val client = client { request ->
            sent += request.url.pathSegments.last()
            response(request, data(PlanResponse.getDefaultInstance()) + ok).build()
        }
        val station = PlaceRef.newBuilder().setId("st:Bern").build()
        val via = Via.newBuilder().setPlace(station).build()
        val request =
            PlanRequest.newBuilder()
                .setFrom(station.toBuilder().setExact(true))
                .setTo(PlaceRef.newBuilder().setId("st:Thun"))
                .addVia(via)
                .addVia(via)
                .setPage("later")
                .build()
        suspend fun ask(p: PlanRequest, wanted: String? = null) =
            client.planJourneys(p, cacheOnly = false, wanted = wanted)
        failure(14) { ask(request.toBuilder().setFrom(station).build()) }
        failure(14) { ask(request.toBuilder().setTo(station.toBuilder().setPos(coord(47.0, 8.0))).build()) }
        failure(14) { ask(request.toBuilder().setVia(1, via.toBuilder().clearPlace()).build()) }
        failure(14) {
            ask(request.toBuilder().setVia(0, via.toBuilder().setPlace(station.toBuilder().setHeading(0f))).build())
        }
        failure(14) { ask(request, "saved rides") }
        failure(14) { client.reverse(ReverseRequest.newBuilder().setStation("st:").build()) }
        assertTrue(sent.isEmpty())
        failure(14) { ask(request) }
        failure(14) {
            client.planJourneys(request, cacheOnly = false, source = PlanSource.LINK, wanted = "linked rides")
        }
        failure(14) { client.reverse(ReverseRequest.newBuilder().setStation("st:Bern").build()) }
        Rules.forTests = { null }
        failure(14) { ask(request) }
        assertTrue(sent.isEmpty())
    }

    @Test
    fun postsOneBinaryFrameAndDecodesResultAndTrailers() = runBlocking {
        lateinit var posted: Request
        val response = Formation.getDefaultInstance()
        val api = client {
            posted = it
            response(it, data(response) + ok).build()
        }
        val request = FormationRequest.getDefaultInstance()
        assertEquals(response, api.getFormation(request))
        assertEquals("POST", posted.method)
        assertEquals("https://example.invalid/service/kante.v1.Engine/GetFormation", posted.url.toString())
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
        val future = meta
        val custom =
            http
                .newBuilder()
                .addInterceptor {
                    response(it.request(), data(future) + ok).header("Date", "Tue, 01 Jan 2030 00:00:00 GMT").build()
                }
                .build()
        assertEquals(future, KanteClient(http = custom).getMeta())
        assertEquals(offset, EngineClock.offsetMs.value)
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
    fun overloadIsNotAPermanentRefusal() = runBlocking {
        val api = client { response(it).header("grpc-status", "8").build() }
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
    fun cancellationInterruptsPendingCallsAndSocketReads() = runBlocking {
        for (beforeTrailers in listOf(false, true)) {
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
                        if (beforeTrailers) bytes.write(data(meta))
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
                val request = launch { api.getMeta() }
                blocked.await()
                request.cancelAndJoin()
                assertTrue(request.isCancelled)
            }
            assertTrue(cancelled.await(1, TimeUnit.SECONDS))
        }
    }
}
