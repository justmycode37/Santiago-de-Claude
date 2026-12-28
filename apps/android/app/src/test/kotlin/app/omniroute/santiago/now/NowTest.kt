package app.omniroute.santiago.now

import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.sharing.ridesKey
import app.omniroute.santiago.sharing.ridesOf
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import java.time.LocalDate
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

class NowTest {
    @get:Rule val rules = SharedRules.use()
    private val here = Place.newBuilder().setName("Your location").setPos(coord(46.95, 7.44)).build()
    private val home = Place.newBuilder().setName("Private alias").setPos(coord(47.05, 8.31)).build()
    private val query = NowQuery(here, home, PlanOptions.getDefaultInstance(), lessOutside = true)

    private fun ride(id: String, cancelled: Boolean = false, dep: Int = 150): Journey {
        val leg =
            RideLeg.newBuilder()
                .setTripId(id)
                .setServiceDate("2026-03-28")
                .setFrom(StopCall.newBuilder().setDep(dep).setSeq(1))
                .setTo(StopCall.newBuilder().setArr(dep + 150).setSeq(2))
                .setCancelled(cancelled)
        return Journey.newBuilder()
            .setId(id)
            .setDep(dep)
            .setArr(dep + 150)
            .addLegs(Leg.newBuilder().setRide(leg))
            .build()
    }

    @Test
    fun aCommonTrainDoesNotReplaceTheSavedFeeder() {
        val train = ride("IC")
        val plan = PlanResponse.newBuilder().addJourneys(train).build()
        val core = ridesOf(train)
        fun match(rides: String): Journey? {
            val saved = SharedJourney.newBuilder().setRides(rides).setCore(core).build()
            return NowAnswer(query.copy(saved = saved), plan, true, 0).read(100)?.selected?.journey
        }
        assertNull(match("bus|2026-03-28|1|2 " + core))
        assertEquals(train, match(core))
        assertEquals(train, match(ridesKey(core)))
    }

    @Test
    fun cacheMissAndMalformedReplyStopWithoutRetryingElsewhere() = runBlocking {
        for (miss in
            listOf(
                LocalEngine.Answer.Servers,
                LocalEngine.Answer.None,
                LocalEngine.Answer.Done(byteArrayOf(-1), false),
            )) {
            var calls = 0
            val result =
                query.load(100) { method, bytes, alone ->
                    calls++
                    assertEquals("CachedPlan", method)
                    assertTrue(alone)
                    val request = PlanRequest.parseFrom(bytes)
                    assertFalse(request.from.hasName())
                    assertFalse(request.to.hasName())
                    assertTrue(request.choose.lessOutside)
                    miss
                }
            assertNull(result)
            assertEquals(1, calls)
        }
    }

    @Test
    fun eveningEndsAtFourSwissTimeThroughBothClockChanges() {
        val spring = requireNotNull(Evening.of(LocalDate.of(2026, 3, 28), home = false))
        val autumn = requireNotNull(Evening.of(LocalDate.of(2026, 10, 24), home = true))
        assertEquals(23 * 3600, spring.end - spring.start)
        assertEquals(25 * 3600, autumn.end - autumn.start)
        for (evening in listOf(spring, autumn)) {
            val request = query.copy(evening = evening).request()
            assertTrue(request.arriveBy)
            assertEquals(evening.end + 3600, request.time)
        }
    }

    @Test
    fun pickerKeepsTheRideBesideAWalkAndNeverRetriesACacheMiss() = runBlocking {
        val day = LocalDate.of(2026, 3, 28)
        val night = requireNotNull(Evening.of(day, home = false))
        val dep = night.end - 600
        val walk = Walk.newBuilder().setKind(WalkKind.WALK_KIND_DIRECT).setDep(dep).setArr(dep + 120)
        val direct = Journey.newBuilder().setDep(dep).setArr(dep + 120).addLegs(Leg.newBuilder().setWalk(walk))
        val plan = PlanResponse.newBuilder().setWalkOnly(direct).addJourneys(ride("night", dep = dep)).build()
        val picker = query.copy(evening = night, options = PlanOptions.newBuilder().setMaxWalkMin(10f).build())
        val now = dep - 60
        assertNull(picker.loadCached(null, now))
        var calls = 0
        val answer =
            picker.load(now) { method, bytes, alone ->
                calls++
                assertEquals("CachedPlan", method)
                assertTrue(alone)
                val request = PlanRequest.parseFrom(bytes)
                assertTrue(request.arriveBy)
                assertEquals(night.arriveBy, request.time)
                assertFalse(request.from.hasName())
                assertFalse(request.to.hasName())
                LocalEngine.Answer.Done(plan.toByteArray(), false)
            }
        assertEquals("night", answer?.read(now)?.selected?.journey?.id)
        val automatic = picker.copy(evening = Evening.of(day, home = true))
        assertNull(NowAnswer(automatic, plan, false, 0).read(now)?.selected)
        val miss =
            picker.load(now) { _, _, _ ->
                calls++
                LocalEngine.Answer.Servers
            }
        assertNull(miss)
        assertEquals(2, calls)
        val none = picker.load(now) { _, _, _ -> LocalEngine.Answer.Refused(5, "no way") }
        assertNull(requireNotNull(none?.read(now)).selected)
    }

