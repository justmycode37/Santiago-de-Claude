package app.omniroute.santiago.tracking

import kante.v1.Leg
import kante.v1.RideLeg
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RideChangesTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    private val now = TestTrips.T * 1000
    private val watcher = RideChanges()
    private val ride = TestTrips.ride()

    private fun RideLeg.move(platform: String) =
        toBuilder().setFrom(from.toBuilder().setQuay(from.quay.toBuilder().setLabel(platform))).build()

    private fun see(
        first: RideLeg = ride,
        second: RideLeg? = null,
        at: Long = now,
        hidden: Boolean = true,
        from: Int = 0,
        riding: List<Int> = emptyList(),
    ): RideNews? {
        val j = TestTrips.journey(first).toBuilder()
        if (second != null) {
            if (second.stayOnBoard) j.removeLegs(2)
            j.addLegs(Leg.newBuilder().setRide(second))
        }
        return watcher.observe(TestTrips.model(j.build()), from, at, hidden, riding) { it }
    }

    @Test
    fun visibleChangesAreAlreadyKnownAndGoingBackToTheAppClearsAlerts() {
        assertNull(see(hidden = false))
        assertNull(see(ride.move("12"), hidden = false))
        assertNull(see(ride.move("12")))
        val moved = see(ride.move("13"))!!
        assertEquals("Platform changed", moved.title)
        assertTrue(moved.text.contains("Stand 13 (was 12)"))
        assertTrue(moved.text.contains("Alpha"))
        assertEquals(moved, see(ride.move("13")))
        assertNull(see(ride.move("13"), hidden = false))
        assertNull(see(ride.move("13")))
    }

    @Test
    fun blankLabelAndDelayDoNotInventAnotherPlatformChange() {
        assertNull(see())
        assertNull(see(ride.move("")))
        assertNull(see(TestTrips.ride(depOffset = 70)))
        val first = see(ride.move("C"))!!
        assertEquals(first, see(ride.move("")))
        val delayed = see(TestTrips.ride(depOffset = 90).move("C"))!!
        assertEquals(first.revision, delayed.revision)
        assertTrue(delayed.text.contains(FollowText.clock(now + 390_000)))
        assertNull(see(ride.move("C"), at = now + 421_000))
    }

    @Test
    fun cancellationAndPlatformChangeStayTogetherUntilCorrected() {
        val second = TestTrips.ride(depOffset = 1000).toBuilder().setTripId("second").build()
        val cancelled = ride.toBuilder().setCancelled(true).build()
        assertNull(see(ride, second))
        val grouped = see(cancelled, second.move("D"))!!
        assertEquals("A ride is cancelled", grouped.title)
        assertEquals(2, grouped.text.lines().size)
        assertTrue(grouped.text.lines().first().contains("cancelled"))
        assertTrue(grouped.text.lines().last().contains("Stand D"))
        val withdrawn = see(ride, second.move("D"))!!
        assertEquals("Platform changed", withdrawn.title)
        assertFalse(withdrawn.text.contains("cancelled"))
        assertEquals(grouped.revision, withdrawn.revision)
        assertNull(see())
    }

    @Test
    fun skippedEndpointsAndThroughServiceCancellationAreTrackedAsOneRide() {
        val through = TestTrips.ride(depOffset = 800).toBuilder().setTripId("next").setStayOnBoard(true).build()
        assertNull(see(ride, through))
        assertNull(see(ride, through.move("through")))
        val cancelled = through.toBuilder().setCancelled(true).build()
        assertEquals("A ride is cancelled", see(ride, cancelled)?.title)
        val skipped = through.toBuilder().setTo(through.to.toBuilder().setSkipped(true)).build()
        assertEquals("This stop or journey is no longer available.", see(ride, skipped)?.title)
        assertNull(see(ride, through))
    }

    @Test
    fun onBoardOnlyTheStopWhereTheyGetOffMatters() {
        assertNull(see())
        val at = now + 500_000 // (long since it left)
        val board = ride.toBuilder().setFrom(ride.from.toBuilder().setSkipped(true)).build()
        assertNull(see(board, at = at, riding = listOf(1)))
        val alight = board.toBuilder().setTo(ride.to.toBuilder().setSkipped(true)).build()
        val told = see(alight, at = at, riding = listOf(1))!!
        assertEquals("This stop or journey is no longer available.", told.title)
        assertEquals("until they are there", now + 900_000, told.untilMs)
        assertNull("taken back", see(board, at = at, riding = listOf(1)))
    }

    @Test
    fun neverNotifiesAboutRidesBehindYouOrDifferentDepartures() {
        assertNull(see())
        assertNull(see(ride.move("12"), from = 2))
        assertNull(see(ride.move("13").toBuilder().setServiceDate("20270116").build()))
        assertNull(see(ride.move("14"), at = now + 420_000))
    }
}
