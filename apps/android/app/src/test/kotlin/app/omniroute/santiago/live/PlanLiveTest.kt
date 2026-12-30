package app.omniroute.santiago.live

import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.journeys.Transfer
import app.omniroute.santiago.kante.LiveWire
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.applyTrips
import app.omniroute.santiago.tracking.buildModel
import app.omniroute.santiago.tracking.key
import app.omniroute.santiago.tracking.tripKey
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.*
import kante.v1.PlaceRef
import kante.v1.Via
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class PlanLiveTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val now = T * 1000L
    private val train = ride("a", 60, 600)
    private val bus = ride("b", 840, 1100)
    private val transfer = walk(600, 60)
    private val end = walk(1100, 65, WalkKind.WALK_KIND_EGRESS)
    private val first = trip("one", train, transfer, bus, end)
    private val other = trip("two", train, walk(600, 200, WalkKind.WALK_KIND_EGRESS))
    private val plan = offer(first, other)
    private val opts = PlanOptions.newBuilder().setTransferMarginS(45).build()

    private fun answer(ride: Leg, late: Int = 0, platform: String = "7", cancelled: Boolean = false): Trip {
        val r = ride.ride
        return Trip.newBuilder()
            .setTripId(r.tripId)
            .setServiceDate(r.serviceDate)
            .addCalls(
                r.from
                    .toBuilder()
                    .setDep(r.from.dep + late)
                    .setLive(true)
                    .setQuay(r.from.quay.toBuilder().setLabel(platform)),
            )
            .addCalls(r.to.toBuilder().setArr(r.to.arr + late).setLive(true))
            .setCancelled(cancelled)
            .build()
    }

    /** Said of [first], or with a walk to it: to leave at [leave], and of the change what [change] says. */
    private fun says(leave: Int, change: SaidChange.Builder.() -> Unit = {}): JourneySaid =
        JourneySaid.newBuilder()
            .setLeave(T + leave)
            .setBeThere(T + leave + 60)
            .addRides(SaidRide.getDefaultInstance())
            .addRides(SaidRide.getDefaultInstance())
            .addChanges(SaidChange.newBuilder().setSpareS(-20).apply(change))
            .build()

    private fun answers(trips: List<Trip>, vararg said: JourneySaid, realtime: Boolean = true): RefreshResponse =
        RefreshResponse.newBuilder().addAllTrips(trips).addAllSaid(said.toList()).setRealtime(realtime).build()

    @Test
    fun askedOnlyOfTripsThatAreOnOrSoon() {
        fun Journey.isOpen(at: Int, vararg heard: Pair<Leg, Int>) =
            isOpen((T + at).toLong(), heard.associate { (leg, s) -> leg.ride.key to (T + s).toLong() })
        assertTrue(first.isOpen(0))
        assertFalse(first.isOpen(-1800))
        assertFalse(first.isOpen(3000))
        assertTrue("the bus is still to come", first.isOpen(800, train to 720))
        assertFalse("both were there", first.isOpen(1300, train to 720, bus to 1220))
        assertFalse(other.isOpen(800, train to 720))
        assertTrue("offline since: it may be late by now", other.isOpen(800, train to 700))
        assertTrue("never heard of", other.isOpen(800))
    }

    @Test
    fun flatRideIndicesSkipWalksAndAccountForOfflineGaps() {
        val seen = mapOf(train.ride.key to (T + 720).toLong())
        val poll = first.livePoll(now + 800_000L, seen)
        assertEquals(listOf(1), LiveWire.poll(poll)?.due)
        assertEquals(listOf(0, 1), LiveWire.poll(first.livePoll(now + 800_000L))?.due)
        val early = first.livePoll(now - 3_600_000L).copy(followed = true)
        assertEquals(300_000L, LiveWire.poll(early)?.delayMs())
        assertTrue(checkNotNull(LiveWire.poll(early)).due.isEmpty())
        assertEquals(120_000L, LiveWire.poll(poll.copy(failed = true, lowPower = true))?.delayMs())
    }

    @Test
    fun noticesUseEngineSecondsAndOnlyLiveForecasts() {
        val forecast = applyTrips(first, mapOf(train.ride.key to LiveTrip(answer(train), now)))
        val poll = forecast.livePoll(now + 75_000, liveAtMs = now)
        assertEquals(LiveWire.Notice.STALE, LiveWire.poll(poll)?.notice)
        assertEquals(LiveWire.Notice.NONE, LiveWire.poll(poll.copy(now = poll.now - 0.001))?.notice)
        assertEquals(LiveWire.Notice.OFFLINE, LiveWire.poll(poll.copy(offline = true))?.notice)
        assertEquals(LiveWire.Notice.NONE, LiveWire.poll(poll.copy(arrived = true))?.notice)
        assertEquals(LiveWire.Notice.NONE, LiveWire.poll(first.livePoll(now + 75_000, liveAtMs = now))?.notice)
    }

    @Test
    fun realTimeCallsUpdateBothRowsAndRecomputeWalkAndMargin() = runBlocking {
        val asked = mutableListOf<Int>()
        val refinements = AtomicInteger()
        val news = listOf(answer(train, late = 260), answer(bus, late = 20, platform = "8"))
        val reader =
            PlanLive({
                asked += it.size
                answers(news, says(320) { setMissedOverS(0) }, says(320))
            }) { j, options ->
                assertEquals(opts, options)
                refinements.incrementAndGet()
                j
            }
        val result = reader.update(plan, first, opts, now, true)
        val fresh = result.selected
        assertEquals(true, result.answered)
        assertEquals(fresh, result.plan!!.journeysList.first())
        assertEquals(T + 320, fresh.dep)
        assertEquals(T + 860, fresh.getLegs(1).walk.dep)
        assertEquals("8", fresh.getLegs(2).ride.from.quay.label)
        assertEquals(-105, fresh.getLegs(1).walk.slackS)
        assertEquals(T + 1185, fresh.arr)
        assertEquals(fresh.arr - fresh.dep, fresh.durationS)
        assertTrue(fresh.transfers().single().missed)
        assertEquals(T + 1060, result.plan.getJourneys(1).arr)
        assertEquals("one question for both", listOf(2), asked)
        assertEquals(2, refinements.get())
        // A quick return from a stop does not ask again.
        reader.update(result.plan, fresh, opts, now + 1_000, true)
        assertEquals(1, asked.size)
        reader.update(result.plan, fresh, opts, now + 30_000, true)
        assertEquals(2, asked.size)
    }

    @Test
    fun noMoreLegsThanAQuestionMayHaveAndNoneIsLeftOut() = runBlocking {
        val asked = mutableListOf<List<HeldJourney>>()
        val reader =
            PlanLive({ some ->
                asked += some
                val trips = some.flatMap { it.legsList }.filter { it.ride.tripId == "r100" }
                answers(
                    trips.map { answer(ride("r100", 70, 710), late = 300) },
                    *some.map { says(it.getLegs(0).ride.dep - T) }.toTypedArray(),
                )
            }) { j, _ ->
                j
            }
        val many = offer(first, *(0..100).map { trip("e$it", ride("r$it", 70, 710)) }.toTypedArray())
        val result = reader.update(many, first, opts, now, true).plan!!
        assertEquals(listOf(97, 5), asked.map { it.size })
        assertTrue(asked.all { some -> some.sumOf { it.legsCount } <= 100 })
        assertTrue(result.journeysList.all { it.hasSaid() })
        assertEquals("the last one too", T + 370, result.getJourneys(101).getLegs(0).ride.from.dep)
        // The second question gets no answer: that of the first counts all the same
        var isOffline = true
        val held = mutableListOf<HeldJourney>()
        val half =
            PlanLive({ some ->
                if (isOffline && some.none { it.getLegs(0).ride.tripId == first.getLegs(0).ride.tripId })
                    throw IOException("offline")
                held += some
                answers(listOf(answer(train, late = 260)), *some.map { says(60) }.toTypedArray())
            }) { j, _ ->
                j
            }
        val partly = half.update(many, first, opts, now, true)
        assertEquals(true, partly.answered)
        assertEquals(T + 320, partly.selected.getLegs(0).ride.from.dep)
        assertFalse(partly.plan!!.getJourneys(101).hasSaid())
        // Nothing is known of those rides then, also once they should have arrived by the timetable
        half.update(many, first, opts, now + 1_000_000, true)
        isOffline = false
        held.clear()
        half.update(many, first, opts, now + 1_100_000, true)
        assertFalse(held.flatMap { it.legsList }.single { it.ride.tripId == "r100" }.ride.hasLastAt())
    }

    /** One stays on the way, and walks on from there to the end: an hour's stay is no walk. */
    @Test
    fun theWalkAtTheEndBeginsWhenTheEngineSays() = runBlocking {
        val said = says(60).toBuilder().setFreeAt(T + 2660).build()
        val reader = PlanLive({ answers(listOf(answer(train, late = 260)), said) }) { j, _ -> j }
        for (way in
            listOf(
                listOf(walk(2400, 200, WalkKind.WALK_KIND_FROM_VIA)),
                listOf(walk(600, 60, WalkKind.WALK_KIND_TO_VIA), walk(2400, 200, WalkKind.WALK_KIND_FROM_VIA)),
            )) {
            val stay = trip("stay", train, *way.toTypedArray())
            val shown = reader.update(offer(stay), stay, opts, now, false, force = true).selected
            assertEquals(T + 2660, shown.legsList.last().walk.dep)
            assertEquals(T + 2860, shown.arr)
            val followed = buildModel(shown, emptyMap(), emptyMap(), 0)
            assertEquals((T + 2860) * 1000L, followed.end)
        }
    }

    @Test
    fun theWalkToTheFirstTrainEndsWhenTheEngineSays() = runBlocking {
        var said = says(0)
        val reader = PlanLive({ answers(listOf(answer(train, late = 180)), said) }) { j, _ -> j }
        // (measured here it takes 90 s, not 60)
        val start = trip("one", walk(-90, 90, WalkKind.WALK_KIND_ACCESS), train, transfer, bus, end)
        suspend fun after(leave: Int): Journey {
            said = says(leave)
            return reader.update(offer(start), start, opts, now, false, force = true).selected
        }
        val later = after(120)
        assertEquals(listOf(T + 90, T + 180), later.getLegs(0).walk.let { listOf(it.dep, it.arr) })
        assertEquals(T + 90, later.dep)
        assertEquals(later.arr - later.dep, later.durationS)
        assertEquals("it is late, but does not run", T - 90, after(-60).dep)
    }

    @Test
    fun aChangeStandsByTheEnginesWord() {
        fun change(said: JourneySaid?, room: Int, walkS: Int, stayS: Int = 0): Transfer {
            val there = ride("a", 0, 600) { setTo(to.toBuilder().setQuay(to.quay.toBuilder().setStationId("st:a"))) }
            val journey = trip("j", there, walk(600, walkS), ride("b", 600 + room + stayS, 2000)).toBuilder()
            if (stayS > 0)
                journey.addVia(Via.newBuilder().setPlace(PlaceRef.newBuilder().setId("st:a")).setStayS(stayS))
            return journey.apply { if (said != null) setSaid(said) }.build().transfers().single()
        }
        val stands = says(0) { setSpareS(30) }
        assertFalse("too short by our own walk only", change(stands, 240, 250).missed)
        assertFalse("30 s later than said", change(stands, 210, 250).missed)
        assertFalse("but there is time enough", change(stands, 209, 200).missed)
        assertTrue("gone", change(stands, -1, 0).missed)
        assertFalse(change(says(0) { setSpareS(0) }, 240, 250).missed)
        assertTrue(change(says(0) { setMissedOverS(240) }, 240, 250).missed)
        assertFalse("nothing said yet", change(null, 200, 250).missed)
        assertTrue(change(null, -1, 0).missed)
        assertFalse("too short for the stay only", change(null, -600, 0, stayS = 600).missed)
        assertTrue("gone before one is there", change(null, -601, 0, stayS = 600).missed)
    }

    /** The timetable's arrival is past, but the train may be late: it is asked for again. */
    @Test
    fun withoutLiveDataNoTrainIsOver() = runBlocking {
        var realtime = false
        val asked = mutableListOf<HeldJourney>()
        val reader =
            PlanLive({
                asked += it
                answers(listOf(answer(train)), says(60), realtime = realtime)
            }) { j, _ ->
                j
            }
        suspend fun ask(at: Int) = reader.update(offer(other), other, opts, (T + at) * 1000L, false).answered
        assertEquals(false, ask(730))
        realtime = true
        assertEquals("no live data a second ago is no reason to wait", true, ask(731))
        assertEquals(0, asked.last().getLegs(0).ride.lastAt)
        assertNull("now it is over", ask(800))
        assertEquals(2, asked.size)
    }

    /** Some steps along the platform: the engine says when to set out, and no more. */
    @Test
    fun aFewStepsToALateTrainStartLaterToo() = runBlocking {
        val steps = trip("steps", walk(40, 20, WalkKind.WALK_KIND_ACCESS), train)
        val said = says(300).toBuilder().clearBeThere().build()
        val reader = PlanLive({ answers(listOf(answer(train, late = 260)), said) }) { j, _ -> j }
        assertEquals(T + 300, reader.update(offer(steps), steps, opts, now, false).selected.dep)
        // Measured here it is two minutes: one is there when the engine's few steps would have ended
        val longer =
            steps.held().toBuilder().setLegs(0, walk(-60, 120, WalkKind.WALK_KIND_ACCESS)).setDep(T - 60).build()
        val shown = reader.update(offer(longer), longer, opts, now, false, force = true).selected
        assertEquals(listOf(T + 200, T + 320), shown.getLegs(0).walk.let { listOf(it.dep, it.arr) })
    }

    /** One walks to a place on the way first, and is there too late for the first train. */
    @Test
    fun theFirstTrainIsMissedByTheEnginesWord() {
        fun first(level: ChangeLevel) =
            trip("via", walk(-600, 600, WalkKind.WALK_KIND_TO_VIA), train)
                .toBuilder()
                .setSaid(says(-600).toBuilder().setFirst(SaidChange.newBuilder().setLevel(level)))
                .build()
        assertTrue(first(ChangeLevel.CHANGE_LEVEL_MISSED).missed)
        assertFalse(first(ChangeLevel.CHANGE_LEVEL_OK).missed)
    }

    @Test
    fun oneQuestionForAllAndTheEnginesWordCounts() = runBlocking {
        val start =
            trip("one", walk(-60, 60, WalkKind.WALK_KIND_ACCESS), train, transfer, bus, end)
                .toBuilder()
                .setSaid(says(-60))
                .build()
        val offered = offer(start).held()
        assertSame("held once, as it came", offered.getJourneys(0), offered.held().getJourneys(0))
        val asked = mutableListOf<List<HeldJourney>>()
        var answer: (List<HeldJourney>) -> RefreshResponse = { throw IOException("offline") }
        val reader =
            PlanLive(
                ask = {
                    asked += it
                    answer(it)
                },
                refine = { j, _ -> j },
            )
        suspend fun after(shown: Journey, at: Int) =
            reader.update(offer(shown), shown, opts, (T + at) * 1000L, true, force = true)

        // No answer: what is known stands
        var result = after(offered.getJourneys(0), 0)
        assertEquals(offered.getJourneys(0), result.selected)
        assertEquals(false, result.answered)
        // (3 min off the times of its trains: so it can only be the engine's word)
        val missed = says(440) { setMissedOverS(20) }
        answer = { answers(listOf(answer(train, late = 260)), missed) }
        result = after(result.selected, 10)
        assertEquals(T + 440, result.selected.dep)
        assertEquals("nothing new of the bus", true, result.answered)
        assertEquals("by the engine", 20, result.selected.said.getChanges(0).missedOverS)
        // Then it is asked with what is known last, and with the times it came with.
        answer = { answers(emptyList(), says(440), realtime = false) }
        result = after(result.selected, 1000)
        assertEquals("no live data at all", false, result.answered)
        val rides = asked.last().single().legsList.filter { it.hasRide() }.map { it.ride }
        assertEquals(listOf(T + 60, T + 840), rides.map { it.dep })
        assertEquals("known by the plan, if not heard of", listOf(T + 320, T + 840), rides.map { it.lastDep })
        assertEquals(listOf(T + 10, 0), rides.map { it.lastAt })
        assertEquals(missed, asked.last().single().said)
        // There already: over, but only for one who has live data
        after(result.selected, 1200)
        assertEquals(0, asked.last().single().getLegs(3).ride.lastAt)
        answer = { answers(emptyList(), says(440)) }
        assertEquals(true, after(result.selected, 1201).answered)
        after(result.selected, 1202)
        assertEquals(T + 1201, asked.last().single().getLegs(3).ride.lastAt)
        assertTrue("no place goes with it", asked.flatten().all { "pos" !in it.toString() })
    }

    @Test
    fun aTripPutTogetherHereIsAskedAsItIs() = runBlocking {
        var asked: HeldJourney? = null
        val reader =
            PlanLive({
                asked = it.single()
                answers(emptyList(), says(60))
            }) { j, _ ->
                j
            }
        assertFalse(first.hasSaid() || first.hasHeld())
        assertEquals(says(60), reader.update(offer(first), first, opts, now, false).selected.said)
        assertFalse(asked!!.hasSaid())
        assertEquals(listOf("a", "", "b", ""), asked!!.legsList.map { it.ride.tripId })
        assertEquals(60, asked!!.getLegs(1).walk.durationS)
        assertFalse("new times, and nothing said of them", applyTrips(asWasSaid(), late()).hasSaid())
    }

    private fun asWasSaid() = first.toBuilder().setSaid(says(60)).build()

    private fun late() = mapOf(tripKey("a", "20270115") to LiveTrip(answer(train, late = 260), now))

    @Test
    fun errorKeepsLastValidCallsAndCancelledRideCanBeReinstated() = runBlocking {
        var answer: () -> RefreshResponse = {
            answers(listOf(answer(train, cancelled = true), answer(bus, 87)), says(60))
        }
        val reader = PlanLive({ answer() }) { j, _ -> j }
        val result = reader.update(plan, first, opts, now, false)
        assertTrue(result.selected.cancelled)
        answer = { throw IOException("offline") }
        val offline = reader.update(result.plan, result.selected, opts, now + 32_000, false)
        assertSame(result.selected, offline.selected)
        assertEquals(false, offline.answered)
        answer = { answers(listOf(answer(train)), says(60)) }
        val next = reader.update(result.plan, result.selected, opts, now + 64_000, false)
        assertFalse(next.selected.cancelled)
        assertEquals(T + 1187, next.selected.getLegs(2).ride.to.arr)
    }

    @Test
    fun anotherTripsNewsDoesNotRefreshAMissingForecast() = runBlocking {
        var news = listOf(answer(train, late = 125), answer(bus))
        val reader = PlanLive({ answers(news, says(185)) }) { j, _ -> j }
        val late = reader.update(plan, first, opts, now, false)
        assertEquals(true, late.answered)
        news = listOf(answer(bus, late = 90))
        val partial = reader.update(late.plan, late.selected, opts, now + 1000, false, force = true)
        assertEquals(false, partial.answered)
        assertEquals(T + 185, partial.selected.getLegs(0).ride.from.dep)
        assertEquals(T + 930, partial.selected.getLegs(2).ride.from.dep)
        news = listOf(answer(train), answer(bus))
        val recovered = reader.update(partial.plan, partial.selected, opts, now + 2000, false)
        assertEquals(true, recovered.answered)
        assertEquals(T + 60, recovered.selected.getLegs(0).ride.from.dep)
    }

    @Test
    fun wrongTripDateNeverReplacesAStop() = runBlocking {
        val tomorrow = answer(train, late = 260).toBuilder().setServiceDate("20270116").build()
        val reader = PlanLive({ answers(listOf(tomorrow), says(60), says(60)) }) { j, _ -> j }
        val result = reader.update(plan, first, opts, now, true)
        assertEquals(listOf(train, bus), result.selected.legsList.filter { it.hasRide() })
    }
}
