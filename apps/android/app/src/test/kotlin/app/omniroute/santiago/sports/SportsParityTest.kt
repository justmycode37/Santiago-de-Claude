package app.omniroute.santiago.sports

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * The repository's own data (data/ski/, data/mtb/, as tools/build_ski.py and build_mtb.py write them); null when not
 * there.
 */
private fun realFile(path: String): File? {
    var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
    while (dir != null) {
        val f = File(dir, "data/$path")
        if (f.isFile) return f
        dir = dir.parentFile
    }
    return null
}

private fun real(path: String): String {
    val f = realFile(path)
    assumeTrue("$path is not in this checkout", f != null)
    if (System.getProperty("sports.real.log") != null) println("real data: $f")
    return f!!.readText()
}

private fun ln(vararg p: Double): Line {
    val n = p.size / 2
    return Line(DoubleArray(n) { p[2 * it] }, DoubleArray(n) { p[2 * it + 1] })
}

class PisteMapTest {
    @Test
    fun theRealMapsParseAndPutAPointOfSaasFeeOnItsMap() {
        val maps = parsePisteMaps(real("ski/maps.json"))
        assertTrue(maps.size > 50)
        val saas = maps["saas-fee"]!!.first()
        assertTrue(saas.placed)
        // exact at a control point
        val c = saas.points[0]
        val xy = PisteMapMath.pixel(saas, LngLat(c[0], c[1]))
        assertEquals(c[2], xy[0], 0.5)
        assertEquals(c[3], xy[1], 0.5)
        // the valley station of the Alpin Express is on it; Zurich is not
        assertNotNull(PisteMapMath.onMap(saas, LngLat(7.92817, 46.10606)))
        assertNull(PisteMapMath.onMap(saas, LngLat(8.54, 47.37)))
        // picked for a point in Saas-Fee; no position: the area's first map
        assertEquals("saas-fee", PisteMapMath.pick(maps, listOf("saas-fee"), LngLat(7.92817, 46.10606))!!.first)
        assertEquals(saas, PisteMapMath.pick(maps, listOf("saas-fee"), null)!!.second)
        // every address kept is https, and the old link reader still gives them
        assertTrue(maps.values.flatten().all { it.url.startsWith("https://") })
        assertEquals(saas.url, parsePisteMapLinks(real("ski/maps.json"))["saas-fee"]!!.first())
    }

    @Test
    fun pointsInALineHaveNoFit() {
        val m =
            PisteMap(
                "https://x/y.png",
                100.0,
                100.0,
                listOf(
                    doubleArrayOf(7.0, 46.0, 0.0, 0.0),
                    doubleArrayOf(7.0, 46.0, 0.0, 0.0),
                    doubleArrayOf(7.0, 46.0, 0.0, 0.0),
                ),
            )
        assertTrue(PisteMapMath.pixel(m, LngLat(7.0, 46.0))[0].isNaN())
        assertNull(PisteMapMath.onMap(m, LngLat(7.0, 46.0)))
        assertFalse(PisteMap("https://x", 0.0, 0.0, emptyList()).placed)
    }
}

class SkiDownThereTest {
    @get:org.junit.Rule val sportRules = app.omniroute.santiago.kante.SharedRules.use()

    private val saas by lazy { parseArea(Sport.SKI, real("ski/saas-fee.json"))!! }
    private val felskinnTop = LngLat(7.91612, 46.06893)
    private val village = LngLat(7.92817, 46.10606)

    @Test
    fun skiingDownSaasFeeRidesNoLiftDownAndTheTimesAgreeWithTheRouter() {
        val down = SkiRouter.options(saas, felskinnTop, village, 25.0, skisDown = true)
        assertTrue(down.isNotEmpty())
        val r = down.last()
        assertTrue(
            r.legs.none {
                it.kind == LegKind.LIFT &&
                    it.what in SkiRouter.RIDE_DOWN &&
                    it.points.first().lat > it.points.last().lat
            },
        )
        assertEquals(LegKind.TRACK, r.legs.last { it.kind != LegKind.WALK }.kind)
        // the search back from the end gives the same quickest time as the router from each start
        val prefs = SkiRouter.Prefs(25.0, 5)
        val t = SkiRouter.times(saas, listOf(felskinnTop), village, prefs)[0]
        assertEquals(SkiRouter.route(saas, felskinnTop, village, prefs)!!.s, t, 1.0)
    }

