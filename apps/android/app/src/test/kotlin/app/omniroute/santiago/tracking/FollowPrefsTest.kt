package app.omniroute.santiago.tracking

import app.omniroute.santiago.tracking.TestTrips.T
import kante.v1.Trip
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FollowPolicyTest {
    private fun mode(tripNotice: Boolean, alightBuzz: Boolean, location: Boolean = true) =
        FollowPolicy.background(FollowPrefs(tripNotice, alightBuzz, autoSpeed = false), location)

    @Test
    fun defaultsKeepTheTripOnTheLockScreen() {
        val p = FollowPrefs()
        assertTrue(p.tripNotice)
        assertTrue(p.alightBuzz)
        assertFalse(p.autoSpeed)
        assertEquals(BackgroundMode.NOTICE, FollowPolicy.background(p, true))
    }

    @Test
    fun theTripNoticeOnRunsTheServiceWithTheTrip() {
        assertEquals(BackgroundMode.NOTICE, mode(tripNotice = true, alightBuzz = true))
        assertEquals(BackgroundMode.NOTICE, mode(tripNotice = true, alightBuzz = false))
    }

    @Test
    fun theTripNoticeOffKeepsAQuietServiceOnlyForTheStopAlert() {
        // Android needs a notification for the service whatever the settings: the quiet one
        assertEquals(BackgroundMode.QUIET, mode(tripNotice = false, alightBuzz = true))
        // nothing asks for the position with the screen off: no service at all
        assertEquals(BackgroundMode.NONE, mode(tripNotice = false, alightBuzz = false))
    }

    @Test
    fun withoutLocationPermissionThereIsNoService() {
        assertEquals(BackgroundMode.NONE, mode(true, true, location = false))
        assertEquals(BackgroundMode.NONE, mode(false, true, location = false))
    }

    @Test
    fun whatMayBeAlertedWhen() {
        val on = FollowPrefs(tripNotice = true, alightBuzz = false)
        assertTrue(FollowPolicy.mayAlert(on))
        assertFalse(FollowPolicy.mayBuzzGetOff(on))
        val buzz = FollowPrefs(tripNotice = false, alightBuzz = true)
        assertFalse(FollowPolicy.mayAlert(buzz)) // nothing of the trip on the lock screen
        assertTrue(FollowPolicy.mayBuzzGetOff(buzz))
    }
}

class TimetableAlertsTest {
    @get:org.junit.Rule val trackingRules = app.omniroute.santiago.kante.SharedRules.use()
    private val m = TestTrips.model() // the bus gets in at Gamma at T + 900

    @Test
    fun twoMinutesBeforeTheRideGetsToYourStop() {
        val a = TimetableAlerts.stopAlerts(m, 0, arrived = false, now = (T + 10) * 1000).single()
        assertEquals((T + 900) * 1000 - 120_000, a.atMs)
        assertEquals(TimetableAlerts.STOP_ID + 1, a.id) // by the ride's place among the steps
        assertEquals("Next: Gamma", a.title)
        assertTrue(a.body, a.body.contains("get off at Gamma"))
        assertTrue(a.body, a.body.contains(FollowText.clock((T + 900) * 1000)))
    }

    @Test
    fun notForARideBehindYouOrWhenItIsTooLate() {
        assertTrue(
            TimetableAlerts.stopAlerts(m, 2, arrived = false, now = (T + 10) * 1000).isEmpty(),
        ) // on the last walk
        assertTrue(
            TimetableAlerts.stopAlerts(m, 1, arrived = false, now = (T + 800) * 1000).isEmpty(),
        ) // under 2 min to go
        assertEquals(1, TimetableAlerts.stopAlerts(m, 1, arrived = false, now = (T + 700) * 1000).size)
    }

    @Test
    fun notOnceArrived() {
        assertTrue(TimetableAlerts.stopAlerts(m, 0, arrived = true, now = (T + 10) * 1000).isEmpty())
    }

    @Test
    fun notForACancelledRide() {
        val cancelled = TestTrips.ride().toBuilder().setCancelled(true).build()
        assertTrue(
            TimetableAlerts.stopAlerts(TestTrips.model(TestTrips.journey(cancelled)), 0, false, (T + 10) * 1000)
                .isEmpty(),
        )
        // or one the live data cancelled
        val ride = TestTrips.ride()
        val trip = Trip.newBuilder().setTripId(ride.tripId).setServiceDate(ride.serviceDate).setCancelled(true).build()
        val live = TestTrips.model(trips = mapOf(ride.key to LiveTrip(trip, 0)))
        assertTrue(TimetableAlerts.stopAlerts(live, 0, false, (T + 10) * 1000).isEmpty())
    }

    @Test
    fun followsTheLiveTimes() {
        val ride = TestTrips.ride(depOffset = 240, live = true) // 4 min late
        val late = TestTrips.model(TestTrips.journey(ride))
        val a = TimetableAlerts.stopAlerts(late, 0, false, (T + 10) * 1000).single()
        assertEquals((T + 900 + 240) * 1000 - 120_000, a.atMs)
    }

    @Test
    fun oneAlertForEachRideStillAhead() {
        val second = TestTrips.ride(depOffset = 1000).toBuilder().setTripId("trip-11").build()
        val two = TestTrips.journey().toBuilder().addLegs(kante.v1.Leg.newBuilder().setRide(second)).build()
        val alerts = TimetableAlerts.stopAlerts(TestTrips.model(two), 0, false, (T + 10) * 1000)
        assertEquals(2, alerts.size)
        assertEquals(alerts.size, alerts.map { it.id }.toSet().size)
        assertTrue(alerts[0].atMs < alerts[1].atMs)
    }

    @Test
    fun translatedWords() {
        val a =
            TimetableAlerts.stopAlerts(m, 0, false, (T + 10) * 1000) { w -> if (w == "Next") "Nächster" else w }
                .single()
        assertEquals("Nächster: Gamma", a.title)
    }
}
