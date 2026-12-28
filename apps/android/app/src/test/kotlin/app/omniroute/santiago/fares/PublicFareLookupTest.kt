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
import org.junit.Test

class PublicFareLookupTest {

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
    fun matchesExactSingleConnectionWithCompactSwissOffsetAndQuotesChfSecondClass() = runBlocking {
        val seenRequests = mutableListOf<Request>()
        var postedFareBody = ""

        val connectionsPayload =
            """
            {
              "connections": [
                {
                  "from": { "station": { "id": "8507000", "name": "Bern" } },
                  "to": { "station": { "id": "8503000", "name": "Zürich HB" } },
                  "sections": [
                    {
                      "walk": { "duration": 120 },
                      "journey": null
                    },
                    {
                      "departure": {
                        "station": { "id": "008507000", "name": "Bern" },
                        "departure": "2026-12-16T14:04:00+0100"
                      },
                      "arrival": {
                        "station": { "id": "8503000", "name": "Zürich HB" },
                        "arrival": "2026-12-16T15:00:00+0100"
                      },
                      "journey": { "name": "IC 8", "category": "IC", "number": "808", "operator": "SBB" }
                    }
                  ]
                },
                {
                  "sections": [
                    {
                      "departure": {
                        "station": { "id": "8507000" },
                        "departure": "2026-12-16T14:06:00+0100"
                      },
                      "arrival": {
                        "station": { "id": "8503000" },
                        "arrival": "2026-12-16T15:18:00+0100"
                      },
                      "journey": { "category": "IR" }
                    }
                  ]
                }
              ]
            }
            """
                .trimIndent()

        val farePayload =
            """
            {
              "currency": "CHF",
              "fares": {
                "2nd": { "full": 56.0, "halfFare": 28.0 },
                "1st": { "full": 98.0, "halfFare": 49.0 }
              }
            }
            """
                .trimIndent()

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
        assertEquals(
            "SBB",
            JSONObject(postedFareBody)
                .getJSONArray("sections")
                .getJSONObject(1)
                .getJSONObject("journey")
                .getString("operator"),
        )
    }

    @Test
    fun returnsNullWithoutAssumingFareOnAmbiguousMismatchNonChfOrOffline() = runBlocking {
        val journey = bernToZurichJourney()

        // 1. Ambiguous: two identical ride candidates -> must not guess either
        var fareCalls = 0
        val duplicateCandidate =
            """
            {
              "sections": [
                {
                  "departure": { "station": { "id": "8507000" }, "departure": "2026-12-16T14:04:00+0100" },
                  "arrival": { "station": { "id": "8503000" }, "arrival": "2026-12-16T15:00:00+0100" },
                  "journey": { "category": "IC" }
                }
              ]
            }
            """
                .trimIndent()
        val ambiguousLookup =
            PublicFareLookup(
                baseUrl = "https://transport.example.invalid/v1/",
                http =
                    http
                        .newBuilder()
                        .addInterceptor { chain ->
                            val req = chain.request()
                            if (req.url.pathSegments.last() == "fare") fareCalls++
                            jsonResponse(req, """{"connections": [$duplicateCandidate, $duplicateCandidate]}""")
                        }
                        .build(),
            )
        assertNull(ambiguousLookup.lookupJourney(journey))
        assertEquals(0, fareCalls)

        // 2. Non-CHF currency -> rejected
        val eurLookup =
            PublicFareLookup(
                baseUrl = "https://transport.example.invalid/v1/",
                http =
                    http
                        .newBuilder()
                        .addInterceptor { chain ->
                            val req = chain.request()
                            if (req.url.pathSegments.last() == "connections") {
                                jsonResponse(req, """{"connections": [$duplicateCandidate]}""")
                            } else {
                                jsonResponse(
                                    req,
                                    """{"currency": "EUR", "fares": {"2nd": {"full": 42.0, "halfFare": 21.0}}}""",
                                )
                            }
                        }
                        .build(),
            )
        assertNull(eurLookup.lookupJourney(journey))

        // 3. Offline / IOException -> returns null cleanly
        val offlineLookup =
            PublicFareLookup(
                baseUrl = "https://transport.example.invalid/v1/",
                http = http.newBuilder().addInterceptor { throw IOException("offline") }.build(),
            )
        assertNull(offlineLookup.lookupJourney(journey))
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