    @Test
    fun theTopStationsToSkiOnFromAreTheQuickestAndOnceEach() {
        val st = SkiRouter.stations(saas, village, SkiRouter.Prefs(25.0, 5), 3)
        assertTrue(st.isNotEmpty() && st.size <= 3)
        assertTrue(st.zipWithNext().all { (a, b) -> a.s <= b.s })
        for (i in st.indices) for (j in i + 1 until st.size) assertTrue(
            distM(st[i].at, st[j].at) >= 100.0,
        )
        assertTrue(SkiRouter.onSlopes(saas, village))
        assertFalse(SkiRouter.onSlopes(saas, LngLat(8.54, 47.37)))
    }

    @Test
    fun skiDownFindsTheValleyStopOfTheJourneysAndTheWayThere() = runBlocking {
        val info = AreaInfo("saas-fee", "Saas Fee", saas.west, saas.south, saas.east, saas.north)
        val journeys =
            listOf(
                listOf(
                    SportsTrips.Part(walk = true, seconds = 120.0),
                    SportsTrips.Part(false, cable = true, toName = "Saas-Fee, Felskinn", toAt = LngLat(7.92, 46.0998)),
                    SportsTrips.Part(false, cable = true, toName = "Saas-Fee, Talstation", toAt = village),
                    SportsTrips.Part(false, toName = "Visp", toAt = LngLat(7.88, 46.29)),
                ),
            )
        assertEquals("Saas-Fee, Talstation", SportsTrips.valleyStop(journeys)!!.name)
        val d = SportsTrips.down(Sport.SKI, listOf(info), { saas }, felskinnTop, LngLat(7.88, 46.29), journeys, 25.0)!!
        assertEquals(village, d.valley.at)
        assertTrue(d.s >= d.moving + SportsTrips.SKI_DOWN_BUFFER_S && d.s % 60 == 0.0)
        // to a place in the area itself: no Ski down
        assertNull(SportsTrips.down(Sport.SKI, listOf(info), { saas }, felskinnTop, village, journeys, 25.0))
        // Ski there from Visp to the top of the Felskinn: tops to plan journeys to, unless the journeys end with a
        // short walk
        val tops =
            SportsTrips.there(
                Sport.SKI,
                listOf(info),
                { saas },
                LngLat(7.88, 46.29),
                LngLat(7.9145, 46.0700),
                1200.0,
                25.0,
            )
        assertTrue(tops.isNotEmpty())
        assertTrue(
            SportsTrips.there(
                    Sport.SKI,
                    listOf(info),
                    { saas },
                    LngLat(7.88, 46.29),
                    LngLat(7.9145, 46.0700),
                    60.0,
                    25.0,
                )
                .isEmpty(),
        )
    }

