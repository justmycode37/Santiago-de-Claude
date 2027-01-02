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

    private val bern = coord(46.95, 7.44)
    private val next = coord(46.95, 7.442)
    private val line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()
    private val window = lineSearchBox(bern)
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
    fun whatTheMapHasOfItIsCompletedByItsTrip() {
        val info = LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_PREDICTED).setInaccurate(true).setCongestion(true)
        val moving = tram().setArr(122).setLiveInfo(info).build()
        val known = KnownVehicle(moving, isStale = false, bern)
        val report = vehicleReport(target, known, trip().build(), false, 105)
        assertEquals(moving, report.position)
        assertEquals("Bärenplatz", report.stop?.name)
        assertEquals("B", report.stop?.platform)
        assertEquals("the newer of the two", 122, report.stop?.time)
        assertEquals("Bahnhof", report.board?.name)
        assertEquals(VehicleStatus.PREDICTED, report.status)
        assertTrue(report.congestion && report.uncertain)
        // Of another day it is not the same vehicle.
        val other = trip().setServiceDate("2026-12-15").build()
        assertNull(vehicleReport(target, known, other, false, 105).stop?.station)
    }

    @Test
    fun pastItsStopItGoesToTheOneAfterThat() {
        val third = coord(46.95, 7.45)
        val onward = Onward.newBuilder().setNextSeq(9).setTo(third).setDep(115).setArr(140)
        val known = KnownVehicle(tram().setOnward(onward).build(), isStale = false, next)
        val trip = trip().addCalls(stop(9, "Zytglogge", third, 150, 139)).build()
        assertEquals("Bärenplatz", vehicleReport(target, known, trip, false, 114).stop?.name)
        val after = vehicleReport(target, known, trip, false, 115).stop
        assertEquals("Zytglogge" to 140, after?.name to after?.time)
    }

    @Test
    fun noFalsePositionForCancelledMissingFutureOldOrEndedTrips() {
        fun report(trip: Trip?, known: KnownVehicle? = null) = vehicleReport(target, known, trip, false, 105)
        val stale = KnownVehicle(tram().build(), isStale = true, bern)
        val cancelled = report(trip().setCancelled(true).build(), stale)
        assertEquals(VehicleStatus.CANCELLED, cancelled.status)
        assertNull(cancelled.position)
        assertEquals(listOf(bern), cancelled.still)
        val future = report(trip(PositionState.POSITION_STATE_BEFORE_START).build())
        assertEquals(VehicleStatus.BEFORE, future.status)
        assertEquals(listOf(bern), future.still)
        val ended = report(trip(PositionState.POSITION_STATE_ENDED).build(), stale)
        assertEquals(VehicleStatus.ENDED, ended.status)
        assertEquals(listOf(next), ended.still)
        assertEquals(VehicleStatus.SEARCHING, report(null).status)
        assertEquals(VehicleStatus.MISSING, report(trip().clearPosition().build()).status)
        assertEquals("the map is about to have it", VehicleStatus.SEARCHING, report(trip().build()).status)
        val given = vehicleReport(target, null, trip().build(), true, 105)
        assertEquals("and has it no more", VehicleStatus.PAUSED, given.status)
        assertNull(given.position)
        assertEquals(VehicleStatus.UNAVAILABLE, vehicleReport(target, null, null, true, 0).status)
    }

    @Test
    fun anOldPositionIsSaidToBeOneAndTheOneTappedCountsUntilMoreIsKnown() {
        val old = KnownVehicle(tram().build(), isStale = true, bern)
        val report = vehicleReport(target, old, trip().build(), false, 110)
        assertEquals(VehicleStatus.PAUSED, report.status)
        assertEquals(key, report.position?.key)
        val tapped = target.copy(seed = tram().build())
        assertEquals(tapped.seed, vehicleReport(tapped, null, null, false, 105).position)
        assertNull(vehicleReport(tapped, null, trip().clearPosition().build(), false, 105).position)
    }

    @Test
    fun whatTheMapSaysLateOfAnotherCardIsNotTaken() {
        val explorer = VehicleExplorer()
        explorer.explore(line, listOf(tram().build()), window)
        val first = explorer.line!!
        explorer.knows(first, listOf(tram().build(), tram("tram-9-B").build()))
        assertEquals(2, explorer.peers?.size)
        explorer.explore(line, emptyList(), window)
        assertNull(explorer.peers)
        explorer.knows(first, listOf(tram().build()))
        assertNull(explorer.peers)
        explorer.close()
        explorer.knows(key, KnownVehicle(tram().build(), isStale = false, bern))
        assertNull(explorer.known)
        assertNull(explorer.wants)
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
