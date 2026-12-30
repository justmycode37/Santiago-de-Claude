package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.SharedRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/**
 * A made-up area: a gondola from the base (7.000, 46.000) up to the top (7.000, 46.010), a long blue run and a short
 * red run down.
 */
private fun line(vararg p: Double, z: DoubleArray? = null): Line {
    val n = p.size / 2
    return Line(DoubleArray(n) { p[2 * it] }, DoubleArray(n) { p[2 * it + 1] }, z)
}

private fun skiArea(): Area =
    Area(
        Sport.SKI,
        "Testhorn",
        6.99,
        45.99,
        7.02,
        46.02,
        lifts = listOf(Lift("Testhorn-Express", "gondola", line(7.000, 46.000, 7.000, 46.010), 0, false, false)),
        tracks =
            listOf(
                Track("Blue 1", "1", 1, "", false, false, line(7.000, 46.010, 7.010, 46.005, 7.000, 46.0002)),
                Track("Red 2", "2", 2, "", false, false, line(7.000, 46.010, 7.000, 46.0002)),
            ),
        spots = listOf(Spot("Hütte", "restaurant", 7.0, 46.0052)),
    )

class SkiRouterTest {
    @get:Rule val rules = SharedRules.use()

    private val base = LngLat(7.000, 46.000)
    private val top = LngLat(7.000, 46.010)

    @Test
    fun valleyMeasuresOnlyRunsReachableByTheLiftsStillInService() {
        val area = skiArea()
        val open = SkiRouter.reach(area, listOf(0), emptySet()).single()
        assertEquals(area.gradedKm, open.km, 0.001)
        assertEquals(0.0, open.down, 0.001)
        assertEquals(0.0, SkiRouter.reach(area, listOf(0), setOf(0)).single().km, 0.001)
    }

    @Test
    fun skiingDownOffersTheQuickerRedRunOnlyWhenItIsAMinuteQuicker() {
        val options = SkiRouter.options(skiArea(), top, base, 25.0)
        assertEquals(2, options.size)
        assertEquals(1, options[0].hardest)
        assertEquals(2, options[1].hardest)
        assertTrue(options[1].s < options[0].s - 60)
        assertEquals("Blue 1", options[0].legs.first { it.kind == LegKind.TRACK }.name)
        assertEquals("Red 2", options[1].legs.first { it.kind == LegKind.TRACK }.name)
        // the way down by blue runs rides no lift: the gondola would take longer than skiing, and the options never get
        // worse
        assertTrue(options.all { it.m > 900 })
    }

    @Test
    fun theWayUpTakesTheLiftAtItsRideTimeAndWait() {
        val route = SkiRouter.route(skiArea(), base, top, SkiRouter.Prefs(25.0, 3))!!
        assertEquals(listOf(LegKind.LIFT), route.legs.map { it.kind })
        val metres = line(7.000, 46.000, 7.000, 46.010).lengthM()
        assertEquals(metres / 5.5 + 120, route.s, 1.0)
        // a lift's estimated wait replaces the 2 minutes, and a closed lift is left out: no way up on skis
        val noWait = SkiRouter.route(skiArea(), base, top, SkiRouter.Prefs(25.0, 3, doubleArrayOf(0.0)))!!
        assertEquals(metres / 5.5, noWait.s, 1.0)
        assertNull(
            SkiRouter.route(skiArea(), base, top, SkiRouter.Prefs(25.0, 3, doubleArrayOf(Double.POSITIVE_INFINITY))),
        )
    }

    @Test
    fun runsAreOneWayAndNeverClimbed() {
        // from the foot of the red run to the top, with no lift, there is no way: the run goes down only
        val noLift = Area(Sport.SKI, "x", 6.99, 45.99, 7.02, 46.02, emptyList(), skiArea().tracks, emptyList())
        assertNull(SkiRouter.route(noLift, base, top, SkiRouter.Prefs(25.0, 5)))
    }

    @Test
    fun aFasterSkierIsQuickerAndRedRunsAreSlowerThanBlue() {
        val slow = SkiRouter.route(skiArea(), top, base, SkiRouter.Prefs(15.0, 2))!!
        val fast = SkiRouter.route(skiArea(), top, base, SkiRouter.Prefs(40.0, 2))!!
        assertTrue(fast.s < slow.s)
        val red = skiArea().tracks[1].line.lengthM()
        // 90 % of the easy-run speed on a red run
        assertEquals(
            red / (25.0 / 3.6 * .9),
            SkiRouter.route(skiArea(), top, base, SkiRouter.Prefs(25.0, 2))!!
                .legs
                .filter { it.kind == LegKind.TRACK }
                .sumOf { it.s },
            5.0,
        )
    }

    @Test
    fun placesFarFromEveryRunAreNotRouted() {
        assertNull(SkiRouter.route(skiArea(), top, LngLat(7.015, 46.015), SkiRouter.Prefs()))
        assertNull(SkiRouter.route(skiArea(), LngLat(7.02, 46.02), base, SkiRouter.Prefs()))
    }