    @Test
    fun theQuickestTopWinsOnlyWhenAMinuteBeforeTheDirectJourneys() {
        val info = AreaInfo("a", "A", 7.0, 46.0, 7.1, 46.1)
        val tops =
            listOf(
                SportsTrips.Top(info, LngLat(7.0, 46.0), 300.0, 420.0),
                SportsTrips.Top(info, LngLat(7.05, 46.05), 100.0, 240.0),
            )
        val byTop =
            listOf(
                listOf(SportsTrips.Arrival(1_000_000, LngLat(7.0, 46.0))),
                listOf(
                    SportsTrips.Arrival(1_100_000, LngLat(7.05, 46.05)),
                    SportsTrips.Arrival(900_000, LngLat(8.0, 47.0)),
                ),
            )
        val b = SportsTrips.bestThere(tops, byTop, 2_000_000)!!
        assertEquals(1_100_000 + 240_000L, b.arriveMs)
        assertEquals(1, tops.indexOf(b.top))
        assertEquals(0, b.journey)
        assertNull(SportsTrips.bestThere(tops, byTop, 1_390_000))
        assertEquals(180_000L, SportsTrips.downAt(null, 0, 179.0))
        assertEquals(240_000L, SportsTrips.downAt(30_000L, 0, 179.0))
        assertTrue(
            SportsTrips.skiSeason(
                java.time.ZonedDateTime.of(2026, 12, 16, 12, 0, 0, 0, java.time.ZoneId.of("Europe/Zurich"))
                    .toInstant()
                    .toEpochMilli(),
            ),
        )
        assertFalse(
            SportsTrips.skiSeason(
                java.time.ZonedDateTime.of(2026, 7, 1, 12, 0, 0, 0, java.time.ZoneId.of("Europe/Zurich"))
                    .toInstant()
                    .toEpochMilli(),
            ),
        )
    }

    @Test
    fun bikeTopsAreLiftsThatCarryBikesForSure() {
        val a =
            Area(
                Sport.BIKE,
                "B",
                6.99,
                45.99,
                7.02,
                46.02,
                listOf(
                    Lift("G", "gondola", ln(7.0, 46.0, 7.0, 46.01), 0, false, false),
                    Lift("U", "gondola", ln(7.01, 46.0, 7.01, 46.01), 0, false, true),
                    Lift("C", "chair_lift", ln(7.015, 46.0, 7.015, 46.01), 0, false, false),
                ),
                emptyList(),
                emptyList(),
            )
        assertEquals(listOf(LngLat(7.0, 46.01)), MtbRouter.stations(a))
    }
}

class OverlapTest {
    @get:org.junit.Rule val sportRules = app.omniroute.santiago.kante.SharedRules.use()

    private val a = AreaInfo("a", "A", 6.99, 45.99, 7.02, 46.02)
    private val b = AreaInfo("b", "B", 7.00, 46.00, 7.05, 46.05)

    @Test
    fun theRealAreasOverlapSomewhereAndBothHoldTheIntersection() {
        val list = parseAreaList(real("ski/areas.json"))
        var found = false
        loop@ for (x in list) for (y in list) {
            if (x.id >= y.id) continue
            val w = maxOf(x.west, y.west)
            val e = minOf(x.east, y.east)
            val s = maxOf(x.south, y.south)
            val n = minOf(x.north, y.north)
            if (w < e && s < n) {
                val held = areasHolding(list, LngLat((w + e) / 2, (s + n) / 2)).map { it.id }
                assertTrue(x.id in held && y.id in held)
                found = true
                break@loop
            }
        }
        assertTrue(found)
    }

    @Test
    fun aPickedStartIsTriedOnlyInTheAreasHoldingIt() {
        val start = Endpoint("s", LngLat(7.04, 46.04))
        val tried = ArrayList<String>()
        val p =
            pickArea(listOf(a, b), emptyList(), start, null) { x, _ ->
                tried.add(x.id)
                if (x.id == "b") listOf(1) else emptyList()
            }!!
        assertEquals(listOf("b"), tried)
        assertEquals("b", p.area.id)
        // you: the areas holding you first, then the others (which find no start: no options)
        val q =
            pickArea(listOf(a, b), emptyList(), null, LngLat(6.995, 45.995)) { x, _ ->
                if (x.id == "a") listOf(1) else emptyList()
            }!!
        assertEquals("a", q.area.id)
        assertTrue(q.from!!.you)
        // the area holding the start failed to load: the files are to blame, not the runs
        assertNull(pickArea(listOf(a), listOf(b), start, null) { _, _ -> emptyList<Int>() })
        val (near, lost) = loadedThere(listOf(a, b), { it.id == "a" }, listOf(b, a), b)
        assertEquals(listOf(a), near)
        assertEquals(listOf(b), lost)
        assertEquals(StartOn(outside = true, on = false), startOn(listOf(a), LngLat(8.0, 47.0), null, null))
    }

