package app.omniroute.santiago.accessibility

import app.omniroute.santiago.accessibility.LiveFixtures.NOW
import app.omniroute.santiago.accessibility.LiveFixtures.bus
import app.omniroute.santiago.accessibility.LiveFixtures.call
import app.omniroute.santiago.accessibility.LiveFixtures.journey
import app.omniroute.santiago.accessibility.LiveFixtures.ride
import app.omniroute.santiago.accessibility.LiveFixtures.train
import app.omniroute.santiago.accessibility.LiveFixtures.tram
import app.omniroute.santiago.tracking.FollowText
import kante.v1.QuayNoun
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The rules of src/app/live-say.ts: what is worth saying, and only once. */
class LiveRideTrackerTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    private var now = NOW
    private val tracker = LiveRideTracker { now }
    private val busRef = RideRef(RideKind.BUS, "10")
    private val depMs = NOW + 600_000L

    private fun one(from: kante.v1.StopCall, cancelled: Boolean = false, id: String = "j1") =
        journey(ride(from = from, cancelled = cancelled), id = id)

    private fun say(changes: List<LiveChange>) = LiveAnnouncementText.say(changes) { it }

    @Test
    fun theFirstJourneyOnlyBecomesTheStateChangesAreMeasuredFrom() {
        // already late and on another platform than planned when first seen: nothing to say of it
        assertTrue(tracker.update(one(call(1, 600, lateS = 300, label = "9"))).isEmpty())
        assertTrue(tracker.update(one(call(1, 600, lateS = 300, label = "9"))).isEmpty())
    }

    @Test
    fun twoMinutesLaterIsSaidOnceAndOneMinuteIsNot() {
        tracker.update(one(call(1, 600)))
        assertTrue(tracker.update(one(call(1, 600, lateS = 60))).isEmpty())
        val news = tracker.update(one(call(1, 600, lateS = 120)))
        assertEquals(listOf(LiveChange.Timing(busRef, 2, depMs + 120_000)), news)
        assertEquals("Bus 10 is 2 min late, leaves at ${FollowText.clock(depMs + 120_000)}.", say(news))
        // the same again: said already
        assertTrue(tracker.update(one(call(1, 600, lateS = 120))).isEmpty())
        // moved by 1 min from what was said: not enough; by 2: said again
        assertTrue(tracker.update(one(call(1, 600, lateS = 180))).isEmpty())
        assertEquals(1, tracker.update(one(call(1, 600, lateS = 240))).size)
    }

    @Test
    fun earlierAndOnTimeAgainAreSaidTheWayTheWebSaysThem() {
        tracker.update(one(call(1, 600, lateS = 240)))
        val early = tracker.update(one(call(1, 600, lateS = -60)))
        assertEquals("Bus 10 leaves 1 min early, at ${FollowText.clock(depMs - 60_000)}.", say(early))
        // A one-minute shift stays below the web's threshold. The next
        // two-minute change establishes a new baseline before the recovery.
        assertTrue(tracker.update(one(call(1, 600))).isEmpty())
        assertEquals(1, tracker.update(one(call(1, 600, lateS = 120))).size)
        val onTime = tracker.update(one(call(1, 600)))
        assertEquals("Bus 10 is on time again, leaves at ${FollowText.clock(depMs)}.", say(onTime))
    }

    @Test
    fun thirtySecondsEarlyOnlyCountsWhenTheDisplayedMinuteChanges() {
        assertEquals(-1, lateMinutes(call(1, 600, lateS = -30)))
        assertEquals(0, lateMinutes(call(1, 630, lateS = -30)))
        assertEquals(0, lateMinutes(call(1, 600, lateS = 600, live = false))) // no live feed behind it: no forecast
    }

    @Test
    fun aPlatformChangeIsSaidWithItsSectorsAndNamedByWhatTheStopHas() {
        tracker.update(one(call(1, 600, label = "7")))
        assertTrue(tracker.update(one(call(1, 600, label = "Track 7", sectors = "BC"))).isEmpty())
        val news = tracker.update(one(call(1, 600, label = "9", sectors = "AB")))
        assertEquals(listOf(LiveChange.PlatformChanged(busRef, PlatformNoun.STAND, "9AB")), news)
        assertEquals("Bus 10 now leaves from stand 9AB.", say(news))
    }

    @Test
    fun aTrainIsNamedByItsLabelAloneAndItsTrackIsAPlatform() {
        fun s44(label: String) =
            journey(
                ride("t2", train, call(1, 600, label = label, noun = QuayNoun.QUAY_NOUN_TRACK)),
                id = "j2",
            )
        assertTrue(tracker.update(s44("3")).isEmpty())
        val moved = tracker.update(s44("4"))
        assertEquals("S44 now leaves from platform 4.", say(moved))
        assertEquals(RideRef(RideKind.TRAIN, "S44"), moved.single().ride)
    }

    @Test
    fun aPierIsAPierWhateverTheVehicle() {
        fun ferry(label: String) = journey(ride("t3", LiveFixtures.boat, call(1, 600, label = label)), id = "j3")
        tracker.update(ferry("1"))
        assertEquals("Boat BAT 3 now leaves from pier 2.", say(tracker.update(ferry("2"))))
    }

    @Test
    fun aStopWithoutAPlatformKeepsTheOneSaid() {
        tracker.update(one(call(1, 600, label = "7")))
        assertTrue(tracker.update(one(call(1, 600, label = ""))).isEmpty()) // no longer named: no change
        assertTrue(tracker.update(one(call(1, 600, label = "7"))).isEmpty()) // and named the same again: none either
        assertEquals(1, tracker.update(one(call(1, 600, label = "8"))).size)
    }

    @Test
    fun aSkippedStopIsAnnouncedOnceEvenAfterBoardingForTheDestination() {
        val trip = ride()
        tracker.update(journey(trip))
        val fromSkipped = trip.toBuilder().setFrom(trip.from.toBuilder().setSkipped(true)).build()
        assertEquals("Bus 10 no longer stops at Bern.", say(tracker.update(journey(fromSkipped))))
        assertTrue(tracker.update(journey(fromSkipped)).isEmpty())
        now = depMs + 120_000
        val toSkipped = trip.toBuilder().setTo(trip.to.toBuilder().setSkipped(true)).build()
        assertEquals("Bus 10 no longer stops at Zürich.", say(tracker.update(journey(toSkipped))))
        assertTrue(tracker.update(journey(toSkipped)).isEmpty())
    }

    @Test
    fun aRideCancelledIsSaidOnceAndNothingElseOfIt() {
        tracker.update(one(call(1, 600)))
        val news = tracker.update(one(call(1, 600, lateS = 600, label = "9"), cancelled = true))
        assertEquals(listOf<LiveChange>(LiveChange.Cancelled(busRef)), news)
        assertEquals("Bus 10 is cancelled.", say(news))
        assertTrue(tracker.update(one(call(1, 600, lateS = 900, label = "5"), cancelled = true)).isEmpty())
    }

    @Test
    fun aRideThatRunsAgainIsComparedWithWhatWasSaidBefore() {
        tracker.update(one(call(1, 600)))
        tracker.update(one(call(1, 600), cancelled = true))
        val back = tracker.update(one(call(1, 600, lateS = 180)))
        assertEquals(1, back.size)
        assertTrue(back.single() is LiveChange.Timing)
    }

    @Test
    fun aRideBoardedOrGoneIsNeverSaid() {
        tracker.update(one(call(1, 600)))
        now = NOW + 600_000L + 61_000L // a minute and a second after it left
        assertTrue(tracker.update(one(call(1, 600), cancelled = true)).isEmpty())
        // ... and that state is now the one measured from
        assertTrue(tracker.update(one(call(1, 600), cancelled = true)).isEmpty())
        assertTrue(tracker.update(one(call(1, 600))).isEmpty()) // running again: also nothing to say of a ride gone
    }

    @Test
    fun aRideThatJustLeftIsStillSaidWithinTheMinuteOfGrace() {
        tracker.update(one(call(1, 600)))
        now = NOW + 600_000L + 59_000L
        assertEquals(1, tracker.update(one(call(1, 600, lateS = 120))).size)
    }

    @Test
    fun everyRideOfOneJourneyIsToldInItsOrder() {
        val a = ride("a", tram, call(1, 600))
        val b = ride("b", train, call(1, 1200, label = "3"))
        tracker.update(journey(a, b))
        val news =
            tracker.update(
                journey(
                    ride("a", tram, call(1, 600, lateS = 180)),
                    ride("b", train, call(1, 1200, label = "5", lateS = 120)),
                ),
            )
        assertEquals(
            "Tram 7 is 3 min late, leaves at ${FollowText.clock(depMs + 180_000)}. " +
                "S44 now leaves from platform 5. S44 is 2 min late, leaves at ${FollowText.clock(NOW + 1_200_000 + 120_000)}.",
            say(news),
        )
    }

    @Test
    fun aThroughTrainIsOneRide() {
        val first = ride("a", train, call(1, 600))
        val onward = ride("b", train, call(5, 1500), stayOnBoard = true)
        tracker.update(journey(first, onward))
        val news = tracker.update(journey(ride("a", train, call(1, 600, lateS = 180)), onward))
        assertEquals(1, news.size)
    }

    @Test
    fun anotherJourneyOrNoneStartsOver() {
        tracker.update(one(call(1, 600), id = "a"))
        // a different journey (other id and other trip): its delay is how it starts, not news
        assertTrue(tracker.update(journey(ride("other", bus, call(1, 600, lateS = 300)), id = "b")).isEmpty())
        assertTrue(tracker.update(null).isEmpty())
        assertTrue(tracker.update(journey(ride("other", bus, call(1, 600, lateS = 600)), id = "b")).isEmpty())
    }

    @Test
    fun theSameJourneyRefreshedUnderANewObjectStaysTheSame() {
        tracker.update(one(call(1, 600), id = "a"))
        assertEquals(1, tracker.update(one(call(1, 600, lateS = 120), id = "a")).size)
    }

    @Test
    fun rebaseSaysNothingOfWhatHappenedWhileOutOfSight() {
        tracker.update(one(call(1, 600)))
        tracker.rebase()
        assertTrue(tracker.update(one(call(1, 600, lateS = 300, label = "9"))).isEmpty())
        assertEquals(1, tracker.update(one(call(1, 600, lateS = 600, label = "9"))).size)
    }

    @Test
    fun aBoatIsNamedAsOneAndAnUnknownModeByItsCategory() {
        assertEquals(RideKind.BOAT, rideKindOf(LiveFixtures.boat))
        val unknown = kante.v1.Line.newBuilder().setCategory("IC").setName("IC 5").build()
        assertEquals(RideKind.TRAIN, rideKindOf(unknown))
        assertEquals(RideKind.BUS, rideKindOf(kante.v1.Line.newBuilder().setCategory("X").build()))
    }
}
