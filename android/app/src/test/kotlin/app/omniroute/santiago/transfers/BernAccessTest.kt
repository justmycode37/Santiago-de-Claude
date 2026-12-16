package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationScript
import java.io.File
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

/** Public Bern search point and IC 1 boarding call observed on 16 December 2026.
 * Classic's StationRoute and Kante PlanWalk give 194 m inside and 103 m to reach that path.
 */
class BernAccessTest {
    private val station = coord(46.9488311, 7.4391285)
    private val join = coord(46.9488998, 7.4390196)
    private val platform = Quay.newBuilder().setId("ch:1:sloid:7000:4:8")
        .setStationId("st:Parentch:1:sloid:7000").setStationName("Bern").setLabel("8")
        .setPos(coord(46.9486417, 7.4367793)).setLevel(0f).build()
    private val options = PlanOptions.newBuilder().setWalkSpeed(1.528f)
        .setStairs(Stairs.STAIRS_AVOID).setEscalators(true).build()
    private val board = 1_797_438_696
    private val initial = trip("Bern IC 1",
        walk(board - 172 - T, 142, WalkKind.WALK_KIND_ACCESS) {
            setFrom(WalkPoint.newBuilder().setPos(station))
            setTo(WalkPoint.newBuilder().setQuay(platform).setPos(platform.pos))
            addLevels(Floor.newBuilder().setLevel(-1f))
            setDistanceM(215)
        },
        ride("IC 1", board - T, board + 3300 - T) {
            setFrom(from.toBuilder().setQuay(platform))
        },
    )
    private val model by lazy {
        val file = generateSequence(File("").absoluteFile) { it.parentFile }
            .map { File(it, "stations3d/bern.js") }.first { it.isFile }
        Station3D.parseModel(StationScript.parse(file.readText()))
    }

    // Recorded public path for the street part. Omit names and changing timetable fields.
    private fun link(): Walk = Walk.newBuilder().apply {
        setFrom(WalkPoint.newBuilder().setPos(station))
        setTo(WalkPoint.newBuilder().setPos(join))
        setGeometry("""ohhn~Zsln{lCkAvDwVhk@QdKzExLqEpEj\ly@fYllAlkAxvCY\kDbEiFeMax@umBwIySkBqE}Kek@aIua@cWik@cRcb@""")
        setDistanceM(103).setDurationS(68).setStepFree(true)
        setNetwork(Range.newBuilder().setFrom(0).setTo(18))
        repeat(19) { addLevels(Floor.newBuilder().setLevel(if (it < 8) -1f else 0f)) }
        fun step(a: Int, b: Int, metres: Int, seconds: Int, kind: Int) {
            addSteps(WalkStep.newBuilder().setFrom(a).setTo(b).setDistM(metres).setDurS(seconds).setKindValue(kind))
        }
        step(0, 0, 0, 0, 1)
        step(0, 5, 13, 8, 2)
        step(5, 8, 42, 28, 9)
        step(8, 18, 47, 31, 13)
        step(18, 18, 0, 0, 14)
    }.build()

    private suspend fun route(answer: Walk): Journey {
        val streets = StreetRequests(false) { request ->
            assertEquals(station, request.from.pos)
            assertTrue(request.to.exact)
            assertTrue(request.to.pos.withinMetres(join, .25))
            answer
        }
        return StationTransfers(mapOf("8507000" to "bern"), streets) { model }.refine(initial, options)
    }

    @Test fun stationStartReachesPlatformEightWithoutGoingOutsideAgain() = runBlocking {
        val journey = route(link())
        val access = journey.getLegs(0).walk
        assertEquals(297, access.distanceM)
        assertEquals(212, access.durationS)
        assertEquals(board - 30 - 212, journey.dep)
        assertEquals(journey.dep, access.dep)
        assertEquals(board - 30, access.arr)
        assertTrue(decodePath(access.geometry)[18].withinMetres(join, .25))
        val section = requireNotNull(model.stationSection(access))
        assertEquals("8", (section.to as StationPoint.Platform).ref)
        val start = section.from as StationPoint.Coordinate
        assertTrue(coord(start.latitude, start.longitude).withinMetres(join, .25))
        assertEquals(0.0, start.level)
    }

    @Test fun theApproachMustReachTheMeasuredPathOnItsActualFloor() = runBlocking {
        for (floor in listOf(Floor.getDefaultInstance(), Floor.newBuilder().setLevel(-1f).build())) {
            assertSame(initial, route(link().toBuilder().setLevels(18, floor).build()))
        }
    }
}