    @Test
    fun theControllerRoutesInTheOverlappingAreaThatHasTheWay() {
        // area A has only a lift; area B, overlapping it, has the run down from that lift's top to the end
        val listJson =
            """[{"id":"a","n":"A","b":[6.99,45.99,7.02,46.02]},{"id":"b","n":"B","b":[7.0,46.0,7.05,46.05]}]"""
        val aJson =
            """{"n":"A","b":[6.99,45.99,7.02,46.02],"lifts":[{"n":"Up","k":"chair_lift","c":[[7.0,45.995],[7.0,46.0]]}],"pistes":[],"places":[]}"""
        val bJson =
            """{"n":"B","b":[7.0,46.0,7.05,46.05],"lifts":[],"pistes":[{"n":"Long","d":"easy","c":[[7.012,46.012],[7.03,46.03]]}],"places":[]}"""
        val files = mapOf("ski/areas.json" to listJson, "ski/a.json" to aJson, "ski/b.json" to bJson)
        val repo = SportsRepository(SportsSource { files[it] })
        val c =
            SportsController(
                Sport.SKI,
                repo,
                SportsStore(null),
                CoroutineScope(SupervisorJob() + Dispatchers.Default),
                null,
            )
        runBlocking {
            withTimeout(5000) { while (c.indexState != Load.READY) delay(5) }
            c.openArea(c.areas[0])
            withTimeout(5000) { while (c.area == null) delay(5) }
            c.beginRoute(
                to = Endpoint("End", LngLat(7.03, 46.03), areaId = "a"),
                from = Endpoint("Top", LngLat(7.012, 46.012), areaId = "a"),
            )
            withTimeout(5000) { while (c.computing || c.options.isEmpty()) delay(5) }
        }
        assertEquals("b", c.routedIn!!.id)
        assertEquals("Long", c.options[0].legs.first { it.kind == LegKind.TRACK }.name)
    }
}

class SpeedTrackingTest {
    @get:org.junit.Rule val sportRules = app.omniroute.santiago.kante.SharedRules.use()

    /** Fixes every second down `t` at `kmh`, from `t0` ms. */
    private fun down(line: Line, kmh: Double, t0: Long, acc: Double = 5.0): List<SportsFix> {
        val out = ArrayList<SportsFix>()
        val total = line.lengthM()
        val ms = kmh / 3.6
        var s = 0
        while (s * ms <= total) {
            var left = s * ms
            var i = 1
            while (i < line.size - 1 && left > distM(line.lon[i - 1], line.lat[i - 1], line.lon[i], line.lat[i])) {
                left -= distM(line.lon[i - 1], line.lat[i - 1], line.lon[i], line.lat[i])
                i++
            }
            val seg = distM(line.lon[i - 1], line.lat[i - 1], line.lon[i], line.lat[i])
            val p = pointAt(line, i, if (seg > 0) minOf(1.0, left / seg) else 0.0)
            out.add(SportsFix(t0 + s * 1000L, p.lon, p.lat, acc, ms))
            s++
        }
        return out
    }