    @Test
    fun aRunWithNoDifficultyCountsAsRedAndAConnectionAsBlue() {
        val plain = Track("", "", -1, "", false, false, line(0.0, 0.0, 0.0, 0.001))
        val connection = Track("", "", -1, "", false, true, line(0.0, 0.0, 0.0, 0.001))
        assertEquals(2, SkiRouter.gradeOf(plain))
        assertEquals(1, SkiRouter.gradeOf(connection))
        assertFalse(SkiRouter.takes(plain, 1))
        assertTrue(SkiRouter.takes(connection, 1))
    }

    @Test
    fun theWalkBetweenARunAndALiftIsOneWalkAtATime() {
        // the run ends 23 m from the lift's base: joined by a walk, then the lift up
        val area =
            Area(
                Sport.SKI,
                "walk",
                6.99,
                45.99,
                7.02,
                46.02,
                lifts = listOf(Lift("L", "chair_lift", line(7.0003, 46.0, 7.0003, 46.012), 0, false, false)),
                tracks = listOf(Track("R", "", 1, "", false, false, line(7.0, 46.004, 7.0, 46.0))),
                spots = emptyList(),
            )
        val route = SkiRouter.route(area, LngLat(7.0, 46.004), LngLat(7.0003, 46.012), SkiRouter.Prefs(25.0, 2))!!
        assertEquals(listOf(LegKind.TRACK, LegKind.WALK, LegKind.LIFT), route.legs.map { it.kind })
        assertEquals(23.0, route.legs[1].m, 2.0)
        assertNotNull(route.points.firstOrNull())
    }
}

class MtbRouterTest {
    @get:Rule val rules = SharedRules.use()

    private val steady = MtbRouter.Prefs(16.0, 600.0, 2)

    @Test
    fun allGradeLimitsKeepTheOriginalParallelEdgeAndUnreachableVerticesStayUnreachable() {
        val tracks =
            listOf(3, 1, 1).map { grade ->
                Track("Line", "", grade, "track", true, false, line(7.0, 46.0, 7.0, 46.01))
            }
        val area = Area(Sport.BIKE, "Test", 7.0, 46.0, 7.0, 46.01, emptyList(), tracks, emptyList())
        val from = LngLat(7.0, 46.0)
        val to = LngLat(7.0, 46.01)
        val paths = sportPaths(area, from, to, listOf(0, 1, 3), 16.0, false, climb = 600.0)
        assertEquals(listOf(1, 1), paths.map { path -> path.edges.single { it.f >= 0 }.f })
        val times = timesTo(skiArea(), listOf(LngLat(10.0, 45.0)), to, SkiRouter.Prefs())
        assertEquals(listOf(Double.POSITIVE_INFINITY), times.toList())
    }

    @Test
    fun theSpeedModelMatchesTheDocumentedExamples() {
        // docs/mtb.md: Steady, 5 km at +8 % on gravel takes 44 min, 3 km of S2 at −12 % 12.5 min
        assertEquals(44.2, MtbRouter.segmentSeconds(5000.0, 400.0, 0, steady) / 60, .3)
        assertEquals(12.5, MtbRouter.segmentSeconds(3000.0, -360.0, 2, steady) / 60, .01)
        // faster riders, quicker; never slower than walking downhill
        assertTrue(
            MtbRouter.segmentSeconds(1000.0, 0.0, 1, MtbRouter.Prefs(22.0, 900.0)) <
                MtbRouter.segmentSeconds(1000.0, 0.0, 1, MtbRouter.Prefs(12.0, 400.0)),
        )
        assertTrue(MtbRouter.segmentSeconds(100.0, -40.0, 5, steady) <= 100.0 / MtbRouter.WALK_MS + 1e-9)
        // a climb steeper than the grade is ridden is pushed, at 60 % of the climbing rate
        val pushed = MtbRouter.segmentSeconds(100.0, 30.0, 3, steady)
        assertEquals(MtbRouter.pushSeconds(100.0, 30.0, steady), pushed, 1e-9)
        assertEquals(0.0, MtbRouter.segmentSeconds(0.0, 0.0, 0, steady), 0.0)
    }

    @Test
    fun heightsAreSmoothedOverFiftyMetres() {
        // 10 m vertices with whole-metre heights: a staircase of ±1 m becomes a smooth line
        val lon = DoubleArray(21) { 7.0 + it * 0.00013 }
        val lat = DoubleArray(21) { 46.0 }
        val z = DoubleArray(21) { 1000.0 + it + (if (it % 2 == 0) 0.4 else -0.4) }
        val smooth = MtbRouter.profile(Track("", "", 1, "path", false, false, Line(lon, lat, z)))
        for (i in 6..14) assertEquals(1000.0 + i, smooth[i], .15)
    }