    @Test
    fun savedTripRetainsTimeDirectionAndViaWithoutItsName() {
        val share =
            SharedJourney.newBuilder()
                .setAt(123456)
                .setMode(TimeMode.TIME_MODE_ARRIVE)
                .setVia(ShareEnd.newBuilder().setTitle("Private stop").setPos(here.pos))
                .setViaStayS(600)
                .build()
        val request = query.copy(saved = share).request()
        assertEquals(123456, request.time)
        assertTrue(request.arriveBy)
        assertEquals(600, request.getVia(0).stayS)
        assertFalse(request.getVia(0).place.hasName())
        val train = ride("IC")
        val plan = PlanResponse.newBuilder().addJourneys(train).build()
        val stored = share.toBuilder().setRides(ridesOf(train)).build()
        val result = NowAnswer(query.copy(saved = stored), plan, true, 0).read(100)
        assertEquals("Private stop", result?.selected?.journey?.getVia(0)?.place?.name)
    }

    @Test
    fun aChangingHomeAndADeletedTripDropOutOfTheNextPage() {
        val night = requireNotNull(Evening.of(LocalDate.of(2026, 3, 28), home = true))
        val now = night.end - 1800
        val saved =
            SavedTrip(
                "one",
                SharedJourney.newBuilder().setTo(ShareEnd.newBuilder().setPos(home.pos)).build(),
                now + 720,
                now + 1800,
                1L,
            )
        fun page(destination: Place, trips: List<SavedTrip>) =
            nowPage(
                now,
                here.pos,
                false,
                listOf(SavedPlace("1", destination, "home", "", 0L)),
                emptyList(),
                trips,
                emptyList(),
                false,
            )
        val away = page(home, listOf(saved))
        assertEquals(home, away.targets.single().place)
        assertEquals(night.day, away.evening)
        assertEquals(saved, away.above.single().trip)
        assertEquals(12, away.above.single().minutes)
        val moved = page(here, emptyList())
        assertNull(moved.evening)
        assertTrue(moved.targets.isEmpty())
        assertTrue(moved.above.isEmpty())
    }

    @Test
    fun aPageOfCancellationsAsksEarlierAndStopsAtThreePages() = runBlocking {
        val evening = requireNotNull(Evening.of(LocalDate.of(2026, 3, 28), home = true))
        var pages = 0
        val answer =
            query.copy(evening = evening).load(evening.end - 3600) { method, bytes, alone ->
                assertEquals("CachedPlan", method)
                assertTrue(alone)
                val request = PlanRequest.parseFrom(bytes)
                assertEquals(if (pages == 0) "" else pages.toString(), request.page)
                assertEquals(pages > 0, request.choose.hasShown())
                pages++
                val response =
                    PlanResponse.newBuilder().addJourneys(ride("off", true)).setEarlier(pages.toString()).build()
                LocalEngine.Answer.Done(response.toByteArray(), false)
            }
        assertEquals(4, pages)
        assertNull(requireNotNull(answer).read(evening.end - 3600)?.selected)
    }

    @Test
    fun countdownExpiresEvenWithoutASubsequentPlan() {
        val plan = PlanResponse.newBuilder().addJourneys(ride("IC")).build()
        val answer = NowAnswer(query, plan, true, 0)
        assertEquals("IC", answer.read(180)?.selected?.journey?.id)
        assertNull(answer.read(181)?.selected)
    }

    @Test
    fun cancelledRideCannotTakeTheIndexOfTheFirstUsableJourney() {
        val good = ride("IR")
        val plan = PlanResponse.newBuilder().addJourneys(ride("IC", true)).addJourneys(good).build()
        val previous = Rules.forTests
        try {
            Rules.forTests = {
                val ways = JSONObject(it).getJSONObject("now").getJSONObject("pick").getJSONArray("ways")
                assertEquals(1, ways.length())
                assertEquals(150, ways.getJSONObject(0).getInt("ride"))
                """{"is":{"index":0,"minutes":0,"refresh":90}}"""
            }
            assertEquals(good, NowAnswer(query, plan, true, 0).read(100)?.selected?.journey)
        } finally {
            Rules.forTests = previous
        }
    }
}