    @Test
    fun skiingARealRunMeasuresItsSpeedAndOffersMine() {
        val saas = parseArea(Sport.SKI, real("ski/saas-fee.json"))!!
        val run = saas.tracks.filter { it.grade in 1..3 && !it.twoWay }.maxBy { it.line.lengthM() }
        val tr = StretchTracker(Sport.SKI)
        var h: SpeedHistory = emptyMap()
        var t = 1_765_890_000_000L
        var runs = 0
        while (SpeedTrack.tally(h).values.sumOf { it.s } < 700 && runs < 40) {
            for (f in down(run.line, 30.0, t)) tr.take(saas, f)?.let {
                h = SpeedTrack.add(h, SportsTrips.swissDay(f.t), it)
            }
            t += 3_600_000L
            runs++
        }
        val sums = SpeedTrack.tally(h)
        val kind = SkiRouter.GRADE_NAMES[run.grade]
        assertEquals(setOf(kind), sums.keys)
        assertEquals(30.0, sums[kind]!!.kmh, 3.0)
        assertTrue(sums[kind]!!.top in 25.0..40.0)
        assertNotNull(SpeedTrack.skiKmh(h))
        // kept and read back as it was; days that are not days and kinds that are not kinds are left out
        val back = SpeedTrack.fromJson(Sport.SKI, SpeedTrack.toJson(h))
        assertEquals(SpeedTrack.tally(h)[kind]!!.s, SpeedTrack.tally(back)[kind]!!.s, 0.1)
        assertTrue(
            SpeedTrack.fromJson(
                    Sport.SKI,
                    """{"2026-99-99":{"easy":{"s":5,"m":5,"top":1}},"2026-12-01":{"bogus":{"s":1,"m":1}}}""",
                )
                .isEmpty(),
        )
    }

    @Test
    fun aJourneysWayDownOpensInTheSheetAndRidesNoLiftDown() {
        val listJson = """[{"id":"g","n":"G","b":[6.99,45.99,7.04,46.02]}]"""
        val areaJson =
            """{"n":"G","b":[6.99,45.99,7.04,46.02],"lifts":[{"n":"Gondel","k":"gondola","c":[[7.0,46.0],[7.0,46.01]]}],
            "pistes":[{"n":"Long","d":"easy","c":[[7.0,46.01],[7.03,46.005],[7.0,46.0002]]}],"places":[]}"""
        val files = mapOf("ski/areas.json" to listJson, "ski/g.json" to areaJson)
        val c =
            SportsController(
                Sport.SKI,
                SportsRepository(SportsSource { files[it] }),
                SportsStore(null),
                CoroutineScope(SupervisorJob() + Dispatchers.Default),
                null,
            )
        val top = LngLat(7.0, 46.01)
        val base = LngLat(7.0, 46.0)
        runBlocking { withTimeout(5000) { while (c.indexState != Load.READY) delay(5) } }
        assertFalse(c.openTrip(SportsTripRequest(1, false, "nowhere", top, "Top", base, "Base", true)))
        assertTrue(c.openTrip(SportsTripRequest(2, false, "g", top, "Top", base, "Base", downOnly = true)))
        runBlocking { withTimeout(5000) { while (c.computing || c.options.isEmpty()) delay(5) } }
        assertTrue(c.downOnly)
        assertTrue(c.options.all { r -> r.legs.none { it.kind == LegKind.LIFT } })
        // the same way not down only: the gondola down is quicker
        c.endRoute()
        c.beginRoute(to = Endpoint("Base", base, areaId = "g"), from = Endpoint("Top", top, areaId = "g"))
        runBlocking { withTimeout(5000) { while (c.computing || c.options.isEmpty()) delay(5) } }
        assertTrue(c.options.first().legs.any { it.kind == LegKind.LIFT })
    }

    @Test
    fun coarseMockedAndStandingFixesAreLeftOut() {
        val a =
            Area(
                Sport.SKI,
                "x",
                6.99,
                45.99,
                7.02,
                46.02,
                emptyList(),
                listOf(Track("R", "", 1, "", false, false, ln(7.0, 46.01, 7.0, 46.0))),
                emptyList(),
            )
        val tr = StretchTracker(Sport.SKI)
        assertTrue(down(a.tracks[0].line, 30.0, 0, acc = 60.0).mapNotNull { tr.take(a, it) }.isEmpty())
        assertTrue(
            down(a.tracks[0].line, 30.0, 0).map { it.copy(simulated = true) }.mapNotNull { tr.take(a, it) }.isEmpty(),
        )
        val still = (0 until 60).map { SportsFix(1_000_000L + it * 1000, 7.0, 46.005, 5.0, 0.0) }
        assertTrue(still.mapNotNull { tr.take(a, it) }.isEmpty())
    }

