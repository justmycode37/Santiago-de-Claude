package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.*
import app.omniroute.santiago.kante.localClient
import java.io.IOException
import java.time.LocalDate
import java.time.LocalTime
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SportsPlanningTest {
    @get:Rule val folder = TemporaryFolder()
    @get:Rule val rules = SharedRules.use()
    private val sent = mutableListOf<PlanRequest>()

    private fun publicClient() = localClient { method, request ->
        check(method == "Plan")
        sent += PlanRequest.parseFrom(request)
        throw IOException("No local route")
    }

    private val station = Place.newBuilder().setName("Private alias").setId("st:1").setPos(coord(47.1, 8.2)).build()
    private val draft = SkiDayDraft(LocalDate.now().plusDays(2), LocalTime.NOON, station)
    private val area =
        parseArea(
            Sport.SKI,
            """{"b":[7,46,8,47],"lifts":[{"n":"Base","c":[[7.1,46.1],[7.1,46.2]]}]}""",
        )!!

    private suspend fun compare(client: KanteClient, start: SkiDayDraft): DayComparison {
        SharedRules.use()
        val real = checkNotNull(Rules.forTests)
        Rules.forTests = { if (!it.contains("\"ski-day\"")) real(it) else """{"is":[{"lift":0}]}""" }
        return compareValleys(
            null,
            SkiDayHost(client, PlanOptions.getDefaultInstance(), true, station) {},
            area,
            SkiValleys(JSONArray(), JSONArray()),
            start,
        )
    }

    @Test
    fun inheritedStationAndGpsStayLocalEvenOnRetryButChoosingTheSameStationCanAsk() = runBlocking {
        val client = publicClient()
        assertTrue(compare(client, draft).partial)
        assertTrue(compare(client, draft.copy(soonest = true)).partial)
        assertTrue(compare(client, draft.copy(from = station.toBuilder().clearId().build())).partial)
        assertTrue(compare(client, draft.startAtStation(station, privateArea = true)).partial)
        assertTrue(sent.isEmpty())
        compare(client, draft.startAtStation(station, privateArea = false))
        assertEquals(station.id, sent.single().from.id)
        assertTrue(sent.single().from.exact)
        assertFalse(sent.single().from.hasPos())
        assertFalse(sent.single().from.hasName())
    }

    @Test
    fun privateSelectionAndReturnPagesKeepTheOriginalPolicyAndChoice() = runBlocking {
        val ride = Journey.newBuilder().setId("train").addLegs(kante.v1.Leg.newBuilder().setRide(RideLeg.newBuilder()))
        val choice = Choice.newBuilder().addOffers(Offer.newBuilder().setId("train")).build()
        val plan = PlanResponse.newBuilder().addJourneys(ride).setEarlier("prev").setChoice(choice).build()
        val engine = CachedPlanSession(LocalEngine.Answer.Done(plan.toByteArray(), false))
        val client = client(engine)
        val outbound = compare(client, draft).plans.getValue(0)
        val trip = outbound.open(outbound.trips.single())
        assertTrue(trip.journey.hasHeld())
        val selected = DayChoice(0, 1.0, trip, 1, 2, false, false)
        // Switch the current origin while the old selection is open.
        val host = SkiDayHost(client, trip.request.options, true, null) {}
        var page = 0
        SharedRules.use()
        val shared = checkNotNull(Rules.forTests)
        Rules.forTests = { request ->
            if (!request.contains("\"ski-day\"")) shared(request)
            else if (page++ == 0) """{"is":{"earlier":true}}""" else """{"is":{"index":0}}"""
        }
        val home = skiHome(null, host, draft.day, selected).last!!
        assertFalse(home.publicTrip)
        val requests = engine.queries
        assertEquals(3, requests.size)
        assertEquals(station.pos, requests.first().from.pos)
        assertTrue(requests.drop(1).all { it.to.pos == station.pos && it.arriveBy })
        assertEquals("prev", requests.last().page)
        assertEquals(choice, requests.last().choose.shown)
        assertTrue(requests.all { it.choose.lessOutside })
        assertTrue(sent.isEmpty())
    }

    @Test
    fun replacingThePrivateOriginWithAValleyDoesNotAllowFallback() = runBlocking {
        val engine = CachedPlanSession(LocalEngine.Answer.None)
        val client = client(engine)
        val start = station.asOriginRef()
        val valley = PlaceRef.newBuilder().setPos(coord(46.5, 7.6)).build()
        val top = PlaceRef.newBuilder().setPos(coord(46.6, 7.7)).build()
        val request = PlanRequest.newBuilder().setFrom(start).setTo(top).build()
        for (origin in listOf(valley, start)) {
            val result = runCatching { client.sportsAlternative(request, false, origin, top, 123) }
            assertTrue(result.exceptionOrNull() is IOException)
        }
        assertEquals(listOf(valley, start), engine.queries.map { it.from })
        assertTrue(sent.isEmpty())
        val public = publicClient()
        runCatching { public.sportsAlternative(request, true, valley, top, 123) }
        assertEquals(valley, sent.single().from)
        assertEquals(123, sent.single().time)
    }

    private suspend fun client(session: CachedPlanSession): KanteClient =
        localClient(session) { method, request ->
            check(method == "Plan")
            sent += PlanRequest.parseFrom(request)
            throw IOException("No local route")
        }
}
