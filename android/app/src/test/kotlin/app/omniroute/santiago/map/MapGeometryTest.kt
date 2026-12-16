package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.CoverKind
import kante.v1.Covered
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkDoor
import kante.v1.WalkPoint
import kante.v1.WalkStep
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MapGeometryTest {
    private val eastbound = "_e_o~Z_o_|lC?_pR?_pR?_pR?_pR?_pR?_pR?_pR" // 8 points 0.001° apart
    private val start = coord(46.95, 7.44)
    private val finish = coord(46.95, 7.442)
    private val train = Line.newBuilder().setCategory("IC").setMode(Mode.MODE_RAIL).setName("IC61").build()

    private fun stop(name: String, point: Coord, skipped: Boolean = false) = StopCall.newBuilder()
        .setSkipped(skipped).setQuay(Quay.newBuilder().setStationId("st:Parentch:1:sloid:7000")
            .setStationName(name).setLabel("9").setNoun(QuayNoun.QUAY_NOUN_TRACK).setPos(point)).build()

    private fun Shapes.features(kind: String? = null): List<JSONObject> {
        val array = JSONObject(json).getJSONArray("features")
        return List(array.length()) { array.getJSONObject(it) }.filter {
            kind == null || it.properties().optString("kind") == kind
        }
    }

    private fun JSONObject.properties() = getJSONObject("properties")
    private fun JSONObject.points() = getJSONObject("geometry").getJSONArray("coordinates")
    private fun walkRoute(walk: Walk) = routeShapes(RouteInput(
        Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).build(), null, false, null, SignText(),
    ))

    @Test fun ridePrefersMatchedPathAndOmitsSkippedStopDots() {
        val origin = stop("Bern \"West\"\nβ", start)
        val trip = Trip.newBuilder().setLine(train).setPath("_e_o~Z_o_|lC_ibE_pR~hbE_pR")
            .addCalls(origin).addCalls(stop("Skipped", coord(46.955, 7.441), true))
            .addCalls(stop("Arrival", finish)).build()
        val route = routeShapes(RouteInput(null, trip, false, null, SignText(platform = "Gleis")))
        val line = route.features("ride").single().points()
        assertEquals(3, line.length())
        assertEquals(7.441, line.getJSONArray(1).getDouble(0), 1e-7)
        assertEquals(46.96, route.bounds.north, 1e-7)
        assertEquals(2, route.features("stop").size)
        assertEquals(origin.quay.stationName, route.features("stop").first().properties().getString("name"))
        assertEquals("Gleis 9", route.features("sign").single().properties().getString("label"))
    }

    @Test fun absentGeometryFallsBackToStopsAndWalkingConnectorsStayDashed() {
        val journey = Journey.newBuilder()
            .addLegs(Leg.newBuilder().setRide(RideLeg.newBuilder().setLine(train).setPath("!")
                .setFrom(stop("From", start)).setTo(stop("To", finish))))
            .addLegs(Leg.newBuilder().setWalk(Walk.newBuilder().setFrom(WalkPoint.newBuilder().setPos(finish))
                .setTo(WalkPoint.newBuilder().setPos(start))))
            .build()
        val route = routeShapes(RouteInput(journey, null, true, 1, SignText()))
        assertEquals(2, route.features("ride").single().points().length())
        assertEquals(0.35, route.features("ride").single().properties().getDouble("opacity"), 0.0)
        assertEquals(1, route.features("guess").size)
        assertTrue(route.features("walk").isEmpty())
    }

    @Test fun coveredRangesDoNotSwallowAdjacentUncoveredEdges() {
        val route = walkRoute(Walk.newBuilder().setGeometry(eastbound).setApproxStart(1).setApproxEnd(6)
            .addCovered(Covered.newBuilder().setFrom(2).setTo(3).setKind(CoverKind.COVER_KIND_UNDERPASS))
            .addCovered(Covered.newBuilder().setFrom(3).setTo(5).setKind(CoverKind.COVER_KIND_ARCADE))
            .setDoor(WalkDoor.newBuilder().setPos(coord(46.95, 7.447))).build())
        assertEquals(2, route.features("guess").size)
        assertEquals(2, route.features("portal").size)
        val below = route.features("underpass").single().points()
        assertEquals(2, below.length())
        assertEquals(7.442, below.getJSONArray(0).getDouble(0), 1e-7)
        assertEquals(7.443, below.getJSONArray(1).getDouble(0), 1e-7)
        assertEquals(3, route.features("covered").single().points().length())
        assertEquals(1, route.features("door").size)
    }

    @Test fun belowStreetFloorsAffectBothSlopes() {
        val route = walkRoute(Walk.newBuilder().setGeometry(eastbound)
            .addAllLevels(listOf(0, 0, -1, 0).map { Floor.newBuilder().setLevel(it.toFloat()).build() })
            .addSteps(WalkStep.newBuilder().setFrom(1).setLevel(0f).setToLevel(-1f)).build())
        assertEquals(3, route.features("underpass").single().points().length())
        assertEquals("↓ -1", route.features("level").single().properties().getString("label"))
    }

    @Test fun invalidOrCoincidentGeometryNeverMovesTheFitToNullIsland() {
        val invalid = Coord.getDefaultInstance()
        val places = listOf(Place.getDefaultInstance(), Place.newBuilder().setName("1").setPos(finish).build())
        val pins = placeShapes(places)
        assertEquals(1, pins.features().single().properties().getInt("index"))
        assertEquals(finish, pins.bounds.center)
        val trails = trailShapes(listOf(
            MapTrail(listOf(start, invalid), "#123456"),
            MapTrail(listOf(start, start), "#123456"),
            MapTrail(listOf(start, finish), "no color", dashed = true),
        ))
        val properties = trails.features().single().properties()
        assertTrue(properties.getBoolean("dashed"))
        assertEquals("#097568", properties.getString("color"))
        assertEquals(start.lonE7 / 1e7, trails.bounds.west, 1e-7)
    }
}
