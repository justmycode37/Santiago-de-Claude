package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.Basis
import kante.v1.Coord
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Onward
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class VehicleExplorerTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun reopeningAnOldPositionDoesNotResetItsFreshness() {
        val stamp = 1_797_501_200
        val published = stamp * 1_000L
        assertEquals(20_000L, vehicleReceipt(stamp, 20_000L, published))
        assertEquals(20_000L, vehicleReceipt(stamp, 65_001L, published + 45_001L))
        assertEquals(VEHICLE_EXPIRE_MS, 200_000L - vehicleReceipt(stamp, 200_000L, published + 180_000L))
        // A reboot must not turn a stale sample into a fresh one.
        assertEquals(-60_000L, vehicleReceipt(stamp, 3_000L, published + 63_000L))
        assertEquals(50_000L, vehicleReceipt(stamp, 50_000L, published - 25L))
        assertEquals(50_000L, vehicleReceipt(null, 50_000L, published))
        assertEquals(50_000L, vehicleReceipt(0, 50_000L, published))
        assertEquals(1_000L, vehicleReceipt(0x80000001.toInt(), 2_000L, 2_147_483_650_000L))
    }

    private val bern = coord(46.95, 7.44)
    private val next = coord(46.95, 7.442)
    private val line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()
    private val window = vehicleWindow(bern)
    private val key = VehicleKey("tram-9-A", "2026-12-16")
    private val target = VehicleSelection(key, line, "Wabern", seq = 6)

    private fun tram(id: String = key.tripId, start: Coord = bern, end: Coord = next) =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate(key.serviceDate)
            .setLine(line)
            .setHeadsign("Wabern")
            .setFrom(start)
            .setTo(end)
            .setDep(100)
            .setArr(110)
            .setNextSeq(8)
            .setNextStop("Bärenplatz")
            .setBasis(Basis.BASIS_FORECAST)
            .setFrac(0.5f)

    private fun stop(seq: Int, name: String, point: Coord, dep: Int, arr: Int = dep) =
        StopCall.newBuilder()
            .setSeq(seq)
            .setDep(dep)
            .setArr(arr)
            .setQuay(
                Quay.newBuilder().setStationId("st:$seq").setStationName(name).setLabel("B").setPos(point),
            )
            .build()

    private fun trip(state: PositionState = PositionState.POSITION_STATE_BETWEEN) =
        Trip.newBuilder()
            .setTripId(key.tripId)
            .setServiceDate(key.serviceDate)
            .setLine(line)
            .setHeadsign("Wabern")
            .addCalls(stop(6, "Bahnhof", bern, 100))
            .addCalls(
                stop(7, "Skipped", coord(46.96, 7.441), 105).toBuilder().setSkipped(true),
            )
            .addCalls(stop(8, "Bärenplatz", next, 115, 110))
            .setPath("_e_o~Z_o_|lC_ibE_pR~hbE_pR")
            .addPathAt(0)
            .addPathAt(1)
            .addPathAt(2)
            .setPosition(
                Position.newBuilder()
                    .setState(state)
                    .setSeq(6)
                    .setNextSeq(8)
                    .setT(105)
                    .setFrac(.5f)
                    .setBasis(Basis.BASIS_TIMETABLE),
            )

    @Test
    fun matchesLineByModeFoldedNameAndCategoryButKeepsOperatorsSeparate() {
        val same = line.toBuilder().setCategory("t.").setName(" 9 ").build()
        assertEquals(line.explorerKey, same.explorerKey)
        assertNotEquals(line.explorerKey, same.toBuilder().setOperator("VBZ").build().explorerKey)
        assertNotEquals(line.explorerKey, same.toBuilder().setMode(Mode.MODE_BUS).build().explorerKey)
        val seed = TimedFleet(listOf(tram().build()), 105, 1_000)
        val selected = LineSelection(line, seed, window)
        val other = tram("tram-9-ZH").setLine(line.toBuilder().setOperator("VBZ")).build()
        val arriving = tram("tram-9-B").setLine(same).build()
        val stream = TimedFleet(listOf(arriving, other, arriving), 106, 2_000)
        assertEquals(listOf(arriving), lineReport(selected, stream, 2_000).vehicles)
        assertEquals(seed, lineReport(selected, stream.copy(time = 103), 3_000))
        assertEquals(seed, lineReport(selected, stream.copy(vehicles = emptyList()), 2_000))
        assertTrue(lineReport(selected, stream.copy(vehicles = emptyList()), 4_000).vehicles.isEmpty())
        assertTrue(lineReport(selected, stream, 122_000).vehicles.isEmpty())
    }

    @Test
    fun gpsInViewPrefersAComingVehicleOtherwiseUsesMapCentre() {
        val near = tram("leaves").build()
        val approaching = tram("arrives", next, bern).build()
        val vehicles = listOf(near, approaching)
        val pick = vehicleChoices(vehicles, bern, window, bern)
        assertTrue(pick.byLocation && pick.approaching)
        assertEquals(near, pick.nearest.first().vehicle)
        assertEquals(approaching, pick.recommended)
        for (absent in listOf(null, coord(47.378, 8.54))) {
            val fallback = vehicleChoices(vehicles, bern, window, absent)
            assertFalse(fallback.byLocation)
            assertFalse(fallback.approaching)
            assertEquals(near, fallback.recommended)
        }
        assertNull(vehicleChoices(emptyList(), bern, window, bern).recommended)
    }

    @Test
    fun aStoppedTramUsesItsOnwardStopAndDoesNotCountDistantOrMarginalChanges() {
        val stopped = tram("stopped", next, next).setOnward(Onward.newBuilder().setTo(bern)).build()
        val far = tram("far", coord(47.00, 7.44), coord(46.98, 7.44)).build()
        val negligible = tram("near", next, coord(46.95, 7.4419)).build()
        val others = listOf(far, negligible, tram("away").build())
        assertFalse(vehicleChoices(others, bern, window, bern).approaching)
        val recommendation = vehicleChoices(others + stopped, bern, window, bern)
        assertTrue(recommendation.approaching)
        assertEquals(stopped, recommendation.recommended)
        assertEquals(3, recommendation.nearest.size)
    }

    @Test
    fun interpolatedTripUsesFullCurveAndSkipsCallsMarkedAsPassedThrough() {
        val trip = trip().build()
        val vehicle = requireNotNull(trip.mapVehicle())
        val motion = VehicleMotion(vehicle, trip.position.t, trip)
        val now = VehicleSample(motion, 0.0)
        assertTrue(now.moving)
        assertEquals(46.96, now.places[0], 1e-6)
        assertEquals(7.441, now.places[1], 1e-6)
        assertEquals(8, vehicle.nextSeq)
        val malformed = trip.toBuilder().setPathAt(2, 700).build()
        val fallback = VehicleMotion(vehicle, trip.position.t, malformed)
        val straight = VehicleSample(fallback, 0.0).places
        assertEquals(46.95, straight[0], 1e-6)
        assertEquals(7.441, straight[1], 1e-6)
    }

    @Test
    fun aTripStoppedAtThePlatformMovesOntoTheNextKnownPathWhenItLeaves() {
        val trip =
            trip(PositionState.POSITION_STATE_AT)
                .setPosition(Position.newBuilder().setT(97).setState(PositionState.POSITION_STATE_AT).setSeq(6))
                .build()
        val motion = VehicleMotion(requireNotNull(trip.mapVehicle()), trip.position.t, trip)
        val stands = VehicleSample(motion, 0.0)
        assertFalse(stands.moving)
        assertEquals(46.95, stands.places[0], 1e-7)
        val drives = VehicleSample(motion, 8.0)
        assertTrue(drives.moving)
        assertEquals(46.96, drives.places[0], 1e-6)
        val report = vehicleReport(target, null, TimedTrip(trip, 0), false, 0, 97)
        assertEquals(110, report.stop?.time)
        assertEquals("st:8", report.stop?.station?.id)
    }

    @Test
    fun reportCombinesFreshFleetStatusWithTripForecastStopAndServiceDate() {
        val wrongDay = tram().setServiceDate("2026-12-15").build()
        val moving =
            tram()
                .setArr(122)
                .setLiveInfo(
                    LiveInfo.newBuilder()
                        .setState(LiveState.LIVE_STATE_PREDICTED)
                        .setInaccurate(true)
                        .setCongestion(true),
                )
                .build()
        val stream = TimedFleet(listOf(wrongDay, moving), 105, 5_000)
        val answer = TimedTrip(trip().build(), 3_000)
        val report = vehicleReport(target, stream, answer, false, 6_000, 105)
        assertEquals(moving, report.position?.vehicle)
        assertNull(report.position?.trip)
        assertEquals("Bärenplatz", report.stop?.name)
        assertEquals("B", report.stop?.platform)
        assertEquals(110, report.stop?.time)
        assertEquals("Bahnhof", report.board?.name)
        assertEquals(VehicleStatus.PREDICTED, report.status)
        assertTrue(report.congestion && report.uncertain)
        val fallback = vehicleReport(target, stream.copy(vehicles = listOf(wrongDay)), answer, false, 6_000, 105)
        assertEquals(VehicleStatus.TIMETABLE, fallback.status)
        assertEquals(answer.trip, fallback.position?.trip)
    }

    @Test
    fun reportKeepsTripForecastTimesForNextAndOnwardStopsInsteadOfFleetAnimation() {
        val third = coord(46.94, 7.445)
        val onTimeTrip =
            trip()
                .setCalls(2, stop(8, "Bärenplatz", next, 120, 120).toBuilder().setAimedArr(120))
                .addCalls(stop(9, "Zytglogge", third, 240, 240).toBuilder().setAimedArr(240))
                .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED).setUpdatedAt(100))
                .build()
        val fittedFleet =
            tram()
                .setArr(185) // motion-fitted (+65 s) vs raw forecast 120
                .setOnward(Onward.newBuilder().setNextSeq(9).setTo(third).setDep(190).setArr(305))
                .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED).setUpdatedAt(100))
                .build()
        val stream = TimedFleet(listOf(fittedFleet), 105, 5_000)
        val answer = TimedTrip(onTimeTrip, 3_000)

        // While approaching Stop 8, displayed arrival and aimed stay on the forecast (120), never fleet arr (185).
        val approaching = vehicleReport(target, stream, answer, false, 6_000, 105)
        assertEquals("Bärenplatz", approaching.stop?.name)
        assertEquals(120, approaching.stop?.time)
        assertEquals(120, approaching.stop?.aimed)

        // After switching to onward Stop 9, displayed arrival stays on the forecast (240), never onward.arr (305).
        val onward = vehicleReport(target, stream, answer, false, 6_000, 195)
        assertEquals("Zytglogge", onward.stop?.name)
        assertEquals(240, onward.stop?.time)
        assertEquals(240, onward.stop?.aimed)

        // Before GetTrip arrives, do not display motion-fitted fleet arr as the stop time or countdown.
        val beforeTrip = vehicleReport(target, stream, null, false, 6_000, 105)
        assertEquals("Bärenplatz", beforeTrip.stop?.name)
        assertNull(beforeTrip.stop?.time)

        // Only a genuinely newer live observation or state wakes GetTrip early.
        assertFalse(fittedFleet.hasNewerLiveUpdateThan(onTimeTrip))
        val newerDelay =
            fittedFleet
                .toBuilder()
                .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED).setUpdatedAt(130))
                .build()
        assertTrue(newerDelay.hasNewerLiveUpdateThan(onTimeTrip))
    }

    @Test
    fun noFalsePositionForCancelledMissingFutureOldOrEndedTrips() {
        fun report(trip: Trip?, age: Long = 0L) =
            vehicleReport(
                target,
                null,
                trip?.let { TimedTrip(it, 0) },
                false,
                age,
                105,
            )
        val cancelled = report(trip().setCancelled(true).build())
        assertEquals(VehicleStatus.CANCELLED, cancelled.status)
        assertNull(cancelled.position)
        assertEquals(listOf(bern), cancelled.still)
        val future = report(trip(PositionState.POSITION_STATE_BEFORE_START).build())
        assertEquals(VehicleStatus.BEFORE, future.status)
        assertEquals(listOf(bern), future.still)
        val ended = report(trip(PositionState.POSITION_STATE_ENDED).build())
        assertEquals(VehicleStatus.ENDED, ended.status)
        assertEquals(listOf(next), ended.still)
        assertEquals(VehicleStatus.SEARCHING, report(null).status)
        assertEquals(VehicleStatus.MISSING, report(trip().clearPosition().build()).status)
        val stale = report(trip().build(), 120_000L)
        assertEquals(VehicleStatus.PAUSED, stale.status)
        assertNull(stale.position)
        assertEquals(VehicleStatus.UNAVAILABLE, vehicleReport(target, null, null, true, 0, 0).status)
    }

    @Test
    fun timedOutLiveDataDimsThenExpiresAndCanBeReplacedByAFresherTrip() {
        val stream = TimedFleet(listOf(tram().build()), 105, 1_000)
        val old = vehicleReport(target, stream, null, false, 46_000, 110)
        assertEquals(VehicleStatus.PAUSED, old.status)
        assertEquals(key, old.position?.vehicle?.key)
        val replacement = vehicleReport(target, stream, TimedTrip(trip().build(), 45_000), false, 46_000, 110)
        assertEquals(VehicleStatus.TIMETABLE, replacement.status)
        assertNull(vehicleReport(target, stream, null, true, 121_000, 120).position)
    }

    @Test
    fun throughRideUsesLiveDepartureAndChangesTripOnlyAfterTheJoin() {
        val first =
            RideLeg.newBuilder()
                .setTripId(key.tripId)
                .setServiceDate(key.serviceDate)
                .setLine(line)
                .setFrom(stop(6, "Bahnhof", bern, 100))
                .build()
        val second =
            first
                .toBuilder()
                .setStayOnBoard(true)
                .setTripId("tram-9-B")
                .setHeadsign("Wankdorf")
                .setFrom(stop(1, "Bärenplatz", next, 130).toBuilder().setAimedDep(125))
                .build()
        val journey = target.copy(legs = listOf(first, second))
        assertEquals(first.key, journey.activeAt(127).key)
        val joined = journey.activeAt(130)
        assertEquals(second.key, joined.key)
        assertEquals("Wankdorf", joined.headsign)
        assertEquals(1, joined.seq)
    }
}
