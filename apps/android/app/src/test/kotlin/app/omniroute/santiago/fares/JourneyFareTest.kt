package app.omniroute.santiago.fares

import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class JourneyFareTest {

    // 2026-12-16 14:04 → 15:00 Europe/Zurich
    private val dep = 1_797_426_240
    private val arr = 1_797_429_600

    private fun call(stationId: String, name: String, aimedDep: Int? = null, aimedArr: Int? = null): StopCall {
        val b = StopCall.newBuilder().setQuay(Quay.newBuilder().setStationId(stationId).setStationName(name))
        if (aimedDep != null) b.setAimedDep(aimedDep).setDep(aimedDep + 120)
        if (aimedArr != null) b.setAimedArr(aimedArr).setArr(aimedArr + 60)
        return b.build()
    }

    private fun journey(fromStation: String = "st:Parentch:1:sloid:7000"): Journey =
        Journey.newBuilder()
            .setId("ic8")
            .setDep(dep)
            .setArr(arr)
            .addLegs(
                Leg.newBuilder()
                    .setRide(
                        RideLeg.newBuilder()
                            .setTripId("ic8")
                            .setLine(Line.newBuilder().setCategory("IC").setName("IC8").setMode(Mode.MODE_RAIL))
                            .setFrom(call(fromStation, "Bern", aimedDep = dep))
                            .setTo(call("st:Parentch:1:sloid:3000", "Zürich HB", aimedArr = arr)),
                    ),
            )
            .build()

    private fun extracted(): ExtractedJourneyTrip = extractJourneyTrip(journey())!!

    private val quote = TicketFare(fare = 56.0, halfFare = 28.0)

    private fun input(text: String, edited: Boolean = false) = FareInput(text, edited)

    // ---- eligibility and what the rows say ----

    @Test
    fun quoteOnlyWithATicketLinkAndCompleteSections() {
        val trip = extracted()
        assertNotNull(trip.sbbUrl)
        assertTrue(fareQuoteEligible(trip))
        // a first stop without a public id: no ticket link, so no lookup (the web's fareRow(!!ticket))
        val noId = extractJourneyTrip(journey(fromStation = "custom:somewhere"))!!
        assertNull(noId.sbbUrl)
        assertFalse(fareQuoteEligible(noId))
    }

    @Test
    fun coreRowShowsTheQuoteAtTheRiderRateOnlyWithATicket() {
        assertEquals(56.0, coreFareAmount(quote, hasHalfFare = false, hasTicket = true)!!, 0.0)
        assertEquals(28.0, coreFareAmount(quote, hasHalfFare = true, hasTicket = true)!!, 0.0)
        assertNull(coreFareAmount(quote, hasHalfFare = false, hasTicket = false))
        assertNull(coreFareAmount(null, hasHalfFare = false, hasTicket = true))
        assertNull(coreFareAmount(TicketFare(fare = 56.0, halfFare = null), hasHalfFare = true, hasTicket = true))
    }

    @Test
    fun tripRowPrefersTheLivePriceThenTheRouteSavedPrice() {
        val previous = RouteSavedFare(fare = 50.0, halfFare = 25.0, date = "2026-12-01")
        val live = tripFareSummary(quote, previous, hasHalfFare = true, hasTicket = true)
        assertEquals(28.0, live.amount!!, 0.0)
        assertTrue(live.live)
        assertEquals("2nd class", live.caption)
        assertEquals("Half Fare", live.rate)
        assertNull(live.detail)

        val savedOnly = tripFareSummary(null, previous, hasHalfFare = false, hasTicket = true)
        assertEquals(50.0, savedOnly.amount!!, 0.0)
        assertFalse(savedOnly.live)
        assertEquals("Saved price", savedOnly.caption)
        assertEquals("Saved on {1}. Enter the price for this trip.", savedOnly.detail)
        assertEquals("2026-12-01", savedOnly.savedDate)

        val none = tripFareSummary(null, null, hasHalfFare = false, hasTicket = true)
        assertNull(none.amount)
        assertEquals("Check fare on SBB", none.fallback)
        assertEquals("Enter the price you paid, if known.", none.detail)
        assertEquals("Trip fares", tripFareSummary(null, null, hasHalfFare = false, hasTicket = false).fallback)
    }

    // ---- confirming ----

    @Test
    fun quickConfirmWaitsForTheQuoteOnlyForUntouchedEmptyFieldsOfAnUnsavedTrip() {
        val saved = SavedPricingTrip(id = "x", from = "Bern", to = "Zürich HB", date = "2026-12-16")
        assertTrue(needsQuoteBeforeConfirm(null, null, input(""), input("")))
        assertFalse(needsQuoteBeforeConfirm(null, QuotedFare(null), input(""), input("")))
        assertFalse(needsQuoteBeforeConfirm(saved, null, input(""), input("")))
        assertFalse(needsQuoteBeforeConfirm(null, null, input("", edited = true), input("12", edited = true)))
        assertTrue(needsQuoteBeforeConfirm(null, null, input("56", edited = true), input("")))
    }

    @Test
    fun confirmedFaresKeepWhatTheRiderTypedAndFillUntouchedFieldsFromTheQuote() {
        // nothing typed: the quote's two fares
        assertEquals(TicketFare(56.0, 28.0), confirmedFares(null, quote, input(""), input("")))
        // a typed full fare is kept; the untouched half fare comes from the quote
        assertEquals(TicketFare(60.0, 28.0), confirmedFares(null, quote, input("60", edited = true), input("")))
        // a field the rider cleared stays empty
        assertEquals(TicketFare(null, 28.0), confirmedFares(null, quote, input("", edited = true), input("")))
        // a saved trip: exactly what the fields hold, no quote filling
        val saved = SavedPricingTrip(id = "x", from = "Bern", to = "Zürich HB", date = "2026-12-16", fare = 50.0)
        assertEquals(TicketFare(50.0, null), confirmedFares(saved, quote, input("50.00"), input("")))
        // a comma works as the decimal point
        assertEquals(TicketFare(12.4, 28.0), confirmedFares(null, quote, input("12,40", edited = true), input("")))
    }

    @Test
    fun invalidVisibleFareIsRefused() {
        assertFalse(invalidFareText(""))
        assertFalse(invalidFareText("12.40"))
        assertFalse(invalidFareText("0"))
        assertTrue(invalidFareText("-1"))
        assertTrue(invalidFareText("abc"))
        assertTrue(invalidFareText("12.345"))
    }

    @Test
    fun nothingIsSavedWhileTripHistoryIsOff() {
        val backing = InMemoryFareStore()
        val store = FareHistoryStore(backing)
        assertEquals(
            ConfirmOutcome.UNAVAILABLE,
            confirmJourneyFare(store, extracted(), historyEnabled = false, fares = quote),
        )
        assertTrue(store.list().isEmpty())
        assertNull(backing.snapshot()[TRIPS_STORAGE_KEY])
    }

    @Test
    fun confirmSavesOnceThenReportsDuplicateAndUpdatesWithTheSameId() {
        val store = FareHistoryStore(InMemoryFareStore())
        val trip = extracted()
        assertEquals(ConfirmOutcome.SAVED, confirmJourneyFare(store, trip, true, quote))
        val saved = store.findConfirmed(trip.id)!!
        assertEquals(trip.id, saved.id)
        assertEquals(56.0, saved.fare!!, 0.0)
        assertEquals("Trip saved to your trip history", confirmMessage(ConfirmOutcome.SAVED))

        assertEquals(ConfirmOutcome.DUPLICATE, confirmJourneyFare(store, trip, true, quote))
        assertEquals(ConfirmOutcome.UPDATED, confirmJourneyFare(store, trip, true, TicketFare(60.0, 28.0)))
        assertEquals(60.0, store.findConfirmed(trip.id)!!.fare!!, 0.0)
        assertEquals(1, store.list().size)
        // the fields after saving show the saved fares
        assertEquals("60.00", shownFieldText(store.findConfirmed(trip.id), quote, FareField.FULL))
        assertEquals("56.00", shownFieldText(null, quote, FareField.FULL))
    }

    @Test
    fun sameFaresOnAWebRecordReportDuplicateAndKeepItsIdAndFares() {
        val backing = InMemoryFareStore()
        val trip = extracted()
        // a record as the web app saved it: no sections, the same id
        val web =
            JSONObject()
                .put("id", trip.id)
                .put("from", trip.from)
                .put("to", trip.to)
                .put("date", trip.date)
                .put("departure", trip.departureIso)
                .put("fare", 56.0)
                .put("halfFare", 28.0)
        backing.putString(TRIPS_STORAGE_KEY, JSONArray().put(web).toString())
        val store = FareHistoryStore(backing)

        assertEquals(ConfirmOutcome.DUPLICATE, confirmJourneyFare(store, trip, true, quote))
        val kept = store.list().single()
        assertEquals(trip.id, kept.id)
        assertEquals(56.0, kept.fare!!, 0.0)
        assertEquals(28.0, kept.halfFare!!, 0.0)
        assertEquals(trip.sections, kept.sections)
    }

    // ---- the lookups ----

    private val sections = listOf(FareSectionSpec("8507000", "8503000", dep.toLong(), arr.toLong(), "IC"))

    @Test
    fun aQuoteIsAskedForOnceAndKeptAlsoWhenThereIsNoPrice() = runBlocking {
        var calls = 0
        val cache = FareQuoteCache {
            calls++
            null
        }
        assertNull(cache.cached(sections))
        assertNull(cache.quote(sections))
        assertNull(cache.quote(sections))
        assertEquals(1, calls)
        assertEquals(QuotedFare(null), cache.cached(sections))
        assertNull(cache.quote(emptyList()))
        assertEquals(1, calls)
    }

    @Test
    fun concurrentShowingsShareOneRequest() = runBlocking {
        var calls = 0
        val gate = CompletableDeferred<Unit>()
        val cache = FareQuoteCache {
            calls++
            gate.await()
            quote
        }
        val first = async { cache.quote(sections) }
        val second = async { cache.quote(sections) }
        yield()
        gate.complete(Unit)
        assertEquals(quote, first.await())
        assertEquals(quote, second.await())
        assertEquals(1, calls)
    }

    @Test
    fun aCancelledLookupIsNotKeptAndAWaiterAsksAgain() = runBlocking {
        var calls = 0
        val cache = FareQuoteCache {
            calls++
            if (calls == 1) awaitCancellation() else quote
        }
        val owner = launch { cache.quote(sections) }
        yield()
        val waiter = async { cache.quote(sections) }
        yield()
        owner.cancelAndJoin()
        assertEquals(quote, waiter.await())
        assertEquals(2, calls)
        assertEquals(QuotedFare(quote), cache.cached(sections))
    }

    @Test
    fun aSlowLookupStopsAfterTheTimeout() = runBlocking {
        val cache = FareQuoteCache(timeoutMillis = 50) { awaitCancellation() }
        assertNull(cache.quote(sections))
        assertEquals(QuotedFare(null), cache.cached(sections))
    }

    @Test
    fun theCacheForgetsTheOldestBeyondItsCapacity() = runBlocking {
        val cache = FareQuoteCache(capacity = 1) { quote }
        val other = listOf(sections.single().copy(category = "IR"))
        cache.quote(sections)
        cache.quote(other)
        assertNull(cache.cached(sections))
        assertNotNull(cache.cached(other))
    }
}
