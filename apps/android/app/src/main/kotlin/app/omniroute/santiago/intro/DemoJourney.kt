package app.omniroute.santiago.intro

import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kotlin.math.roundToInt

/**
 * The demo's journey as the app's own journey, so the map draws it the way it draws every journey: the walks, tram 9 in
 * its colour, its two stops and the platform sign. Built from [DemoRoute] only: no timetable request. Times are a fixed
 * morning (they are not shown).
 */
internal object DemoJourney {
    private const val DEP = 8 * 3600 + 2 * 60

    val line: Line =
        Line.newBuilder()
            .setName(DemoRoute.LINE)
            .setCategory("T")
            .setMode(Mode.MODE_TRAM)
            .setOperator(DemoRoute.OPERATOR)
            .build()

    val journey: Journey by lazy { build() }

    private fun quay(name: String, at: P) =
        Quay.newBuilder().setStationName(name).setLabel(DemoRoute.PLATFORM).setPos(DemoRoute.coordOf(at)).build()

    private fun walk(kind: WalkKind, path: Path, from: String, to: String, dep: Int): Walk {
        val seconds = (path.total / DemoScript.WALK_MS).roundToInt()
        return Walk.newBuilder()
            .setKind(kind)
            .setFrom(WalkPoint.newBuilder().setName(from).setPos(DemoRoute.coordOf(path.at(0.0))).build())
            .setTo(WalkPoint.newBuilder().setName(to).setPos(DemoRoute.coordOf(path.at(path.total))).build())
            .setDep(dep)
            .setArr(dep + seconds)
            .setDurationS(seconds)
            .setDistanceM(path.total.roundToInt())
            .setStepFree(true)
            .setGeometry(encodePath(path.points.map(DemoRoute::coordOf)))
            .build()
    }

    private fun build(): Journey {
        val route = DemoRoute
        val first = walk(WalkKind.WALK_KIND_ACCESS, route.WALK_1, route.FROM, route.FROM, DEP)
        val board = first.arr + 60
        val alight = board + 120
        val ride =
            RideLeg.newBuilder()
                .setLine(line)
                .setTripId("intro-demo")
                .setServiceDate("2026-11-23")
                .setFrom(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setQuay(quay(route.FROM, route.TRACK.at(route.S0)))
                        .setDep(board)
                        .build(),
                )
                .setTo(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setQuay(quay(route.TO, route.TRACK.at(route.S1)))
                        .setArr(alight)
                        .build(),
                )
                .setGeometry(encodePath(route.ridePoints().map(DemoRoute::coordOf)))
                .build()
        val last = walk(WalkKind.WALK_KIND_EGRESS, route.WALK_3, route.TO, "Bern", alight + 30)
        return Journey.newBuilder()
            .setId("intro-demo")
            .setDep(DEP)
            .setArr(last.arr)
            .setDurationS(last.arr - DEP)
            .setTransfers(0)
            .setWalkS(first.durationS + last.durationS)
            .setWalkM(first.distanceM + last.distanceM)
            .addLegs(Leg.newBuilder().setWalk(first).build())
            .addLegs(Leg.newBuilder().setRide(ride).build())
            .addLegs(Leg.newBuilder().setWalk(last).build())
            .build()
    }
}
