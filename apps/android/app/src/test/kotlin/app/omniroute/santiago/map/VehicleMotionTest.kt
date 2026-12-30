package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Motion
import kante.v1.Onward
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Span
import kante.v1.Trip
import kante.v1.Vehicle
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class VehicleMotionTest {
    @get:Rule val rules = SharedRules.use()

    private val start = coord(46.0, 7.0)
    private val station = coord(46.01, 7.0)
    private val north = HopWay.newBuilder().setPath("_kwwG_evi@o}@?").build()
    private val east =
        Onward.newBuilder()
            .setDep(115)
            .setArr(125)
            .setTo(coord(46.01, 7.02))
            .setWay(HopWay.newBuilder().setPath("oiywG_evi@?_|B"))
            .build()

    private fun train() =
        Vehicle.newBuilder()
            .setLine(
                Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("IC61"),
            )
            .setFrom(start)
            .setTo(station)
            .setDep(100)
            .setArr(110)
            .setWay(north)
            .setFrac(0.5f)
            .setOnward(east)

    private fun VehicleMotion.sampleAt(seconds: Double) = DoubleArray(len).also { sample(seconds, it, 0) }

    @Test
    fun samplesTripAndFleetAtTheSameInstantEvenWithDifferentNetworkDelays() {
        val fleet = VehicleMotion(train().build(), 105)
        val trip = VehicleMotion(train().setFrac(0.3f).build(), 103, selected = true)
        val first = fleet.sampleAt(fleet.elapsedAt(106.25, 200L))
        val other = trip.sampleAt(trip.elapsedAt(106.25, 100L))
        assertEquals(46.00625, first[0], 1e-7)
        assertEquals(first[0], other[0], 1e-7)
        assertEquals(0.0, fleet.elapsedAt(104.0, 200L), 0.0)
        assertEquals(7.01, fleet.sampleAt(fleet.elapsedAt(120.0, 400L))[1], 1e-7)
    }

    @Test
    fun understandsUnsignedUnixTimeAndFallsBackToElapsedRealtimeForMissingTimestamps() {
        val future = VehicleMotion(train().build(), 2_300_000_000L.toInt())
        assertEquals(0.25, future.elapsedAt(2_300_000_000.25, 100L), 0.0)
        for (stamp in listOf(null, 0)) {
            val motion = VehicleMotion(train().build(), stamp)
            assertEquals(1.5, motion.elapsedAt(2_300_000_000.25, 1500L), 0.0)
            assertEquals(7.01, motion.sampleAt(motion.elapsedAt(2_300_000_000.25, 15000L))[1], 1e-7)
        }
        assertEquals(0.125, future.elapsedAt(Double.NaN, 125L), 0.0)
    }

    @Test
    fun skipsFrameRateRedrawDuringDwellAndAfterTheLastKnownHop() {
        val motion = VehicleMotion(train().build(), 105)
        val out = DoubleArray(motion.len)
        assertTrue(motion.sample(0.0, out, 0))
        assertFalse(motion.sample(5.0, out, 0))
        assertFalse(motion.sample(9.99, out, 0))
        assertTrue(motion.sample(10.0, out, 0))
        assertFalse(motion.sample(20.0, out, 0))
    }

    @Test
    fun convertsTimeToDistanceThroughAccelerationCruiseAndBraking() {
        val motion = Motion.newBuilder().setLenM(80f).setAccel(5f).setBrake(5f).setCruise(10f).build()
        assertEquals(0.0, wayShare(motion, 10.0, -1.0), 0.0)
        assertEquals(0.03125, wayShare(motion, 10.0, 0.1), 1e-9)
        assertEquals(0.5, wayShare(motion, 10.0, 0.5), 1e-9)
        assertEquals(0.96875, wayShare(motion, 10.0, 0.9), 1e-9)
        assertEquals(1.0, wayShare(motion, 10.0, 2.0), 0.0)
        assertEquals(0.6, wayShare(Motion.getDefaultInstance(), 10.0, 0.6), 0.0)
        assertEquals(0.0, wayShare(motion, 10.0, Double.NaN), 0.0)
    }

    @Test
    fun surveyedTramMarkAnchorsTheCabAndIsScopedToItsLine() {
        val details =
            PlatformDetails.read(
                JSONObject(
                    """{"tramMarks":{"700000,4601000":{
            "9":[700000,4601001],"10":[700000,4601100]}}}""",
                ),
            )
        val tram = Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9").build()
        assertEquals(coord(46.01001, 7.0), details.cabMark(tram, station))
        assertNull(details.cabMark(tram.toBuilder().setName("10").build(), station))
        assertNull(details.cabMark(tram.toBuilder().setMode(Mode.MODE_BUS).build(), station))
        val motion = VehicleMotion(train().setLine(tram).build(), 105, true, details = details)
        val arrived = motion.sampleAt(5.0)
        val departed = motion.sampleAt(10.0)
        assertEquals(46.01001, arrived[2], 1e-7)
        assertTrue(arrived[0] < arrived[2])
        assertEquals(arrived[0], departed[0], 1e-7)
        assertEquals(arrived[2], departed[2], 1e-7)
    }

    @Test
    fun onlyFocusedRailShowsTheExactQuaysSignsWithinNinetyMetres() {
        val details =
            PlatformDetails.read(
                JSONObject(
                    """{"sectors":{"700000,4601000":
            ["8507000","3",[["A",700001,4601000],["B",700100,4601000],["?",1,1]]]}}""",
                ),
            )
        val selected = VehicleMotion(train().build(), 105, true, details = details)
        val guide = requireNotNull(selected.approachAt(0.0))
        assertEquals(listOf("A", "B"), guide.labels.map { it.name })
        assertTrue(guide.nearby(46.0095, 7.0))
        assertFalse(guide.nearby(46.0090, 7.0))
        assertNull(selected.approachAt(10.0))
        assertNull(VehicleMotion(train().build(), 105, details = details).approachAt(0.0))
    }

    @Test
    fun railCarriagesCanSpanTwoHopsWhileWaitingAtAPlatform() {
        val train = VehicleMotion(train().build(), 105)
        assertEquals(46.005, train.sampleAt(0.0)[0], 1e-7)
        val dwell = train.sampleAt(8.0)
        assertEquals(46.01, dwell[0], 1e-7)
        assertEquals(7.0, dwell[1], 1e-7)
        assertTrue("head on departing way", dwell[3] > 7.0)
        assertTrue("tail on arriving way", dwell[train.len - 2] < 46.01)
        assertEquals(7.01, train.sampleAt(15.0)[1], 1e-7)
        assertEquals(7.02, train.sampleAt(100.0)[1], 1e-7)
    }

    @Test
    fun clippedWayIsRescaledAndDoesNotJumpToAnUnconnectedHop() {
        val portion = north.toBuilder().setSpan(Span.newBuilder().setStart(0.25f).setEnd(0.75f))
        val train = VehicleMotion(train().setWay(portion).build(), 105)
        assertEquals(46.005, train.sampleAt(0.0)[0], 1e-7)
        assertEquals(46.007, train.sampleAt(1.0)[0], 1e-7)
        val end = train.sampleAt(3.0)
        assertEquals(46.01, end[0], 1e-7)
        for (i in 1 until end.size step 2) assertEquals(7.0, end[i], 1e-7)
    }

    @Test
    fun stationaryPositionUsesReportedTrackPointAndDoesNotInventADirection() {
        val stopped = train().setFrom(station).setPoint(coord(46.0101, 7.0001)).clearWay().clearOnward().build()
        val motion = VehicleMotion(stopped, 110)
        assertFalse(motion.hasDirection)
        assertEquals(46.0101, motion.sampleAt(9.0)[0], 1e-7)
        val leaving = VehicleMotion(stopped.toBuilder().setOnward(east).build(), 110)
        assertEquals(7.0001, leaving.sampleAt(1.0)[1], 1e-7)
        assertEquals(7.01, leaving.sampleAt(10.0)[1], 1e-7)
    }

    @Test
    fun cancelledEndedAndUnlocatedTripsAreNotRendered() {
        val position = Position.newBuilder().setState(PositionState.POSITION_STATE_AT)
        val trip = Trip.newBuilder().setTripId("trip").setPosition(position)
        assertNull(trip.build().mapVehicle())
        position.setPoint(station)
        assertEquals("trip", trip.setPosition(position).build().mapVehicle()!!.tripId)
        assertNull(trip.setCancelled(true).build().mapVehicle())
        position.setState(PositionState.POSITION_STATE_ENDED)
        assertNull(trip.setCancelled(false).setPosition(position).build().mapVehicle())
    }
}