    @Test
    fun ridingDownATrailIsMeasuredByGradeAndFeedsTheBikeSpeed() {
        val n = 200
        val lon = DoubleArray(n) { 7.0 }
        val lat = DoubleArray(n) { 46.0 + it * 0.0001 }
        val z = DoubleArray(n) { 2000.0 - it * 1.0 }
        val trail = Track("Flow", "", 2, "path", false, false, Line(lon, lat, z))
        val a = Area(Sport.BIKE, "b", 6.99, 45.99, 7.02, 46.03, emptyList(), listOf(trail), emptyList())
        val tr = StretchTracker(Sport.BIKE)
        var h: SpeedHistory = emptyMap()
        var t = 1_765_890_000_000L
        repeat(12) {
            for (f in down(trail.line, 20.0, t)) tr.take(a, f)?.let { h = SpeedTrack.add(h, "2026-07-01", it) }
            t += 3_600_000L
        }
        val sums = SpeedTrack.tally(h)
        assertEquals(setOf("down2"), sums.keys)
        assertTrue(sums["down2"]!!.dz < 0)
        assertEquals(20.0, sums["down2"]!!.kmh, 3.0)
        val kmh = SpeedTrack.bikeKmh(h)
        assertNotNull(kmh)
        assertTrue(kmh!! in 6.0..40.0)
        assertNull(SpeedTrack.bikeClimb(h, kmh))
        val back = SpeedTrack.fromJson(Sport.BIKE, SpeedTrack.toJson(h))
        assertEquals(h.keys, back.keys)
    }

    @Test
    fun mineIsOfferedOnlyOnceMeasuredAndIsUsedForTheRoute() = runBlocking {
        val store = SportsStore(null)
        val sp = SportsSpeed(Sport.SKI, SportsRepository(SportsSource { null }), store)
        val c =
            SportsController(
                Sport.SKI,
                SportsRepository(SportsSource { null }),
                store,
                CoroutineScope(SupervisorJob() + Dispatchers.Default),
                null,
                sp,
            )
        assertNull(c.mineKmh)
        // tracking is off until switched on: fixes are not taken
        sp.take(SportsFix(0, 7.0, 46.0, 5.0))
        assertTrue(sp.history.isEmpty())
        store.setHistory(Sport.SKI, """{"2026-12-12":{"easy":{"s":900,"m":9000,"top":50}}}""")
        val sp2 = SportsSpeed(Sport.SKI, SportsRepository(SportsSource { null }), store)
        val c2 =
            SportsController(
                Sport.SKI,
                SportsRepository(SportsSource { null }),
                store,
                CoroutineScope(SupervisorJob() + Dispatchers.Default),
                null,
                sp2,
            )
        assertEquals(36.0, c2.mineKmh!!, 0.01)
        c2.setMine(true)
        assertEquals(36.0, c2.skiSpeedInUse, 0.01)
        c2.setSkiSpeed(15.0)
        assertFalse(c2.useMine)
        assertEquals(15.0, c2.skiSpeedInUse, 0.01)
        sp2.delete()
        assertNull(c2.mineKmh)
        assertFalse(c.useMine)
    }
}

class BikeRoutingParityTest {
    @get:org.junit.Rule val sportRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun equalTimesKeepTheSameTrailVerticesAndAscent() {
        val saas = parseArea(Sport.BIKE, real("mtb/saas-fee.json"))!!
        val way = MtbRouter.options(saas, LngLat(7.92383, 46.10124), LngLat(7.92991, 46.09792), 16.0, 600.0).first()
        assertEquals(listOf(8, 35), way.legs.map { it.points.size })
        val veysonnaz = parseArea(Sport.BIKE, real("mtb/veysonnaz.json"))!!
        val descent =
            MtbRouter.route(veysonnaz, LngLat(7.23182, 46.13779), LngLat(7.22566, 46.1311), MtbRouter.Prefs())!!
        assertEquals(0.0, descent.up, 1e-7)
        assertEquals(LegKind.WALK, descent.legs.first().kind)
    }
}
