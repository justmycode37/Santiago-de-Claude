package app.omniroute.santiago.camera

import app.omniroute.santiago.kante.coord
import kante.v1.Due
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraGuidanceTest {
    private val start = coord(46.951, 7.44)
    private val end = coord(46.961, 7.45)
    private val q = Quay.newBuilder().setStationId("8507000").setStationName("Bern").setId("q1")
        .setPos(start).setLabel("A").build()
    private val destination = q.toBuilder().setId("q2").setStationName("Ostermundigen").setStationId("8507001").setPos(end).build()
    private val from = StopCall.newBuilder().setQuay(q).setDep(10_000).build()
    private val to = StopCall.newBuilder().setQuay(destination).setArr(10_600).build()
    private val run = published("10", "Ostermundigen, Rüti", "planned").toBuilder().setDep(10_000).build()
    private val ride = planned(run).toBuilder().setFrom(from).setTo(to).build()
    private val route = Journey.newBuilder().setDep(10_000).setArr(10_600).addLegs(Leg.newBuilder().setRide(ride)).build()

    @Test fun withoutGpsWaitTwoMinutesAndThenGuideToTheExit() {
        val tracking = CameraGuidance(route)
        assertEquals(CameraPhase.BOARD, tracking.current(0, null, null, 9_900_000).phase)
        assertEquals(CameraPhase.BOARD, tracking.current(0, null, null, 10_119_000).phase)
        val aboard = tracking.current(0, null, null, 10_130_000)
        assertEquals(CameraPhase.RIDE, aboard.phase)
        assertFalse(aboard.scanning)
        assertEquals(1, aboard.remaining)
        assertEquals("Ostermundigen", aboard.destination)
        assertEquals(to, aboard.next)
        assertEquals(CameraPhase.ARRIVED, tracking.current(0, null, null, 10_660_000).phase)
    }

    @Test fun gpsStillAtTheStopKeepsTheVehicleSearchOpen() {
        val tracking = CameraGuidance(route)
        val fix = CameraFix(start, 6f)
        val waiting = tracking.current(0, fix, 10_130_000, 10_130_000)
        assertEquals(CameraPhase.BOARD, waiting.phase)
        assertEquals(start, waiting.target)
        assertEquals(ride, waiting.boarding)
    }

    @Test fun finalWalkUsesTheActualDestinationRatherThanTheLastQuay() {
        val finish = coord(46.962, 7.451)
        val walk = Walk.newBuilder().setFrom(WalkPoint.newBuilder().setPos(end))
            .setTo(WalkPoint.newBuilder().setName("Library").setPos(finish))
            .setDep(10_600).setArr(10_750).setDurationS(150).setKind(WalkKind.WALK_KIND_EGRESS)
        val plan = route.toBuilder().addLegs(Leg.newBuilder().setWalk(walk)).build()
        val guide = CameraGuidance(plan).current(0, null, null, 10_620_000)
        assertEquals(CameraPhase.WALK, guide.phase)
        assertEquals(finish, guide.target)
        assertEquals("Library", guide.destination)
    }

    @Test fun departurePollingIncludesTheAlightingStopAndPastServices() {
        val req = dueRequest(ride, start, null)!!
        assertEquals(q.stationId, req.station)
        assertEquals(destination.stationId, req.to)
        assertEquals(300, req.before)
        assertEquals(900, req.after)
        assertEquals(80, req.limit)
        assertNull(dueRequest(null, null, null))
        assertEquals(start, dueRequest(null, start, null)!!.near)
    }

    @Test fun changedBoardingPointSuppressesTheOldArrow() {
        val guide = Guidance(CameraPhase.BOARD, ride, target = start)
        val newRun = run.toBuilder().setQuayId("q2").setQuayLabel("B").build()
        assertTrue(newRun.changedFrom(q))
        assertNull(guide.aimAt(newRun, emptyList()))
        val edges = listOf(StopEdge(1, "A", start, 0, null), StopEdge(2, "B", end, 180, null))
        assertEquals(end, guide.aimAt(newRun, edges))
        assertEquals(end, edges.departure(Due.newBuilder().setDepartBearing(161f).build())?.position)
        assertNull(guide.aimAt(newRun.toBuilder().setCancelled(true).build(), edges))
        assertFalse(guide.atBoardingStop(CameraFix(end, 10f), start))
        assertTrue(guide.atBoardingStop(CameraFix(start, 10f), start))
    }

    @Test fun arrowNeedsFreshPreciseGpsAndAHeading() {
        assertNull(cameraFix(start, 15f, 45_001))
        assertNull(cameraFix(start, 15f, null))
        assertNull(cameraFix(start, Float.NaN, 1_000))
        assertNull(cameraFix(start, 31f, 1_000)!!.arrow(end, 90f))
        val fix = cameraFix(start, 10f, 1_000)!!
        assertNull(fix.arrow(end, null))
        assertNull(fix.arrow(start, 45f))
        assertEquals(1f, fix.arrow(coord(46.96, 7.44), 359f)!!, .01f)
        assertEquals(-2f, turn(359f, 1f), .01f)
    }

    @Test fun roadSideRequiresOpposingKerbsStrongGpsAndStreetLevel() {
        val a = StopEdge(1, "A", coord(46.951, 7.4401), 0, null)
        val b = StopEdge(2, "B", coord(46.951, 7.4399), 180, null)
        val edges = listOf(a, b)
        val fix = CameraFix(a.position, 3f)
        val side = roadSide(Mode.MODE_BUS, edges, fix, null, null)!!
        assertEquals(a, side.here)
        assertEquals(b, side.opposite)
        assertTrue(side.certain)
        assertNull(roadSide(Mode.MODE_RAIL, edges, fix, 90f, b))
        assertNull(roadSide(Mode.MODE_TRAM, edges + b.copy(id = 3), fix, null, null))
        assertNull(roadSide(Mode.MODE_BUS, listOf(a, b.copy(level = -1f)), fix, null, null))
        val uncertain = roadSide(Mode.MODE_BUS, edges, fix.copy(accuracy = 18f), null, null)!!
        assertFalse(uncertain.certain)
        assertNull(uncertain.here)
    }
}
