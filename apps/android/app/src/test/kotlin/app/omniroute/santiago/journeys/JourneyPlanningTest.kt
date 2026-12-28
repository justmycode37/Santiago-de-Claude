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
    fun retainsCancellationsButSkipsMissedConnectionsWhenAlternativesExist() {
        val answer = preparePlan(offer(cancelled, missed, direct), request, false)
        assertEquals(listOf(direct, cancelled), answer.journeysList)
        assertEquals(direct, preferredJourney(answer))
        assertEquals(missed, preferredJourney(offer(cancelled, missed)))
        assertEquals(longWalk, preferredJourney(offer(cancelled, direct = longWalk)))
        assertEquals(cancelled, preferredJourney(offer(cancelled)))
        assertNull(preferredJourney(offer()))
    }

    @Test
    fun threeMinutesPerChangeInEitherDirection() {
        val change = trip("change", ride("A", 180, 300), ride("B", 450, 730))
        assertEquals(direct, preferredJourney(offer(change, direct)))
        assertEquals(direct, preferredJourney(offer(change, direct), arriveBy = true))
        val early = trip("early", ride("A", 180, 300), ride("B", 450, 700))
        val late = trip("late", ride("A", 210, 300), ride("B", 450, 740))
        assertEquals(early, preferredJourney(offer(early, direct)))
        assertEquals(late, preferredJourney(offer(late, direct), arriveBy = true))
    }

    @Test
    fun walkingMustBeAsFastAndWithinTheLimitUnlessEveryRideAlsoExceedsIt() {
        val preferred = offer(direct, direct = shortWalk)
        assertEquals(shortWalk, preferredJourney(preferred))
        assertEquals(direct, preferredJourney(preferred, maxWalkMin = 10f))
        val longAccess = trip("long", ride("A", 20, 900), alert = AlertKind.ALERT_KIND_LONG_WALK)
        assertEquals(shortWalk, preferredJourney(offer(longAccess, direct = shortWalk), maxWalkMin = 10f))
        assertEquals(direct, preferredJourney(offer(direct, direct = longWalk), maxWalkMin = 50f))
    }

    @Test
    fun arriveByRepositionsTheWholeDirectWalkIncludingItsLeg() {
        val time = T + 5000
        val query = request.toBuilder().setArriveBy(true).setTime(time).build()
        val result = preparePlan(offer(direct, direct = shortWalk), query, false)
        val shifted = result.walkOnly
        assertEquals(time - 840, shifted.dep)
        assertEquals(time, shifted.arr)
        assertEquals(shifted.dep, shifted.getLegs(0).walk.dep)
        assertEquals(shifted.arr, shifted.getLegs(0).walk.arr)
        assertEquals(shifted, preferredJourney(result, arriveBy = true))
        assertEquals(T, shortWalk.dep)
    }

    @Test
    fun capsTheSupplementaryRequestAndRespectsStricterPreferences() {
        assertEquals(8f, closerRequest(request).options.maxWalkMin, 0f)
        val original =
            request
                .toBuilder()
                .setOptions(
                    PlanOptions.newBuilder()
                        .setWalkSpeed(1.2f)
                        .setMaxWalkMin(4f)
                        .setWheelchair(true)
                        .setTransferMarginS(90),
                )
                .build()
        val extra = closerRequest(original)
        assertEquals(4f, extra.options.maxWalkMin, 0f)
        assertEquals(210, extra.options.transferMarginS)
        assertTrue(extra.options.wheelchair)
        assertEquals(1.2f, extra.options.walkSpeed, 0f)
        assertEquals(90, original.options.transferMarginS)
    }

    @Test
    fun deduplicatesServiceDaysAndStopsWithoutDroppingADifferentTrip() {
        val stale = trip("other-id", ride("A", 20, 900))
        val tomorrow = trip("tomorrow", ride("A", 86420, 87300) { setServiceDate("20270116") })
        val differentStops = trip("stops", ride("A", 20, 900) { setFrom(testCall("Next", 2, dep = 20)) })
        val merged = preparePlan(offer(direct), request, true, offer(stale, tomorrow, differentStops))
        assertEquals(listOf(direct, differentStops, tomorrow), merged.journeysList)
        assertTrue(stale.sameAs(direct))
        assertFalse(tomorrow.sameAs(direct))
        assertFalse(differentStops.sameAs(direct))
    }

    @Test
    fun keepsCancelledLongWalkingAndPreferredRoutesDistinctWhenPruning() {
        val slower = trip("slow", ride("S", 0, 1000))
        val long = trip("long", ride("L", 60, 840), alert = AlertKind.ALERT_KIND_LONG_WALK)
        val result = preparePlan(offer(slower, direct, long, cancelled), request, false)
        assertEquals(listOf(direct, long, cancelled), result.journeysList)
        assertEquals(long, preferredJourney(result))
    }

    @Test
    fun retainsARequestedSharedRideEvenWhenAnotherIsFaster() {
        val slower = trip("shared", ride("S", 0, 1000))
        val result = preparePlan(offer(slower, direct), request, false, keep = { it.id == "shared" })
        assertEquals(listOf(slower, direct), result.journeysList)
        assertEquals(direct, preferredJourney(result))
    }

    @Test
    fun pagesPreserveTheSelectionDirectWalkAndOppositeCursor() {
        val current = offer(direct, direct = shortWalk).toBuilder().setEarlier("e").setLater("l").build()
        val earlier = trip("earlier", ride("E", -1000, -100))
        val replacement = trip("revised", ride("A", 20, 870))
        val faster = trip("faster", ride("F", 60, 830))
        val page = offer(earlier, faster, replacement).toBuilder().setEarlier("ee").setLater("x").build()
        val combined = mergeJourneyPage(current, page, earlier = true, selected = direct)
        assertEquals(listOf(earlier, replacement, faster), combined.journeysList)
        assertEquals("ee", combined.earlier)
        assertEquals("l", combined.later)
        assertEquals(shortWalk, combined.walkOnly)
        val final = mergeJourneyPage(combined, offer(), earlier = false, selected = replacement)
        assertFalse(final.hasLater())
        assertEquals("ee", final.earlier)
    }

    private fun choice(best: String?, vararg ids: String): Choice =
        Choice.newBuilder()
            .addAllOffers(ids.map { Offer.newBuilder().setId(it).build() })
            .apply { if (best != null) setBest(best) }
            .build()

    private fun PlanResponse.choosing(best: String?, vararg ids: String) =
        toBuilder().setChoice(choice(best, *ids)).build()

    @Test
    fun theEnginesChoiceIsShownFirstWhateverThisAppWouldChoose() {
        val slower = trip("slow", ride("S", 0, 1000))
        val answer = offer(slower, direct, direct = longWalk)
        assertEquals(direct, preferredJourney(answer))
        assertEquals(slower, preferredJourney(answer.choosing("slow", "slow", "direct")))
        assertEquals(longWalk, preferredJourney(answer.choosing("longWalk", "slow", "direct")))
        // A change this phone's own station times found to be missed is not offered first.
        assertEquals(direct, preferredJourney(offer(missed, direct).choosing("missed", "missed", "direct")))
        assertEquals(missed, preferredJourney(offer(missed).choosing("missed", "missed")))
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
        // A further page: of the list the engine chose, with its choice so far; of another list, and on board, nothing.
        val page = request.toBuilder().setPage("l:1").build()
        assertEquals(choice("a", "a"), choosing(page, false, shown = choice("a", "a")).choose.shown)
        assertEquals(page, choosing(page, true))
        val onboard = request.toBuilder().setOnboard(OnboardRef.newBuilder().setTripId("A")).build()
        assertEquals(onboard, choosing(onboard, true))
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
        // An older engine answered: chosen here again, and its choice is not sent on.
        assertFalse(mergeJourneyPage(current, offer(now), earlier = false).hasChoice())
    }
}
