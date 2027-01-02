package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.hearing
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FixPolicyTest {
    @get:org.junit.Rule val trackingRules = app.omniroute.santiago.kante.SharedRules.use()
    private val now = TestTrips.T * 1000L
    private val elapsed = 800_000_000_000L

    @Test
    fun monotonicTimestampTakesPrecedenceOverReceiverAndGpsClocks() {
        assertEquals(now - 11_000, FixPolicy.timestamp(now, elapsed, elapsed - 11_000_000_000L, now - 999_000))
        assertEquals(now, FixPolicy.timestamp(now, elapsed, elapsed + 500_000_000L, 0))
        assertNull(FixPolicy.timestamp(now, elapsed, elapsed - 120_000_000_000L, now))
        assertNull(FixPolicy.timestamp(now, elapsed, elapsed + 8_000_000_000L, now))
    }

    @Test
    fun missingMonotonicTimestampRequiresRecentWallTime() {
        assertEquals(now - 7_000, FixPolicy.timestamp(now, elapsed, 0, now - 7_000))
        assertNull(FixPolicy.timestamp(now, elapsed, 0, now - 200_000))
        assertNull(FixPolicy.timestamp(now, elapsed, 0, 0))
    }

    private fun sample(
        ll: LL = TestTrips.stopB,
        accuracy: Float? = 8f,
        speed: Float? = 1.4f,
        bearing: Float? = 90f,
        speedError: Float? = null,
        bearingError: Float? = null,
    ) = FixPolicy.sample(ll, now, accuracy, speed, bearing, speedError, bearingError)

    @Test
    fun bogusCoordinatesAndUnusableAccuracyNeverReachTheTracker() {
        assertNull(sample(ll = LL(Double.NaN, 7.0)))
        assertNull(sample(ll = LL(46.9, 190.0)))
        assertNull(sample(ll = LL(-95.0, 7.0)))
        for (accuracy in listOf(null, -2f, 0f, Float.NaN, Float.POSITIVE_INFINITY, 500f)) {
            assertNull(sample(accuracy = accuracy))
        }
        assertEquals(1.0, sample(accuracy = 0.5f)!!.acc, 0.0)
        assertEquals(175.0, sample(accuracy = 175f)!!.acc, 0.0)
    }

    @Test
    fun untrustworthySpeedOrCourseDoesNotDiscardThePosition() {
        assertNull(sample(speed = Float.NaN)!!.speed)
        assertNull(sample(speed = -1f)!!.bearing)
        assertNull(sample(speedError = 5f)!!.speed)
        assertNull(sample(bearingError = 75f)!!.bearing)
        assertNull(sample(bearing = -30f)!!.bearing)
        assertNull(sample(speed = 0.1f)!!.bearing)
        assertEquals(90f, sample()!!.bearing!!, 0f)
        assertEquals(1.4f, sample()!!.speed!!, 0f)
    }

    @Test
    fun howFarOffTheSpeedMayBeIsKeptWithTheSpeed() {
        assertEquals(0.4f, sample(speedError = 0.4f)!!.speedAccuracy!!, 0f)
        for (none in listOf(null, 0f, -1f, Float.NaN)) assertNull("$none", sample(speedError = none)!!.speedAccuracy)
        // (a speed that is not believed has none)
        assertNull(sample(speedError = 5f)!!.speedAccuracy)
        assertNull(sample(speed = null, speedError = 0.4f)!!.speedAccuracy)
    }

    @Test
    fun cacheReplayAndCoarseStraysCannotReplaceRecentPreciseFix() {
        val raw = sample()!!
        val gps = raw.copy(t = now - 1_000)
        assertFalse(FixPolicy.accept(gps, gps, now))
        assertFalse(FixPolicy.accept(gps, gps.copy(t = now - 4_000), now))
        assertFalse(FixPolicy.accept(gps, raw.copy(acc = 200.0), now))
        assertTrue(FixPolicy.accept(gps, raw, now))
        assertTrue(FixPolicy.accept(gps.copy(acc = 120.0), gps, now))
        assertTrue(FixPolicy.accept(gps.copy(t = now - 15_000), raw.copy(acc = 100.0), now))
        assertFalse(FixPolicy.accept(null, raw.copy(t = now - 300_000), now))
    }

    @Test
    fun cadenceRestsBeforeTrackingAndOnArrivalButRecoversForTransfers() {
        val state = TestTrips.model().state(now)
        fun interval(s: FollowState, start: Long = now, visible: Boolean = false) =
            FixPolicy.intervalMs(s, start, now, visible)
        assertEquals(0L, interval(state, now + 31 * 60_000))
        assertEquals(30_000L, interval(state, now + 11 * 60_000))
        assertEquals(1_000L, interval(state))
        assertEquals(0L, interval(state.copy(arrived = true)))
        val waiting = state.copy(legIndex = 1, nextDepMs = now + 300_000)
        assertEquals(10_000L, interval(waiting))
        assertEquals(1_000L, interval(waiting, visible = true))
        val ride = waiting.copy(onBoard = true, legEndMs = now + 700_000)
        assertEquals(8_000L, interval(ride))
        assertEquals(5_000L, interval(ride.copy(legEndMs = now + 300_000)))
        assertEquals(3_000L, interval(ride, visible = true))
        assertEquals(1_000L, interval(ride.copy(getOffNext = true, legEndMs = now + 75_000)))
        assertEquals(1_000L, interval(ride.copy(offRoute = true)))
    }

    @Test
    fun longDelayOnFirstRideKeepsGpsCadenceActive() {
        val planned =
            kante.v1.Journey.newBuilder()
                .setId("j1")
                .setDep((TestTrips.T + 300).toInt())
                .setArr((TestTrips.T + 900).toInt())
                .addLegs(kante.v1.Leg.newBuilder().setRide(TestTrips.ride()))
                .build()
        val delayedRide = TestTrips.ride(depOffset = 45 * 60, live = true)
        val trip =
            kante.v1.Trip.newBuilder()
                .setTripId(delayedRide.tripId)
                .setServiceDate(delayedRide.serviceDate)
                .addCalls(delayedRide.from)
                .addAllCalls(delayedRide.intermediateList)
                .addCalls(delayedRide.to)
                .build()
        val delayed = TestTrips.model(planned.hearing(trip))
        assertTrue(delayed.first - now > 30 * 60_000)
        assertEquals((TestTrips.T + 300) * 1000L, delayed.activeFrom)
        assertTrue(FixPolicy.intervalMs(delayed.state(now), delayed.activeFrom, now, visible = false) > 0L)
    }
}