    private fun bikeArea(): Area {
        // a bike lift from the base (7.000, 46.000, 1000 m) to the top (7.000, 46.010, 2000 m), an S1 trail down in
        // curves and
        // a shorter S3 trail down the fall line
        val s1 =
            Track(
                "Flow",
                "",
                1,
                "path",
                false,
                false,
                Line(
                    doubleArrayOf(7.000, 7.006, 7.006, 7.000),
                    doubleArrayOf(46.010, 46.007, 46.003, 46.000),
                    doubleArrayOf(2000.0, 1600.0, 1300.0, 1000.0),
                ),
            )
        val s3 =
            Track(
                "Steep",
                "",
                3,
                "path",
                false,
                false,
                Line(doubleArrayOf(7.0001, 7.0001), doubleArrayOf(46.010, 46.000), doubleArrayOf(2000.0, 1000.0)),
            )
        return Area(
            Sport.BIKE,
            "Bikehorn",
            6.99,
            45.99,
            7.02,
            46.02,
            lifts = listOf(Lift("Bikehorn-Bahn", "gondola", line(7.000, 46.000, 7.000, 46.010), 360, false, false)),
            tracks = listOf(s1, s3),
            spots = emptyList(),
        )
    }

    @Test
    fun theWayUpIsTheLiftAndTheWayDownTheEasiestTrailWithItsMetresDown() {
        val area = bikeArea()
        val base = LngLat(7.000, 46.000)
        val top = LngLat(7.000, 46.010)
        val up = MtbRouter.route(area, base, top, steady)!!
        assertEquals(listOf(LegKind.LIFT), up.legs.map { it.kind })
        assertEquals(360.0 + 240.0, up.s, 1.0)
        val down = MtbRouter.options(area, top, base, 16.0, 600.0, noLiftDown = true)
        assertTrue(down.isNotEmpty())
        val easy = down.first()
        assertEquals("Flow", easy.legs.first { it.kind == LegKind.TRACK }.name)
        assertEquals(1, easy.hardest)
        assertEquals(1000.0, easy.down, 60.0)
        assertTrue(easy.up < 60.0)
        // the steep S3 trail is offered only when at least a minute quicker, and then it takes S3
        for (r in down.drop(1)) assertTrue(r.hardest > easy.hardest && r.s < easy.s - 60)
        assertTrue(down.map { it.hardest }.toSet().size == down.size)
    }

    @Test
    fun noLiftDownKeepsGondolasFromBeingRiddenDown() {
        val area = bikeArea()
        val base = LngLat(7.000, 46.000)
        val top = LngLat(7.000, 46.010)
        val withLift = MtbRouter.route(area, top, base, MtbRouter.Prefs(16.0, 600.0, 1, noLiftDown = false))!!
        val without = MtbRouter.route(area, top, base, MtbRouter.Prefs(16.0, 600.0, 1, noLiftDown = true))!!
        assertTrue(withLift.s <= without.s)
        assertTrue(without.legs.none { it.kind == LegKind.LIFT })
    }

    @Test
    fun aTrailHarderThanTheOptionIsLeftOutAndUnratedRoadsAreRidden() {
        val area = bikeArea()
        val onlyS3 = Area(Sport.BIKE, "x", 6.99, 45.99, 7.02, 46.02, emptyList(), listOf(area.tracks[1]), emptyList())
        assertNull(
            MtbRouter.route(onlyS3, LngLat(7.0001, 46.010), LngLat(7.0001, 46.000), MtbRouter.Prefs(16.0, 600.0, 2)),
        )
        assertNotNull(
            MtbRouter.route(onlyS3, LngLat(7.0001, 46.010), LngLat(7.0001, 46.000), MtbRouter.Prefs(16.0, 600.0, 3)),
        )
        val road =
            Track("", "", -1, "track", false, false, line(7.0, 46.0, 7.0, 46.003, z = doubleArrayOf(1000.0, 1001.0)))
        assertEquals(0, MtbRouter.difficultyOf(road))
        assertEquals(1, MtbRouter.difficultyOf(Track("", "", -1, "path", false, false, road.line)))
    }

    @Test
    fun nearestOnFindsATrailPointOrALiftEndWithinReach() {
        val area = bikeArea()
        val hit = MtbRouter.nearestOn(area, 7.0002, 46.005)!!
        assertTrue(hit.first < 100)
        assertNull(MtbRouter.nearestOn(area, 7.1, 46.1))
    }

    @Test
    fun aTrailGoingOneWayIsNotRiddenBack() {
        val oneWay =
            Track(
                "Down",
                "",
                1,
                "path",
                true,
                false,
                Line(doubleArrayOf(7.0, 7.0), doubleArrayOf(46.01, 46.0), doubleArrayOf(2000.0, 1000.0)),
            )
        val area = Area(Sport.BIKE, "x", 6.99, 45.99, 7.02, 46.02, emptyList(), listOf(oneWay), emptyList())
        assertNotNull(MtbRouter.route(area, LngLat(7.0, 46.01), LngLat(7.0, 46.0), steady))
        // against the way the trail goes, up, the only way is pushing a trail with no lift: walking the whole 1.1 km is
        // not a route
        assertNull(MtbRouter.route(area, LngLat(7.0, 46.0), LngLat(7.0, 46.01), steady))
    }
}
