package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import java.util.Base64
import kante.v1.Coord
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkPoint
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MapGeometryTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val eastbound = "_e_o~Z_o_|lC?_pR?_pR?_pR?_pR?_pR?_pR?_pR" // 8 points 0.001° apart
    private val start = coord(46.95, 7.44)
    private val finish = coord(46.95, 7.442)
    private val train = Line.newBuilder().setCategory("IC").setMode(Mode.MODE_RAIL).setName("IC61").build()

    private fun stop(name: String, point: Coord, skipped: Boolean = false) =
        StopCall.newBuilder()
            .setSkipped(skipped)
            .setQuay(
                Quay.newBuilder()
                    .setStationId("st:Parentch:1:sloid:7000")
                    .setStationName(name)
                    .setLabel("9")
                    .setNoun(QuayNoun.QUAY_NOUN_TRACK)
                    .setPos(point),
            )
            .build()

    private fun Shapes.route() = JSONObject(json).getJSONObject("route")

    private fun Shapes.record(name: String): ByteArray? =
        route().optString(name).takeIf { it.isNotEmpty() }?.let { Base64.getDecoder().decode(it) }

    @Test
    fun friendRidesExtendThePreviewBoundsWithoutExposingWalksOrAddingDuplicateStops() {
        val board = stop("Meet", start)
        val earlier = stop("Earlier", coord(47.0, 7.43))
        fun ride(from: StopCall) =
            Leg.newBuilder()
                .setRide(
                    RideLeg.newBuilder().setLine(train).setFrom(from).setTo(stop("Arrival", finish)),
                )
        val mine = Journey.newBuilder().addLegs(ride(board)).build()
        val friend =
            Journey.newBuilder()
                .addLegs(
                    Leg.newBuilder()
                        .setWalk(
                            Walk.newBuilder()
                                .setFrom(WalkPoint.newBuilder().setPos(coord(47.5, 7.42)))
                                .setTo(WalkPoint.newBuilder().setPos(earlier.quay.pos)),
                        ),
                )
                .addLegs(ride(earlier))
                .build()
        val input = RouteInput(mine, null, false, null, SignText(), friend = friend)
        val preview = routeShapes(input)
        assertEquals(friend, Journey.parseFrom(preview.record("friend")))
        assertEquals(mine, Journey.parseFrom(preview.record("journey")))
        assertEquals(47.0, preview.bounds.north, 1e-7)
        val original = routeShapes(input.copy(friend = null))
        assertNull(original.record("friend"))
        assertEquals(46.95, original.bounds.north, 1e-7)
    }

    @Test
    fun tripIsHandedOnWholeAndItsMatchedPathSetsTheBounds() {
        val origin = stop("Bern \"West\"\nβ", start)
        val trip =
            Trip.newBuilder()
                .setLine(train)
                .setPath("_e_o~Z_o_|lC_ibE_pR~hbE_pR")
                .addCalls(origin)
                .addCalls(stop("Skipped", coord(46.955, 7.441), true))
                .addCalls(stop("Arrival", finish))
                .build()
        val route = routeShapes(RouteInput(null, trip, false, null, SignText()))
        assertEquals(trip, Trip.parseFrom(route.record("trip")))
        assertNull(route.record("journey"))
        assertEquals(46.96, route.bounds.north, 1e-7)
        // (a stop it skips today is not looked at)
        val without = trip.toBuilder().setPath("").build()
        assertEquals(46.95, routeShapes(RouteInput(null, without, false, null, SignText())).bounds.north, 1e-7)
    }

    @Test
    fun absentGeometryFallsBackToStopsAndEnds() {
        val journey =
            Journey.newBuilder()
                .addLegs(
                    Leg.newBuilder()
                        .setRide(
                            RideLeg.newBuilder()
                                .setLine(train)
                                .setPath("!")
                                .setFrom(stop("From", start))
                                .setTo(stop("To", finish)),
                        ),
                )
                .addLegs(
                    Leg.newBuilder()
                        .setWalk(
                            Walk.newBuilder()
                                .setFrom(WalkPoint.newBuilder().setPos(finish))
                                .setTo(WalkPoint.newBuilder().setPos(start)),
                        ),
                )
                .build()
        val route = routeShapes(RouteInput(journey, null, true, 1, SignText()))
        assertEquals(7.44, route.bounds.west, 1e-7)
        assertEquals(7.442, route.bounds.east, 1e-7)
    }

    @Test
    fun invalidOrCoincidentGeometryNeverMovesTheFitToNullIsland() {
        val invalid = Coord.getDefaultInstance()
        val trails =
            trailShapes(
                listOf(
                    MapTrail(listOf(start, invalid), "#123456"),
                    MapTrail(listOf(start, start), "#123456"),
                    MapTrail(listOf(start, finish), "no color", dashed = true, lift = "closed"),
                    MapTrail(listOf(start, finish), "#ff0000"),
                ),
                dark = false,
            )
        val shapes = JSONArray(trails.json).let { all -> List(all.length(), all::getJSONObject) }
        assertEquals(listOf(true, false, false), shapes.map { it.has("dash") })
        assertEquals(listOf("closed", "", ""), shapes.map { it.optString("lift") })
        assertEquals("[1,0,0,1]", shapes[2].getJSONArray("stroke").toString())
        assertTrue(shapes[1].getInt("order") < shapes[2].getInt("order"))
        assertEquals(start.lonE7 / 1e7, trails.bounds.west, 1e-7)
    }
}
