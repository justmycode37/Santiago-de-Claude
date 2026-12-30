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
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkDoor
import kante.v1.WalkPoint
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import org.json.JSONObject
import org.junit.Assert.assertEquals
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

    private fun Shapes.features(kind: String? = null): List<JSONObject> {
        val array = JSONObject(json).getJSONArray("route")
        return List(array.length()) { array.getJSONObject(it) }
            .filter {
                kind == null || it.optString("kind") == kind
            }
    }

    private fun JSONObject.properties() = getJSONObject("properties")

    private fun JSONObject.points() = getJSONArray("path")

    private fun walkRoute(walk: Walk) =
        routeShapes(
            RouteInput(
                Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).build(),
                null,
                false,
                null,
                SignText(),
            ),
        )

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
        assertEquals(2, preview.features("friend").single().points().length())
        assertEquals(2, preview.features("ride").single().getJSONArray("calls").length())
        assertEquals(47.0, preview.bounds.north, 1e-7)
        val original = routeShapes(input.copy(friend = null))
        assertTrue(original.features("friend").isEmpty())
        assertEquals(46.95, original.bounds.north, 1e-7)
    }

    @Test
    fun ridePrefersMatchedPathAndOmitsSkippedStopDots() {
        val origin = stop("Bern \"West\"\nβ", start)
        val trip =
            Trip.newBuilder()
                .setLine(train)
                .setPath("_e_o~Z_o_|lC_ibE_pR~hbE_pR")
                .addCalls(origin)
                .addCalls(stop("Skipped", coord(46.955, 7.441), true))
                .addCalls(stop("Arrival", finish))
                .build()
        val route = routeShapes(RouteInput(null, trip, false, null, SignText(platform = "Gleis")))
        val line = route.features("ride").single().points()
        assertEquals(3, line.length())
        assertEquals(7.441, line.getJSONArray(1).getDouble(0), 1e-7)
        assertEquals(46.96, route.bounds.north, 1e-7)
        val calls = route.features("ride").single().getJSONArray("calls")
        assertEquals(2, calls.length())
        assertEquals(origin.quay.stationName, calls.getJSONObject(0).getString("name"))
        assertEquals("Gleis", calls.getJSONObject(0).getString("noun"))
        assertEquals("9", calls.getJSONObject(0).getString("platform"))
    }

    @Test
    fun absentGeometryFallsBackToStopsAndWalkingConnectorsStayDashed() {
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
        assertEquals(2, route.features("ride").single().points().length())
        assertTrue(route.features("walk").single().getBoolean("approx"))
    }

    @Test
    fun coveredRangesDoNotSwallowAdjacentUncoveredEdges() {
        val route =
            walkRoute(
                Walk.newBuilder()
                    .setGeometry(eastbound)
                    .setApproxStart(1)
                    .setApproxEnd(6)
                    .addCovered(Covered.newBuilder().setFrom(2).setTo(3).setKind(CoverKind.COVER_KIND_UNDERPASS))
                    .addCovered(Covered.newBuilder().setFrom(3).setTo(5).setKind(CoverKind.COVER_KIND_ARCADE))
                    .setDoor(WalkDoor.newBuilder().setPos(coord(46.95, 7.447)))
                    .build(),
            )
        val walk = route.features("walk").single()
        assertEquals(1, walk.getInt("approxStart"))
        assertEquals(6, walk.getInt("approxEnd"))
        assertEquals("[[2,3,true],[3,5,false]]", walk.getJSONArray("covered").toString())
        assertEquals(7.447, walk.getJSONArray("door").getDouble(0), 1e-7)
    }

    @Test
    fun belowStreetFloorsAffectBothSlopes() {
        val route =
            walkRoute(
                Walk.newBuilder()
                    .setGeometry(eastbound)
                    .addAllLevels(listOf(0, 0, -1, 0).map { Floor.newBuilder().setLevel(it.toFloat()).build() })
                    .addSteps(WalkStep.newBuilder().setFrom(1).setLevel(0f).setToLevel(-1f))
                    .build(),
            )
        val walk = route.features("walk").single()
        assertEquals(-1, walk.getJSONArray("levels").getInt(2))
        assertEquals(-1, walk.getJSONArray("changes").getJSONObject(0).getInt("to"))
    }

    private fun profile(knownLevel: Int) =
        StationProfile(
            StationFrame(7.44, 46.95),
            setOf("8507000"),
            mapOf(0.0 to 0.0, knownLevel.toDouble() to -5.0),
            listOf(FloorBox(-5.0, listOf(StationPoint(0.0, -50.0, -5.0), StationPoint(500.0, 50.0, -5.0)))),
        )

    private fun stationRoute(from: String, heights: List<Float?>, floors: List<StationProfile>): Shapes {
        val walk =
            Walk.newBuilder()
                .setGeometry(eastbound)
                .setFrom(WalkPoint.newBuilder().setQuay(Quay.newBuilder().setStationId(from)))
                .addAllLevels(heights.map { Floor.newBuilder().apply { if (it != null) setLevel(it) }.build() })
                .addSteps(WalkStep.newBuilder().setFrom(1).setTo(3).setKind(WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN))
        val journey = Journey.newBuilder().addLegs(Leg.newBuilder().setWalk(walk)).build()
        return routeShapes(RouteInput(journey, null, false, null, SignText(), floors))
    }

    @Test
    fun surveyedFloorsProjectTheExactWalkAndPreserveItsRouteFit() {
        val heights = listOf(0f, 0f, -0.5f, -1f, -1f, 0f, 0f, 0f)
        val route = stationRoute("st:Parentch:1:sloid:7000", heights, listOf(profile(-1)))
        val slope = route.walks.single()
        assertEquals(1, slope.begin)
        assertEquals(5, slope.end)
        assertEquals(-2.5f, slope.vertices[5], 0f)
        assertEquals(-5f, slope.vertices[8], 0f)
        assertTrue(slope.stairs.contentEquals(booleanArrayOf(true, true, false, false)))
        assertEquals("[[1,5]]", route.features("walk").single().getJSONArray("raised").toString())
        assertEquals(7.44, route.bounds.west, 1e-7)
        assertEquals(7.447, route.bounds.east, 1e-7)
    }

    @Test
    fun noExtrapolationAcrossMissingFloorsOrDifferentStations() {
        val heights = listOf(0f, -1f, -1f, 0f)
        val routes =
            listOf(
                stationRoute("8503000", heights, listOf(profile(-1))),
                stationRoute("8507000", heights, listOf(profile(-2))),
                stationRoute("8507000", listOf(null, -1f, -1f, 0f), listOf(profile(-1))),
                stationRoute("8507000", heights, emptyList()),
            )
        for (route in routes) {
            assertTrue(route.walks.isEmpty())
            assertEquals(-1, route.features("walk").single().getJSONArray("levels").getInt(1))
        }
    }

    @Test
    fun invalidOrCoincidentGeometryNeverMovesTheFitToNullIsland() {
        val invalid = Coord.getDefaultInstance()
        val trails =
            trailShapes(
                listOf(
                    MapTrail(listOf(start, invalid), "#123456"),
                    MapTrail(listOf(start, start), "#123456"),
                    MapTrail(listOf(start, finish), "no color", dashed = true),
                ),
            )
        val properties = JSONObject(trails.json).getJSONArray("features").getJSONObject(0).properties()
        assertTrue(properties.getBoolean("dashed"))
        assertEquals("#097568", properties.getString("color"))
        assertEquals(start.lonE7 / 1e7, trails.bounds.west, 1e-7)
    }
}
