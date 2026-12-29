package app.omniroute.santiago.tracking

import kante.v1.Leg
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowAlarmTest {
    private val start = TestTrips.T * 1000L
    private val model = TestTrips.model()
    private val alert = TimetableAlerts.stopAlerts(model, 0, false, start).single()
    private val initial = StopAlarmBook().reconcile("one", listOf(alert), true)
    private val booking = initial.pending.getValue(alert.id)

    @Test
    fun processRestartRetainsExpiryAndTranslatedWords() {
        val original = StopBooking(alert.copy(title = "Gleis 4 | Zürich · Genf", body = "雪 · ñ | 🚊"))
        assertEquals(original, StopBooking.decode(original.encode()))
        assertNull(StopBooking.decode(""))
        assertNull(StopBooking.decode("invalid|101|1|2|%%%%|oops"))
        assertNull(StopBooking.decode("bad|101|2|1||"))
        val restored = initial.copy(pending = mapOf(alert.id to StopBooking.decode(booking.encode())!!))
        assertEquals(alert, restored.due(booking.token, alert.atMs))
    }

    @Test
    fun alarmCannotFireEarlyAtArrivalOrAfterIt() {
        assertNull(initial.due(booking.token, alert.atMs - 1))
        assertEquals(alert, initial.due(booking.token, alert.atMs))
        assertEquals(alert, initial.due(booking.token, alert.untilMs - 1))
        assertNull(initial.due(booking.token, alert.untilMs))
        assertNull(initial.due(booking.token, alert.untilMs + 600_000L))
        assertNull(initial.due("unknown", alert.atMs))
    }

    @Test
    fun unchangedLiveUpdateKeepsThePendingIntentEvenDuringDeliveryWindow() {
        val now = alert.atMs + 10_000L
        val valid = TimetableAlerts.remaining(model, 1, false, now) { it }
        assertEquals(listOf(alert), valid)
        val next = initial.reconcile("one", valid, true)
        assertSame(booking, next.pending.getValue(alert.id))
        assertEquals(alert, next.due(booking.token, now))
        assertTrue(TimetableAlerts.remaining(model, 1, false, alert.untilMs) { it }.isEmpty())
    }

    @Test
    fun replacedAlarmCannotFireEvenIfTimesRevert() {
        val delayed = alert.copy(atMs = alert.atMs + 90_000, untilMs = alert.untilMs + 90_000)
        val changed = initial.reconcile("one", listOf(delayed), true)
        assertNull(changed.due(booking.token, alert.atMs))
        val again = changed.reconcile("one", listOf(alert), true)
        assertNotEquals(booking.token, again.pending.getValue(alert.id).token)
        assertNull(again.due(booking.token, alert.atMs))
        val translated = initial.reconcile("one", listOf(alert.copy(title = "Prochain arrêt")), true)
        assertNull(translated.due(booking.token, alert.atMs))
    }

    @Test
    fun foregroundServiceSettingsAndCancellationInvalidatePendingBroadcast() {
        val service = initial.reconcile("one", listOf(alert), false)
        val stopped = initial.reconcile("", emptyList(), false)
        val cancelled = initial.reconcile("one", emptyList(), true)
        for (book in listOf(service, stopped, cancelled)) {
            assertTrue(book.pending.isEmpty())
            assertNull(book.due(booking.token, alert.atMs))
        }
        val resumed = service.reconcile("one", listOf(alert), true)
        assertNotEquals(booking.token, resumed.pending.getValue(alert.id).token)
    }

    @Test
    fun liveAndTimedAlertsShareOneClaimAcrossServiceRestarts() {
        val delivered = initial.consume(alert.id, show = true)!!
        assertNull(delivered.consume(alert.id, show = false))
        assertNull(delivered.due(booking.token, alert.atMs))
        assertEquals(alert.id, delivered.showing)
        val quiet = delivered.reconcile("one", listOf(alert), false)
        val fallback = quiet.reconcile("one", listOf(alert.copy(title = "updated")), true)
        assertTrue(fallback.pending.isEmpty())
        assertNull(fallback.consume(alert.id, show = true))
        val passed = fallback.reconcile("one", emptyList(), true)
        assertNull(passed.showing)
        val replacement = passed.reconcile("two", listOf(alert), true)
        assertTrue(replacement.pending.containsKey(alert.id))
        assertNull(replacement.due(booking.token, alert.atMs))
    }

    @Test
    fun serviceEraStandbyRecoversOnceWithAFreshTokenAndKeepsClaims() {
        val other = alert.copy(id = alert.id + 1, atMs = alert.atMs + 600_000, untilMs = alert.untilMs + 600_000)
        val service = initial.reconcile("one", listOf(other, alert), false)
        assertTrue(service.pending.isEmpty())
        assertEquals(listOf(alert, other), service.standby)
        val claimed = service.consume(alert.id, show = false)!!
        assertEquals(listOf(other), claimed.standby)
        val booted = claimed.recover(alert.atMs)
        assertTrue(booted.standby.isEmpty())
        assertEquals(setOf(other.id), booted.pending.keys)
        assertEquals(setOf(alert.id), booted.consumed)
        assertNull(booted.due(booking.token, alert.atMs))
        val token = booted.pending.getValue(other.id).token
        assertEquals(other, booted.due(token, other.atMs))
        assertEquals(booted, booted.recover(alert.atMs))
        assertTrue(initial.reconcile("one", listOf(alert), true).standby.isEmpty())
    }

    @Test
    fun recoveryDropsExpiredBookingsAndAnEmptySession() {
        assertSame(booking, initial.recover(alert.untilMs - 1).pending.getValue(alert.id))
        assertTrue(initial.recover(alert.untilMs).pending.isEmpty())
        val standby = initial.reconcile("one", listOf(alert), false)
        assertTrue(standby.recover(alert.untilMs).pending.isEmpty())
        assertEquals(StopAlarmBook(), StopAlarmBook(pending = initial.pending).recover(alert.atMs))
    }

    @Test
    fun distinctLegsHaveIndependentClaims() {
        val other = alert.copy(id = alert.id + 1)
        val scheduled = initial.reconcile("one", listOf(alert, other), true)
        val left = scheduled.consume(alert.id, show = false)!!
        assertNull(left.showing)
        assertEquals(other, left.due(left.pending.getValue(other.id).token, other.atMs))
        assertTrue(left.consume(other.id, true)!!.pending.isEmpty())
    }

    @Test
    fun throughRideNeverAsksYouToExitAtTheChangeOfTripId() {
        val next =
            TestTrips.ride(700)
                .toBuilder()
                .setTripId("through")
                .setStayOnBoard(true)
                .setTo(TestTrips.call(5, "Delta", TestTrips.dest, TestTrips.T + 1600, null))
                .build()
        val journey = TestTrips.journey().toBuilder().removeLegs(2).addLegs(Leg.newBuilder().setRide(next)).build()
        val through = TestTrips.model(journey)
        val only = TimetableAlerts.stopAlerts(through, 0, false, start).single()
        assertTrue(only.title.contains("Delta"))
        assertEquals(start + 1600_000, only.untilMs)
        val now = start + 700_000
        val state = describe(through, Tracker(), null, now, Extras())
        assertTrue(state.onBoard)
        assertEquals("Gamma", state.nextStop)
        assertEquals(3, state.stopsToGo)
        assertFalse(state.getOffNext)
        assertTrue(FollowText.title(state) { it }.contains("Delta"))
        assertEquals(start + 1600_000, FollowText.target(state, now))
        val dwell = describe(through, Tracker(), null, start + 935_000, Extras())
        assertTrue(dwell.onBoard)
        assertFalse(dwell.getOffNext)
        assertEquals("Beta", dwell.nextStop)
        assertEquals(2, dwell.stopsToGo)
        assertEquals(start + 1600_000, FollowText.target(dwell, start + 935_000))
        val cancelled =
            TestTrips.journey(TestTrips.ride().toBuilder().setCancelled(true).build())
                .toBuilder()
                .removeLegs(2)
                .addLegs(Leg.newBuilder().setRide(next))
                .build()
        assertTrue(TimetableAlerts.stopAlerts(TestTrips.model(cancelled), 0, false, start).isEmpty())
        val change = describe(TestTrips.model(cancelled), Tracker(), null, now, Extras())
        assertEquals("This stop or journey is no longer available.", FollowText.title(change) { it })
        assertFalse(FollowText.body(change, now, { it }).contains("Next:"))
        assertNull(FollowText.target(change, now))
    }

    @Test
    fun skippedDestinationSuppressesAlightAndChipAndRaisesANotice() {
        val leg = TestTrips.ride()
        val ride = leg.toBuilder().setTo(leg.to.toBuilder().setSkipped(true)).build()
        val m = TestTrips.model(TestTrips.journey(ride))
        val now = start + 720_000
        assertTrue(TimetableAlerts.stopAlerts(m, 0, false, start).isEmpty())
        val state = describe(m, Tracker(), null, now, Extras())
        assertFalse(state.getOffNext)
        assertTrue(FollowNotice.STOP_SKIPPED in state.notices)
        assertNull(FollowText.chip(state, now) { it })
    }

    @Test
    fun closedIntermediateStopsDoNotCountTowardTheExit() {
        val leg = TestTrips.ride()
        val ride = leg.toBuilder().setIntermediate(0, leg.getIntermediate(0).toBuilder().setSkipped(true)).build()
        val m = TestTrips.model(TestTrips.journey(ride))
        val state = describe(m, Tracker(), null, start + 400_000, Extras())
        assertTrue(state.getOffNext)
        assertEquals("Gamma", state.nextStop)
        assertEquals(1, state.stopsToGo)
        assertFalse(FollowNotice.STOP_SKIPPED in state.notices)
    }

    @Test
    fun shortRideNeverAlertsBeforeBoarding() {
        val leg = TestTrips.ride()
        val ride =
            leg.toBuilder()
                .setFrom(leg.from.toBuilder().setDep((TestTrips.T + 825).toInt()))
                .clearIntermediate()
                .build()
        val m = TestTrips.model(TestTrips.journey(ride))
        val alert = TimetableAlerts.stopAlerts(m, 0, false, start).single()
        assertEquals(start + 825_000, alert.atMs)
        assertEquals(start + 900_000, alert.untilMs)
    }

    @Test
    fun noGpsWaitsForTheTimetableWindowAndNeverVibratesAfterArrival() {
        val now = start + 700_000
        val state = describe(model, Tracker(), null, now, Extras())
        assertTrue(state.getOffNext)
        assertFalse(FollowPolicy.getOffDue(FollowPrefs(), state, now))
        assertTrue(FollowPolicy.getOffDue(FollowPrefs(), state.copy(gps = true), now))
        assertTrue(FollowPolicy.getOffDue(FollowPrefs(), state, alert.atMs))
        assertFalse(FollowPolicy.getOffDue(FollowPrefs(), state, alert.untilMs))
        assertFalse(FollowPolicy.getOffDue(FollowPrefs(alightBuzz = false), state, alert.atMs))
        assertFalse(FollowPolicy.getOffDue(FollowPrefs(), state.copy(missedLeg = 1), alert.atMs))
        assertFalse(FollowPolicy.getOffDue(FollowPrefs(), state.copy(offRoute = true), alert.atMs))
    }

    @Test
    fun liveChipCountsToDepartureExitAndDestination() {
        fun state(at: Long) = describe(model, Tracker(), null, start + at, Extras())
        val walking = state(60_000)
        assertEquals("4 min", FollowText.chip(walking, start + 60_000) { it })
        assertEquals(FollowText.clock(start + 300_000), FollowText.chip(walking, start - 3600_000) { it })
        assertEquals("now", FollowText.chip(walking, start + 295_000) { it })
        assertEquals("3 min", FollowText.chip(state(720_000), start + 720_000) { it })
        // To the minute the arrival is shown at, not to its seconds
        assertEquals("2 min", FollowText.chip(state(930_000), start + 930_000) { it })
        assertNull(FollowText.chip(state(1000_000), start + 1000_000) { it })
        assertNull(FollowText.chip(walking.copy(offRoute = true), start) { it })
        assertNull(FollowText.chip(walking.copy(missedLeg = 1), start) { it })
        val cancelled = TestTrips.ride().toBuilder().setCancelled(true).build()
        assertNull(FollowText.chip(walking.copy(journey = TestTrips.journey(cancelled)), start) { it })
    }
}
