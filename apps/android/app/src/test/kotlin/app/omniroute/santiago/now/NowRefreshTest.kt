package app.omniroute.santiago.now

import app.omniroute.santiago.board.RefreshFlow
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.asked
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.startDelay
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.journeys.word
import app.omniroute.santiago.journeys.words
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.storage.SavedCard
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class NowRefreshTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private val from = Place.newBuilder().setPos(coord(46.95, 7.44)).build()
    private val to = Place.newBuilder().setPos(coord(47.05, 8.31)).build()
    private val query = NowQuery(from, to, PlanOptions.getDefaultInstance(), lessOutside = false)
    private val saved = query.copy(saved = SharedTrip(from, to, T, "st:A|${T + 60}|st:B|IC1"))
    private val train = ride("old", 60, 600)
    private val original = SavedCard(trip("one", train, walk(600, 120), ride("bus", 900, 1200)), T)

    @Test
    fun askingByRideLosesTheWalkAndANewslessReplyMustNotEraseTheDelay() = runBlocking {
        val late = train.ride.from.toBuilder().setLive(true).setDep(T + 300)
        val news = Trip.newBuilder().setTripId("old").setServiceDate(train.ride.serviceDate).addCalls(late)
        val words =
            word(0, 2)
                .setLeave(T + 300)
                .setLateMin(4)
                .addChanges(SaidChange.newBuilder().setLevel(ChangeLevel.CHANGE_LEVEL_TIGHT))
                .build()
        val response = RefreshResponse.newBuilder().setRealtime(true).addSaid(words)
        val asks = mutableListOf<HeldJourney>()
        suspend fun read(card: SavedCard, at: Int, reply: RefreshResponse) =
            saved.refreshSaved(
                card,
                at,
                { question ->
                    asks += asked(question).single()
                    reply.words()
                },
            ) {
                error("must not replan")
            }

        val first = read(original, T + 90, response.addTrips(news).build())
        assertTrue(first.stale)
        val partial = requireNotNull(first.card)
        assertEquals(T, partial.at)
        val next = read(partial, T + 180, response.clearTrips().setSaid(0, words.toBuilder().clearLateMin()).build())
        assertTrue(next.stale)
        assertSame(partial, next.card)
        assertEquals(2, asks.size)
        assertEquals(listOf("old", "", "bus"), asks.first().legsList.map { it.ride.tripId })
        assertEquals(120, asks.last().getLegs(1).walk.durationS)
        assertEquals(T + 60, asks.last().getLegs(0).ride.dep)
        assertEquals(T + 300, asks.last().getLegs(0).ride.lastDep)
        assertEquals(words, asks.last().said)
        val confirmed = requireNotNull(next.card)
        assertEquals(words, confirmed.journey.said)
        assertEquals(4, confirmed.journey.startDelay())
        val bus = Trip.newBuilder().setTripId("bus").setServiceDate(train.ride.serviceDate)
        val complete = read(confirmed, T + 270, response.setSaid(0, words).addTrips(news).addTrips(bus).build())
        assertFalse(complete.stale)
        assertEquals(T + 270, complete.card?.at)
        val failed = read(confirmed, T + 360, response.clearSaid().build())
        assertTrue(failed.stale)
        assertSame(confirmed, failed.card)
    }

    @Test
    fun aTemporaryCacheMissKeepsTheCardUntilTheNextPollCanRestoreIt() = runBlocking {
        val replacement = trip("same", ride("renamed", 60, 600))
        val plan =
            PlanResponse.newBuilder()
                .addJourneys(replacement)
                .setChoice(Choice.newBuilder().setWanted(replacement.id))
                .build()
        var attempts = 0
        suspend fun poll(card: SavedCard?, restored: Boolean = false) =
            saved.refreshSaved(card, T, { throw KanteException(5, "unknown") }, restored) {
                if (++attempts == 1) null else NowAnswer(saved, plan, true, 0)
            }
        val missed = poll(original)
        assertSame(original, missed.card)
        assertTrue(missed.stale)
        val retried = poll(missed.card)
        assertEquals(replacement, retried.card?.journey)
        assertNull(poll(retried.card, restored = true).card)
        assertEquals(2, attempts)
    }

    @Test
    fun aTimetableReplacementGetsOneLiveCheckBeforeTheNextScheduledPoll() = runBlocking {
        val replacement = trip("same", ride("renamed", 60, 600))
        val plan =
            PlanResponse.newBuilder()
                .addJourneys(replacement)
                .setChoice(Choice.newBuilder().setWanted(replacement.id))
                .build()
        val requests = mutableListOf<String>()
        val result =
            saved.refreshSaved(
                original,
                T + 10,
                { question ->
                    requests += asked(question).single().legsList.first().ride.tripId
                    if (requests.size == 1) throw KanteException(5, "unknown")
                    throw KanteException(14, "offline")
                },
            ) {
                NowAnswer(saved, plan, false, 0)
            }
        assertEquals(listOf("old", "renamed"), requests)
        assertTrue(result.stale)
        assertEquals(replacement, result.card?.journey)
        assertEquals(T, result.card?.at)
    }

    @Test
    fun onlyAnUnknownRideAsksAgainAndBestCannotReplaceWanted() = runBlocking {
        val alternative = trip("other", ride("other", 30, 500))
        val restored = trip("same", ride("renamed", 60, 600))
        val choice = Choice.newBuilder().setBest(alternative.id)
        var plans = 0
        suspend fun read(card: SavedCard?, code: Int) =
            saved.refreshSaved(card, T, { throw KanteException(code, "unavailable") }) {
                plans++
                val answer = PlanResponse.newBuilder().addJourneys(alternative).addJourneys(restored).setChoice(choice)
                NowAnswer(saved, answer.build(), true, 0)
            }
        assertNull(read(null, 5).card)
        assertNull(read(SavedCard(trip("foot", walk(0, 30)), T), 5).card)
        assertSame(original, read(original, 14).card)
        assertEquals(0, plans)
        assertNull(read(original, 5).card)
        assertEquals(1, plans)
        choice.setWanted(restored.id)
        assertEquals(restored, read(original, 5).card?.journey)
        assertEquals(2, plans)
    }

    @Test
    fun failedRefreshKeepsTheLastSnapshotUntilASuccessfulEmptyAnswer() {
        val flow = RefreshFlow("now")
        fun apply(previous: NowSnapshot?, value: NowAnswer?, at: Int): NowSnapshot? {
            val ticket = requireNotNull(flow.start())
            val decision = requireNotNull(flow.finish(ticket, success = value != null, kept = previous != null))
            return decision.applyTo(previous, value, at)
        }
        val plan = PlanResponse.newBuilder().addJourneys(Journey.newBuilder().setId("IC")).build()
        val answer = NowAnswer(query, plan, true, 0)
        assertNull(apply(null, null, 10))
        val fresh = requireNotNull(apply(null, answer, 100))
        val failed = apply(fresh, null, 190)
        val stale = requireNotNull(apply(failed, null, 280))
        assertSame(answer, stale.answer)
        assertEquals(100, stale.at)
        assertTrue(stale.stale)
        val empty = NowAnswer(query, PlanResponse.getDefaultInstance(), false, 0)
        val current = requireNotNull(apply(stale, empty, 370))
        assertSame(empty, current.answer)
        assertEquals(370, current.at)
        assertFalse(current.stale)
    }
}
