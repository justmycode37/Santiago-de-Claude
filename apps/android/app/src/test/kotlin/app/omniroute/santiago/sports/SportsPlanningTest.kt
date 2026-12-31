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

    private val station = Place.newBuilder().setName("Alias").setId("st:1").setPos(coord(47.1, 8.2)).build()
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
    fun aDayIsPlannedFromAStationOrAPosition() = runBlocking {
        val client = client(PlanSession(LocalEngine.Answer.None))
        assertTrue(compare(client, draft).partial)
        assertTrue(compare(client, draft.copy(soonest = true)).partial)
        assertTrue(compare(client, draft.copy(from = station.toBuilder().clearId().build())).partial)
        assertTrue(compare(client, draft.startAt(station)).partial)
        assertEquals(List(4) { PlaceRef.newBuilder().setPos(station.pos).build() }, sent.map { it.from })
    }

    @Test
    fun theWayHomeKeepsItsPagesAndTheChoiceSoFar() = runBlocking {
        val ride = Journey.newBuilder().setId("train").addLegs(kante.v1.Leg.newBuilder().setRide(RideLeg.newBuilder()))
        val choice = Choice.newBuilder().addOffers(Offer.newBuilder().setId("train")).build()
        val plan = PlanResponse.newBuilder().addJourneys(ride).setEarlier("prev").setChoice(choice).build()
        val engine = PlanSession(LocalEngine.Answer.Done(plan.toByteArray(), false))
        val client = engine.offlineClient(folder.root)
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
        assertEquals(station, home.to)
        val requests = engine.queries
        assertEquals(3, requests.size)
        assertEquals(station.pos, requests.first().from.pos)
        assertTrue(requests.drop(1).all { it.to.pos == station.pos && it.arriveBy })
        assertEquals("prev", requests.last().page)
        assertEquals(choice, requests.last().choose.shown)
        assertTrue(requests.all { it.choose.lessOutside })
        assertTrue(engine.remoteCalls.isEmpty())
    }

    @Test
    fun anAlternativeIsPlannedFromTheOtherPlaceWithoutRetries() = runBlocking {
        val client = client(PlanSession(LocalEngine.Answer.None))
        val start = station.asOriginRef()
        val valley = PlaceRef.newBuilder().setPos(coord(46.5, 7.6)).build()
        val top = PlaceRef.newBuilder().setPos(coord(46.6, 7.7)).build()
        val request = PlanRequest.newBuilder().setFrom(start).setTo(top).build()
        for (origin in listOf(valley, start)) {
            val result = runCatching { client.sportsAlternative(request, origin, top, 123) }
            assertTrue(result.exceptionOrNull() is IOException)
        }
        assertEquals(listOf(valley, start), sent.map { it.from })
        assertTrue(sent.all { it.time == 123 })
    }

    private suspend fun client(session: PlanSession): KanteClient =
        localClient(session) { method, request ->
            check(method == "Plan")
            sent += PlanRequest.parseFrom(request)
            throw IOException("No local route")
        }
}
