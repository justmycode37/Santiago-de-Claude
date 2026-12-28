package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.stations.route
import java.io.File
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

/**
 * Public Bern search point and IC 1 boarding call observed on 16 December 2026. Classic's StationRoute and Kante
 * PlanWalk give 194 m inside and 103 m to reach that path.
 */
class BernAccessTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val station = coord(46.9488311, 7.4391285)
    private val join = coord(46.9488998, 7.4390196)
    private val platform =
        Quay.newBuilder()
            .setId("ch:1:sloid:7000:4:8")
            .setStationId("st:Parentch:1:sloid:7000")
            .setStationName("Bern")
            .setLabel("8")
            .setPos(coord(46.9486417, 7.4367793))
            .setLevel(0f)
            .build()
    private val options =
        PlanOptions.newBuilder().setWalkSpeed(1.528f).setStairs(Stairs.STAIRS_AVOID).setEscalators(true).build()
    private val board = 1_797_438_696
    private val initial =
        trip(
            "Bern IC 1",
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
        val file =
            generateSequence(File("").absoluteFile) { it.parentFile }
                .map { File(it, "data/stations3d/bern.js") }
                .first { it.isFile }
        Station3D.parseModel(StationScript.parse(file.readText()))
    }

    // Recorded public path for the street part. Omit names and changing timetable fields.
    private fun link(): Walk =
        Walk.newBuilder()
            .apply {
                setFrom(WalkPoint.newBuilder().setPos(station))
                setTo(WalkPoint.newBuilder().setPos(join))
                setGeometry(
                    """ohhn~Zsln{lCkAvDwVhk@QdKzExLqEpEj\ly@fYllAlkAxvCY\kDbEiFeMax@umBwIySkBqE}Kek@aIua@cWik@cRcb@""",
                )
                setDistanceM(103).setDurationS(68).setStepFree(true)
                setNetwork(Range.newBuilder().setFrom(0).setTo(18))
                repeat(19) { addLevels(Floor.newBuilder().setLevel(if (it < 8) -1f else 0f)) }
                fun step(a: Int, b: Int, metres: Int, seconds: Int, kind: Int) {
                    addSteps(
                        WalkStep.newBuilder().setFrom(a).setTo(b).setDistM(metres).setDurS(seconds).setKindValue(kind),
                    )
                }
                step(0, 0, 0, 0, 1)
                step(0, 5, 13, 8, 2)
                step(5, 8, 42, 28, 9)
                step(8, 18, 47, 31, 13)
                step(18, 18, 0, 0, 14)
            }
            .build()

    private suspend fun route(answer: Walk): Journey {
        val streets =
            StreetRequests(false) { request ->
                assertEquals(station, request.from.pos)
                assertTrue(request.to.exact)
                assertTrue(request.to.pos.withinMetres(join, .25))
                answer
            }
        return StationTransfers(mapOf("8507000" to "bern"), streets) { model }.refine(initial, options)
    }

    @Test
    fun stationStartReachesPlatformEightWithoutGoingOutsideAgain() = runBlocking {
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

    @Test
    fun theApproachMustReachTheMeasuredPathOnItsActualFloor() = runBlocking {
        for (floor in listOf(Floor.getDefaultInstance(), Floor.newBuilder().setLevel(-1f).build())) {
            assertSame(initial, route(link().toBuilder().setLevels(18, floor).build()))
        }
    }

    private val platformTwo =
        Quay.newBuilder()
            .setId("ch:1:sloid:7000:1:2")
            .setStationId("st:Parentch:1:sloid:7000")
            .setStationName("Bern")
            .setLabel("2")
            .setPos(coord(46.9483600, 7.4375410))
            .setLevel(0f)
            .build()

    private fun bernNode(index: Int): Coord {
        val (lat, lon) = model.toLatLng(model.graph.nodes[index].xy)
        return coord(lat, lon)
    }

    private fun platformTwoApproachToJoin(stepFree: Boolean): Walk {
        val pts =
            if (stepFree) {
                listOf(station, bernNode(907), bernNode(908), bernNode(910), join)
            } else {
                listOf(station, bernNode(215), bernNode(216), join)
            }
        return Walk.newBuilder()
            .apply {
                setFrom(WalkPoint.newBuilder().setPos(station))
                setTo(WalkPoint.newBuilder().setPos(join))
                setGeometry(encodePath(pts))
                setDistanceM(if (stepFree) 98 else 38).setDurationS(if (stepFree) 75 else 34)
                setStepFree(stepFree)
                if (!stepFree) setStairsUp(30)
                setNetwork(Range.newBuilder().setFrom(0).setTo(pts.lastIndex))
                for ((i, _) in pts.withIndex()) {
                    val lv =
                        when {
                            !stepFree -> if (i < 2) -1f else 0f
                            i < 2 -> -1f
                            i == 2 -> -0.79f
                            else -> 0f
                        }
                    addLevels(Floor.newBuilder().setLevel(lv))
                }
                addSteps(WalkStep.newBuilder().setFrom(0).setTo(0).setKind(WalkStepKind.WALK_STEP_KIND_DEPART))
                addSteps(
                    WalkStep.newBuilder()
                        .setFrom(0)
                        .setTo(1)
                        .setDistM(13)
                        .setDurS(10)
                        .setKind(WalkStepKind.WALK_STEP_KIND_WALK),
                )
                if (stepFree) {
                    addSteps(
                        WalkStep.newBuilder()
                            .setFrom(1)
                            .setTo(3)
                            .setDistM(42)
                            .setDurS(32)
                            .setKind(WalkStepKind.WALK_STEP_KIND_RAMP_UP),
                    )
                    addSteps(
                        WalkStep.newBuilder()
                            .setFrom(3)
                            .setTo(4)
                            .setDistM(43)
                            .setDurS(33)
                            .setKind(WalkStepKind.WALK_STEP_KIND_WALK),
                    )
                } else {
                    addSteps(
                        WalkStep.newBuilder()
                            .setFrom(1)
                            .setTo(2)
                            .setDistM(9)
                            .setDurS(12)
                            .setKind(WalkStepKind.WALK_STEP_KIND_STAIRS_UP),
                    )
                    addSteps(
                        WalkStep.newBuilder()
                            .setFrom(2)
                            .setTo(3)
                            .setDistM(16)
                            .setDurS(12)
                            .setKind(WalkStepKind.WALK_STEP_KIND_WALK),
                    )
                }
                addSteps(
                    WalkStep.newBuilder()
                        .setFrom(pts.lastIndex)
                        .setTo(pts.lastIndex)
                        .setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE),
                )
            }
            .build()
    }

    private suspend fun routePlatformTwo(stepFree: Boolean): Walk {
        val opts =
            if (stepFree) {
                PlanOptions.newBuilder().setStairs(Stairs.STAIRS_NEVER).setEscalators(false).build()
            } else {
                PlanOptions.getDefaultInstance()
            }
        val trip =
            trip(
                "Bern IC 1 Pl 2",
                walk(board - 90 - T, 60, WalkKind.WALK_KIND_ACCESS) {
                    setFrom(WalkPoint.newBuilder().setPos(station))
                    setTo(WalkPoint.newBuilder().setQuay(platformTwo).setPos(platformTwo.pos))
                    addLevels(Floor.newBuilder().setLevel(-1f))
                    setDistanceM(39)
                },
                ride("IC 1", board - T, board + 3300 - T) {
                    setFrom(from.toBuilder().setQuay(platformTwo))
                },
            )
        val streets = StreetRequests(false) { platformTwoApproachToJoin(stepFree) }
        return StationTransfers(mapOf("8507000" to "bern"), streets) { model }.refine(trip, opts).getLegs(0).walk
    }

    @Test
    fun platformTwoWalkDoesNotOpenTinySameFloorStubAtJoin() = runBlocking {
        val access = routePlatformTwo(stepFree = false)
        assertEquals(6, access.stepsCount)
        assertEquals(30, access.stairsUp)
        val section = requireNotNull(model.stationSection(access))
        assertEquals(StationPoint.Platform("2", "8507000"), section.to)
        val start = section.from as StationPoint.Coordinate
        assertEquals(-1.0, start.level)
        assertTrue(coord(start.latitude, start.longitude).withinMetres(station, .5))
        assertFalse(coord(start.latitude, start.longitude).withinMetres(join, 2.0))
        val route =
            requireNotNull(
                StationRouter.route(
                    model,
                    StationRouter.Endpoint.Position(model.toLocal(start.latitude, start.longitude), start.level),
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "2")),
                    StationRouter.Prefs(day = "2026-12-16"),
                ),
            )
        assertFalse(route.same)
        assertEquals(-1.0, route.points.first().level, .01)
        assertEquals(0.0, route.points.last().level, .01)
        assertTrue(route.length >= 20)
        assertTrue(route.seconds >= 15)
    }

    @Test
    fun platformTwoStepFreeWalkPreservesAccessibilityIntent() = runBlocking {
        val access = routePlatformTwo(stepFree = true)
        val section = requireNotNull(model.stationSection(access))
        val start = section.from as StationPoint.Coordinate
        assertEquals(-1.0, start.level)
        val route =
            requireNotNull(
                StationRouter.route(
                    model,
                    StationRouter.Endpoint.Position(model.toLocal(start.latitude, start.longitude), start.level),
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "2")),
                    StationRouter.Prefs(stepFree = true, day = "2026-12-16"),
                ),
            )
        assertTrue(route.relaxed.isEmpty())
        assertEquals(-1.0, route.points.first().level, .01)
        assertEquals(0.0, route.points.last().level, .01)
        assertTrue(route.steps.none { it.kind == StationRouter.StepKind.STAIRS })
        assertTrue(route.length >= 40)
    }

    @Test
    fun platformTwoWithoutKnownStartFloorOrAlreadyOnPlatformReturnsNull() = runBlocking {
        val access = routePlatformTwo(stepFree = false)
        val noFloor = access.toBuilder().setLevels(0, Floor.getDefaultInstance()).build()
        assertNull(model.stationSection(noFloor))

        val alreadyOnPlatform =
            Walk.newBuilder()
                .setKind(WalkKind.WALK_KIND_ACCESS)
                .setDep(board - 30)
                .setDistanceM(1)
                .setDurationS(1)
                .setStepFree(true)
                .setFrom(WalkPoint.newBuilder().setPos(join))
                .setTo(WalkPoint.newBuilder().setQuay(platformTwo).setPos(platformTwo.pos))
                .setGeometry(encodePath(listOf(join, bernNode(2238))))
                .setNetwork(Range.newBuilder().setFrom(0).setTo(1))
                .addLevels(Floor.newBuilder().setLevel(0f))
                .addLevels(Floor.newBuilder().setLevel(0f))
                .build()
        assertNull(model.stationSection(alreadyOnPlatform))
    }
}
