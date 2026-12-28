package app.omniroute.santiago.fares

import java.io.IOException
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class PublicFareLookupTest {
    @get:Rule val rules = FakeRules()

    private val http = OkHttpClient()

    private fun jsonResponse(request: Request, body: String, code: Int = 200): Response =
        Response.Builder()
            .request(request)
            .protocol(Protocol.HTTP_1_1)
            .code(code)
            .message(if (code == 200) "OK" else "Error")
            .header("Content-Type", "application/json; charset=utf-8")
            .body(body.toResponseBody("application/json; charset=utf-8".toMediaType()))
            .build()

    // 2026-12-16T13:04:00Z == 2026-12-16T14:04:00+0100 in Europe/Zurich
    private val depEpochSec = 1_797_426_240
    // 2026-12-16T14:00:00Z == 2026-12-16T15:00:00+0100 in Europe/Zurich
    private val arrEpochSec = 1_797_429_600

    private fun bernToZurichJourney(): Journey =
        Journey.newBuilder()
            .setId("ic8-bern-zh")
            .setDep(depEpochSec)
            .setArr(arrEpochSec)
            .addLegs(
                Leg.newBuilder()
                    .setRide(
                        RideLeg.newBuilder()
                            .setTripId("ic8")
                            .setServiceDate("2026-12-16")
                            .setLine(Line.newBuilder().setCategory("IC").setName("IC8").setMode(Mode.MODE_RAIL))
                            .setFrom(
                                StopCall.newBuilder()
                                    .setAimedDep(depEpochSec)
                                    .setDep(depEpochSec + 180) // 3 min live delay; lookup must use timetabled aimedDep
                                    .setLive(true)
                                    .setQuay(
                                        Quay.newBuilder()
                                            .setStationId("st:Parentch:1:sloid:7000")
                                            .setStationName("Bern"),
                                    ),
                            )
                            .setTo(
                                StopCall.newBuilder()
                                    .setAimedArr(arrEpochSec)
                                    .setArr(arrEpochSec + 120)
                                    .setLive(true)
                                    .setQuay(
                                        Quay.newBuilder()
                                            .setStationId("st:Parentch:1:sloid:3000")
                                            .setStationName("Zürich HB"),
                                    ),
                            ),
                    ),
            )
            .build()

    @Test
    fun sendsOnTheConnectionTheRulesFindAndHasThemReadTheFare() = runBlocking {
        val seenRequests = mutableListOf<Request>()
        var postedFareBody = ""

        val connectionsPayload = """{"connections":["as they came"]}"""
        val farePayload = """{"currency":"CHF","fares":"as they came"}"""
        val connection = """{"sections":[{"journey":{"operator":"SBB"}}]}"""
        rules.answers["connection"] = connection
        rules.answers["quote"] = JSONObject().put("fare", 56).put("halfFare", 28)

        val lookup =
            PublicFareLookup(
                baseUrl = "https://transport.example.invalid/v1/",
                http =
                    http
                        .newBuilder()
                        .addInterceptor { chain ->
                            val req = chain.request()
                            seenRequests.add(req)
                            when (req.url.pathSegments.last()) {
                                "connections" -> jsonResponse(req, connectionsPayload)
                                "fare" -> {
                                    val buffer = Buffer()
                                    req.body!!.writeTo(buffer)
                                    postedFareBody = buffer.readUtf8()
                                    jsonResponse(req, farePayload)
                                }
                                else -> jsonResponse(req, "{}", 404)
                            }
                        }
                        .build(),
            )

        val journey = bernToZurichJourney()
        // Recording a trip locally never triggers PublicFareLookup
        val store = FareHistoryStore(InMemoryFareStore())
        val bernPlace = Place.newBuilder().setKind(PlaceKind.PLACE_KIND_STATION).setName("Bern").build()
        val zhPlace = Place.newBuilder().setKind(PlaceKind.PLACE_KIND_STATION).setName("Zürich HB").build()
        recordTrip(store, journey, bernPlace, zhPlace)
        assertTrue(seenRequests.isEmpty())

        // User-triggered lookup sends GET /v1/connections then POST /v1/fare
        val quote = lookup.lookupJourney(journey)
        assertNotNull(quote)
        assertEquals(56.0, quote!!.fare!!, 0.001)
        assertEquals(28.0, quote.halfFare!!, 0.001)

        assertEquals(2, seenRequests.size)
        val getReq = seenRequests[0]
        assertEquals("GET", getReq.method)
        assertEquals("8507000", getReq.url.queryParameter("from"))
        assertEquals("8503000", getReq.url.queryParameter("to"))
        assertEquals("2026-12-16", getReq.url.queryParameter("date"))
        assertEquals("14:04", getReq.url.queryParameter("time"))
        assertEquals("5", getReq.url.queryParameter("limit"))
        assertNull(getReq.header("Authorization"))

        val postReq = seenRequests[1]
        assertEquals("POST", postReq.method)
        assertEquals(connection, postedFareBody)

        // the rules get both answers as they came, and the timetable's times
        assertEquals(listOf("connection", "quote"), rules.asked.map { it.first })
        val (match, read) = rules.asked.map { it.second }
        assertEquals(connectionsPayload, match.getString("answer"))
        val ride = match.getJSONArray("rides").getJSONObject(0)
        assertEquals(1, match.getJSONArray("rides").length())
        assertEquals("8507000", ride.getString("from"))
        assertEquals("8503000", ride.getString("to"))
        assertEquals(depEpochSec, ride.getInt("dep"))
        assertEquals(arrEpochSec, ride.getInt("arr"))
        assertEquals("IC", ride.getString("category"))
        assertEquals(farePayload, read.getString("answer"))
    }

    @Test
    fun withoutACertainConnectionNoFareIsAskedForAndOfflineThereIsNone() = runBlocking {
        val seen = mutableListOf<String>()
        fun lookup(answer: (Request) -> Response) =
            PublicFareLookup(
                baseUrl = "https://transport.example.invalid/v1/",
                http =
                    http
                        .newBuilder()
                        .addInterceptor { chain ->
                            seen += chain.request().url.pathSegments.last()
                            answer(chain.request())
                        }
                        .build(),
            )
        val journey = bernToZurichJourney()
        assertNull(lookup { jsonResponse(it, "{}") }.lookupJourney(journey))
        assertEquals(listOf("connections"), seen)

        // a connection, but no fare in the answer
        rules.answers["connection"] = "{}"
        assertNull(lookup { jsonResponse(it, "{}") }.lookupJourney(journey))
        assertEquals(listOf("connections", "connections", "fare"), seen)

        assertNull(lookup { throw IOException("offline") }.lookupJourney(journey))
    }

    @Test
    fun buildsSbbTicketDeepLinkInSwissTime() {
        val extracted = extractJourneyTrip(bernToZurichJourney())
        assertNotNull(extracted)
        val url = extracted!!.sbbUrl
        assertNotNull(url)
        assertTrue(url!!.startsWith("https://www.sbb.ch/en/offer?"))
        assertTrue(url.contains("day=2026-12-16"))
        assertTrue(url.contains("time=14_04"))
        assertTrue(url.contains("moment=dep"))
        assertTrue(url.contains("trip=0_0"))
        assertTrue(url.contains("8507000"))
        assertTrue(url.contains("8503000"))
    }
}
