package app.omniroute.santiago.journeys

import kante.v1.AlertKind
import kante.v1.Choice
import kante.v1.Offer
import kante.v1.OnboardRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.SharedJourney
import kante.v1.WalkKind
import org.junit.Assert.*
import org.junit.Test

class JourneyPlanningTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private val request = PlanRequest.getDefaultInstance()
    private val direct = trip("direct", ride("A", 20, 900))
    private val cancelled = trip("cancelled", ride("B", 100, 500) { setCancelled(true) })
    private val missed =
        trip(
            "missed",
            ride("C", 10, 400),
            walk(400, 180),
            ride("D", 480, 520),
            alert = AlertKind.ALERT_KIND_MISSED_CONNECTION,
        )
    private val shortWalk = trip("shortWalk", walk(0, 840, WalkKind.WALK_KIND_DIRECT))
    private val longWalk = trip("longWalk", walk(0, 1800, WalkKind.WALK_KIND_DIRECT))

    @Test
    fun rejectsInvertedLiveTimesButAllowsSkippedStopsAndMissedChanges() {
        val backward =
            ride("A", 0, 600) {
                addIntermediate(testCall("One", 2, dep = 240))
                addIntermediate(testCall("Two", 3, arr = 120))
            }
        assertFalse(trip("X", backward).runsForward())
        val skip =
            backward
                .toBuilder()
                .setRide(
                    backward.ride
                        .toBuilder()
                        .setIntermediate(1, backward.ride.getIntermediate(1).toBuilder().setSkipped(true)),
                )
                .build()
        assertTrue(trip("S", skip).runsForward())
        assertFalse(trip("bad walk", walk(0, 60, WalkKind.WALK_KIND_ACCESS), ride("A", 40, 600)).runsForward())
        assertFalse(trip("bad egress", ride("A", 0, 600), walk(590, 80, WalkKind.WALK_KIND_EGRESS)).runsForward())
        assertTrue(missed.runsForward())
    }

    @Test
    fun theSameRidesAreOneJourneyOnTheSameDayAndBetweenTheSameStopsAlone() {
        val stale = trip("other-id", ride("A", 20, 900))
        val tomorrow = trip("tomorrow", ride("A", 86420, 87300) { setServiceDate("20270116") })
        val differentStops = trip("stops", ride("A", 20, 900) { setFrom(testCall("Next", 2, dep = 20)) })
        assertTrue(stale.sameAs(direct))
        assertFalse(tomorrow.sameAs(direct))
        assertFalse(differentStops.sameAs(direct))
    }

    private fun choice(best: String?, vararg ids: String): Choice =
        Choice.newBuilder()
            .addAllOffers(ids.map { Offer.newBuilder().setId(it).build() })
            .apply { if (best != null) setBest(best) }
            .build()

    private fun PlanResponse.choosing(best: String?, vararg ids: String) =
        toBuilder().setChoice(choice(best, *ids)).build()

    @Test
    fun theEnginesChoiceIsShownFirst() {
        val slower = trip("slow", ride("S", 0, 1000))
        val answer = offer(slower, direct, direct = longWalk)
        assertEquals(slower, preferredJourney(answer.choosing("slow", "slow", "direct")))
        assertEquals(longWalk, preferredJourney(answer.choosing("longWalk", "slow", "direct")))
        assertEquals(cancelled, preferredJourney(offer(cancelled).choosing("cancelled", "cancelled")))
        assertNull(preferredJourney(offer().choosing(null)))
    }

    @Test
    fun aChangeMissedByThisPhonesOwnStationTimesIsNotOfferedFirst() {
        val change = trip("change", ride("A", 180, 300), ride("B", 450, 730))
        val all = offer(missed, cancelled, change, direct)
        assertEquals(direct, preferredJourney(all.choosing("missed", "missed", "cancelled", "change", "direct")))
        // (a change less is worth three minutes)
        val sooner = trip("sooner", ride("A", 180, 300), ride("B", 450, 700))
        assertEquals(sooner, preferredJourney(offer(missed, sooner, direct).choosing("missed", "missed")))
        assertEquals(direct, preferredJourney(all.choosing("missed", "missed"), arriveBy = true))
        assertEquals(missed, preferredJourney(offer(missed, cancelled).choosing("missed", "missed")))
    }

    @Test
    fun asksTheEngineToChoose() {
        val sent = PlanOptions.newBuilder().setMaxWalkMin(4f).build()
        val share =
            SharedJourney.newBuilder().setRides("A|20270115|1|4").setCore("B|20270115|1|4").setOptions(sent).build()
        val asked = choosing(request, true, share).choose
        assertTrue(asked.lessOutside)
        assertFalse(asked.asSent)
        assertEquals(share.rides to share.core, asked.wanted.rides to asked.wanted.core)
        assertTrue(choosing(request.toBuilder().setOptions(sent).build(), true, share).choose.asSent)
        // A further page: with the choice so far
        val page = request.toBuilder().setPage("l:1").build()
        assertEquals(choice("a", "a"), choosing(page, false, shown = choice("a", "a")).choose.shown)
        val onboard = request.toBuilder().setOnboard(OnboardRef.newBuilder().setTripId("A")).build()
        assertTrue("on board too", choosing(onboard, true).hasChoose())
    }

    @Test
    fun aFurtherPageIsListedAsTheEngineChose() {
        val late = trip("late", ride("L", 900, 2000))
        val now = trip("now", ride("A", 20, 960))
        val current = offer(direct, late, direct = shortWalk).choosing("direct", "direct", "late")
        val page = offer(now).choosing("now", "now", "late").toBuilder().setLater("ll").build()
        val merged = mergeJourneyPage(current, page, earlier = false, selected = direct)
        assertEquals(listOf(now, late), merged.journeysList)
        assertEquals(now, preferredJourney(merged))
        assertEquals("ll", merged.later)
        assertEquals(shortWalk, merged.walkOnly)
        // The one on the map stays in the list, also when the engine leaves it out.
        val beaten = mergeJourneyPage(current, offer().choosing("late", "late"), earlier = false, selected = direct)
        assertEquals(listOf(direct, late), beaten.journeysList)
        val first =
            mergeJourneyPage(
                current.toBuilder().setEarlier("e").build(),
                offer().choosing("direct", "direct", "late").toBuilder().setLater("ll").build(),
                earlier = false,
            )
        assertEquals("e" to "ll", first.earlier to first.later)
    }
}
