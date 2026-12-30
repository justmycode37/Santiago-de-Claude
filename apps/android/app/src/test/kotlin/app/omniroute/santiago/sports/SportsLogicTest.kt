package app.omniroute.santiago.sports

import app.omniroute.santiago.kante.SharedRules
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

private const val SKI_FILE =
    """{"n":"Adelboden - Lenk","b":[7.44166,46.42621,7.58734,46.49995],
 "lifts":[{"n":"Geils-Hahnenmoos","k":"gondola","c":[[7.51296,46.45687],[7.49538,46.45332]],"s":300},
          {"k":"t-bar","c":[[7.49146,46.45044],[7.49159,46.45045]]},{"n":"Skipped","k":"chair_lift","c":[[7.0,46.0]]}],
 "pistes":[{"n":"Sonnenhang","r":"25","c":[[7.4846,46.44314],[7.48248,46.44295]],"d":"easy"},
           {"r":"7","c":[[7.4,46.4],[7.41,46.41]],"d":"freeride"},{"c":[[7.5,46.4],[7.51,46.41]],"w":1}],
 "places":[{"n":"Aebi","k":"pub","c":[7.52073,46.48449]},{"n":"Broken","k":"bar"}]}"""

private const val BIKE_FILE =
    """{"n":"Adelboden - Lenk","b":[7.44166,46.42621,7.58734,46.49995],
 "lifts":[{"n":"Stand-Xpress II","k":"gondola","c":[[7.46721,46.44441],[7.49453,46.44408]],"s":360,"u":1}],
 "trails":[{"k":"track","c":[[7.50651,46.46086,1819],[7.5076,46.461,1809]]},
           {"n":"Flow","d":2,"k":"path","o":1,"c":[[7.50651,46.46086,1819],[7.5076,46.461,1809],[7.50862,46.46133,1801]]}],
 "places":[{"n":"Bike World","k":"bicycle","c":[7.52,46.48]}]}"""

class SportsDataTest {
    @Test
    fun parsesASkiAreaFileAndLeavesOutWhatIsNotAsTheBuildWritesIt() {
        val a = parseArea(Sport.SKI, SKI_FILE)!!
        assertEquals("Adelboden - Lenk", a.name)
        assertEquals(2, a.lifts.size) // the one-point lift is left out
        assertEquals(300, a.lifts[0].seconds)
        assertEquals("", a.lifts[1].name)
        assertEquals(listOf(1, 5, -1), a.tracks.map { it.grade })
        assertTrue(a.tracks[2].twoWay)
        assertEquals("25", a.tracks[0].ref)
        assertEquals(1, a.spots.size)
        assertEquals("Sonnenhang", a.tracks[0].label)
        assertEquals("7", a.tracks[1].label)
    }

    @Test
    fun parsesABikeAreaFileWithHeightsAndOneWayTrails() {
        val a = parseArea(Sport.BIKE, BIKE_FILE)!!
        assertEquals(1, a.lifts.size)
        assertTrue(a.lifts[0].unconfirmed)
        assertEquals(2, a.tracks.size)
        assertEquals(-1, a.tracks[0].grade)
        assertEquals("track", a.tracks[0].kind)
        assertEquals(1801.0, a.tracks[1].line.z!![2], 0.0)
        assertTrue(a.tracks[1].oneWay)
        assertFalse(a.tracks[0].oneWay)
        assertEquals("bicycle", a.spots[0].kind)
    }

    @Test
    fun badFilesAreNotAreas() {
        assertNull(parseArea(Sport.SKI, "not json"))
        assertNull(parseArea(Sport.SKI, "[]"))
        assertNull(parseArea(Sport.SKI, """{"n":"x","b":[1,2,3]}"""))
        assertTrue(parseAreaList("{}").isEmpty())
    }

    @Test
    fun parsesTheAreaListAndPisteMapLinks() {
        val list =
            parseAreaList(
                """[{"id":"a","n":"4 Vallées – Verbier/La Tzoumaz","b":[7.1,46.0,7.3,46.2]},{"id":"b"},{"n":"no id","b":[1,2,3,4]}]""",
            )
        assertEquals(1, list.size)
        assertEquals("4 Vallées – Verbier", list[0].shortName)
        val links =
            parsePisteMapLinks(
                """{"a":{"url":"https://example.org/map.jpg","w":1,"h":1,"p":[]},"b":[{"url":"https://x.org/1"},{"url":"http://insecure"}],"c":{"w":1}}""",
            )
        assertEquals(listOf("https://example.org/map.jpg"), links["a"])
        assertEquals(listOf("https://x.org/1"), links["b"])
        assertNull(links["c"])
    }

    @Test
    fun miniJsonReadsEscapesNumbersAndRejectsTrailingText() {
        val v = MiniJson.parse("""{"a":"x\"ä\n","b":[1,-2.5e1,true,null],"c":{}}""") as Map<*, *>
        assertEquals("x\"ä\n", v["a"])
        assertEquals(listOf(1.0, -25.0, true, null), v["b"])
        assertNull(MiniJson.parse("""{"a":1} x"""))
        assertNull(MiniJson.parse("""{"a":"""))
    }
}

class SportsSearchTest {
    @get:Rule val rules = SharedRules.use()

    private val areas =
        listOf(
            AreaInfo("davos", "Davos Parsenn/Weissfluh", 9.7, 46.7, 9.9, 46.9),
            AreaInfo("laax", "Laax – Flims", 9.2, 46.7, 9.4, 46.9),
            AreaInfo("bern", "Bern Gurten", 7.4, 46.9, 7.5, 47.0),
        )

    @Test
    fun areasAreListedInViewFirstThenNearest() {
        val view = GeoBox(9.15, 46.65, 9.45, 46.95)
        val ranked = rankAreas(areas, "", 9.8, 46.8, view)
        assertEquals(listOf("laax", "davos", "bern"), ranked.map { it.info.id })
        assertTrue(ranked[0].inView)
        assertEquals(0.0, ranked[1].distanceM, 0.0)
    }

    @Test
    fun aQueryKeepsAreasWithEveryWordAnyAccent() {
        assertEquals(listOf("laax"), rankAreas(areas, "FLIMS laax", 0.0, 0.0, null).map { it.info.id })
        assertEquals(listOf("davos"), rankAreas(areas, "parsenn", 9.8, 46.8, null).map { it.info.id })
        assertTrue(rankAreas(areas, "zermatt", 0.0, 0.0, null).isEmpty())
        assertEquals("kuhe", SportsText.fold("Kühe"))
    }

    @Test
    fun overlappingAreasGoToTheOneWhoseRunsAreNearest() {
        val big = AreaInfo("big", "Big", 7.0, 46.0, 7.1, 46.1)
        val small = AreaInfo("small", "Small", 7.04, 46.04, 7.06, 46.06)
        fun area(lon: Double) =
            Area(
                Sport.SKI,
                "x",
                7.0,
                46.0,
                7.1,
                46.1,
                listOf(
                    Lift(
                        "l",
                        "chair_lift",
                        Line(doubleArrayOf(lon, lon), doubleArrayOf(46.04, 46.06)),
                        0,
                        false,
                        false,
                    ),
                ),
                emptyList(),
                emptyList(),
            )
        val loaded = mapOf("big" to area(7.045), "small" to area(7.07))
        assertEquals("big", areasAt(listOf(big, small), loaded, 7.046, 46.05)[0].id)
        // not loaded yet: the box that has the point, the smaller first
        assertEquals("small", areasAt(listOf(big, small), emptyMap(), 7.05, 46.05)[0].id)
        // outside the box but within the margin still belongs to it
        assertEquals(listOf("big"), areasAt(listOf(big, small), emptyMap(), 7.1004, 46.05, 100.0).map { it.id })
        assertTrue(areasAt(listOf(big, small), emptyMap(), 8.0, 46.05).isEmpty())
    }

    private val area = parseArea(Sport.SKI, SKI_FILE)!!

    @Test
    fun searchingAnAreaFindsPlacesLiftsAndRunsByNameOrNumber() {
        assertEquals(listOf(PickType.SPOT), searchArea(area, "aebi").map { it.pick.type })
        assertEquals(listOf(PickType.LIFT), searchArea(area, "geils").map { it.pick.type })
        val run = searchArea(area, "sonnenhang")
        assertEquals("Blue run", run[0].subtitle)
        assertEquals(PickType.TRACK, searchArea(area, "25")[0].pick.type)
        assertTrue(searchArea(area, "").isEmpty())
    }

    @Test
    fun aTapPicksPlacesBeforeLiftsBeforeRuns() {
        assertEquals(Pick(PickType.SPOT, 0), nearestFeature(area, 7.52073, 46.4845))
        assertEquals(Pick(PickType.LIFT, 0), nearestFeature(area, 7.5, 46.4543))
        assertEquals(Pick(PickType.TRACK, 0), nearestFeature(area, 7.4846, 46.44314))
        assertNull(nearestFeature(area, 7.3, 46.3))
    }

    @Test
    fun runsAreFilteredByGradeAndNamedFirst() {
        val a = parseArea(Sport.SKI, SKI_FILE)!!
        assertEquals(listOf(0, 1, 2), filterTracks(a, emptySet(), "").sorted())
        assertEquals(listOf(1), filterTracks(a, setOf(5), ""))
        assertEquals(listOf(0), filterTracks(a, emptySet(), "sonn"))
        assertEquals(0, filterTracks(a, emptySet(), "").first()) // the named run first
        val bike = parseArea(Sport.BIKE, BIKE_FILE)!!
        // roads and tracks for getting about are not listed unless asked for
        assertEquals(listOf(1), filterTracks(bike, emptySet(), ""))
        assertEquals(listOf(0, 1), filterTracks(bike, emptySet(), "", includeUnrated = true).sorted())
    }
}

class SportsTextTest {
    @Test
    fun durationsAndDistancesAreShortAndRounded() {
        assertEquals("under a minute", SportsText.duration(20.0))
        assertEquals("12 min", SportsText.duration(12 * 60.0 + 20))
        assertEquals("1 h 05 min", SportsText.duration(65 * 60.0))
        assertEquals("2 h 00 min", SportsText.duration(2 * 3600.0))
        assertEquals("—", SportsText.duration(Double.POSITIVE_INFINITY))
        assertEquals("80 m", SportsText.distance(80.0))
        assertEquals("850 m", SportsText.distance(849.0))
        assertEquals("3.4 km", SportsText.distance(3420.0))
        assertEquals("12 km", SportsText.distance(12_400.0))
    }

    @Test
    fun gradesAreNamedAndColouredAsTheWebMapsDo() {
        assertEquals("Blue run", SportsText.gradeName(Sport.SKI, 1))
        assertEquals("Black run", SportsText.gradeName(Sport.SKI, 4))
        assertEquals("Ski route", SportsText.gradeName(Sport.SKI, 5))
        assertEquals("S3", SportsText.gradeName(Sport.BIKE, 3))
        assertEquals("Road or track", SportsText.gradeName(Sport.BIKE, -1))
        assertEquals("#2a6fdb", SportsColors.grade(Sport.SKI, 1, false))
        assertEquals("#eeeeee", SportsColors.grade(Sport.SKI, 3, true))
        assertEquals("#6b21a8", SportsColors.grade(Sport.BIKE, 4, false))
        assertTrue(SportsColors.dashed(Sport.BIKE, 4))
        assertFalse(SportsColors.dashed(Sport.SKI, 4))
        assertEquals("With red", SportsText.optionName(Sport.SKI, 2))
        assertEquals("Up to S3", SportsText.optionName(Sport.BIKE, 3))
        assertTrue(SportsText.isBikeService("bicycle_rental"))
        assertFalse(SportsText.isBikeService("restaurant"))
    }

    @Test
    fun aBoxAroundARouteIsPaddedAndNullForNone() {
        assertNull(boxOf(emptyList()))
        val b = boxOf(listOf(LngLat(7.0, 46.0), LngLat(7.1, 46.2)))!!
        assertTrue(b.west < 7.0 && b.east > 7.1 && b.south < 46.0 && b.north > 46.2)
    }
}

class LiftStatusTest {
    private fun lifts(vararg names: Pair<String, String>) = names.map { (n, k) ->
        Lift(n, k, Line(doubleArrayOf(7.0, 7.0), doubleArrayOf(46.0, 46.01)), 0, false, false)
    }

    @Test
    fun liftsAreMatchedByTheWordsTheirNamesShare() {
        val ours =
            lifts(
                "Zermatt - Furi" to "gondola",
                "Furi - Trockener Steg" to "gondola",
                "Plateau Rosa 3" to "drag_lift",
                "Plateau Rosa 1" to "drag_lift",
            )
        val theirs =
            listOf(
                RadarLift("Plateau Rosa 1 Skilift", "drag_lift", "open"),
                RadarLift("Gondelbahn Zermatt-Furi (Matterhorn-Express)", "gondola", "closed"),
                RadarLift("Furi – Trockener Steg", "gondola", "open"),
            )
        // numbers that differ are two lifts; the shared words decide the rest
        assertEquals(listOf(1, 2, -1, 0).toList(), matchLifts(ours, theirs).toList())
    }

    @Test
    fun aPlatterIsNeverTheMagicCarpetBesideIt() {
        val ours = lifts("Bambini" to "magic_carpet")
        assertEquals(-1, matchLifts(ours, listOf(RadarLift("Bambini", "drag_lift", "open")))[0])
        assertEquals(0, matchLifts(ours, listOf(RadarLift("Bambini", "carpet", "open")))[0])
    }

    @Test
    fun theEstimatedWaitFollowsTheDayTheWeekAndTheHolidays() {
        val zone = ZoneId.of("Europe/Zurich")
        fun at(y: Int, m: Int, d: Int, h: Int, min: Int = 0) = ZonedDateTime.of(y, m, d, h, min, 0, 0, zone)
        // a Monday in January at 10:00, the day's busiest: the gondola's peak of 10 minutes
        assertEquals(10, estimateWait("gondola", at(2027, 1, 18, 10)))
        // a Saturday in February (sports holidays, weekend): ×1.6 ×1.4, at most 25
        assertEquals(22, estimateWait("gondola", at(2027, 2, 6, 10)))
        assertEquals(25, estimateWait("cable_car", at(2027, 2, 6, 10)))
        assertEquals(0, estimateWait("gondola", at(2027, 1, 18, 7, 0)))
        assertEquals(0, estimateWait("gondola", at(2027, 1, 18, 17, 0)))
        assertTrue(estimateWait("gondola", at(2027, 1, 18, 12, 30)) < estimateWait("gondola", at(2027, 1, 18, 10)))
        assertEquals(1, estimateWait("rope_tow", at(2027, 1, 18, 12, 30)))
        // judged in Swiss time wherever the phone is
        assertEquals(
            10,
            estimateWait("gondola", ZonedDateTime.of(2027, 1, 18, 4, 0, 0, 0, ZoneId.of("America/New_York"))),
        )
    }

    @Test
    fun aStatusIsFreshForTwelveHoursAndAReadIsKeptNoLongerThanThat() {
        val now = java.time.Instant.parse("2027-01-18T12:00:00Z").toEpochMilli()
        assertTrue(isFresh("2027-01-18T05:00:00Z", now))
        assertFalse(isFresh("2027-01-17T23:00:00Z", now))
        assertFalse(isFresh(null, now))
        assertFalse(isFresh("yesterday", now))
        assertEquals(now + RADAR_TTL_MS, keepUntil(now, emptyList()))
        // a status that turns twelve hours old later than in an hour: the hour; sooner than that: then
        assertEquals(now + RADAR_TTL_MS, keepUntil(now, listOf("2027-01-18T02:00:00Z")))
        assertEquals(parseInstant("2027-01-18T00:30:00Z")!! + STALE_MS, keepUntil(now, listOf("2027-01-18T00:30:00Z")))
        assertEquals(now + RETRY_MS, keepUntil(now, null))
    }

    @Test
    fun theLiftsLineSaysOpenClosedAndTheEstimate() {
        val area = parseArea(Sport.SKI, SKI_FILE)!!
        val zone = ZoneId.of("Europe/Zurich")
        val saturday = ZonedDateTime.of(2027, 1, 16, 10, 0, 0, 0, zone)
        val open = LiftStatus(listOf(true, null), "2027-01-16T09:00:00Z")
        assertEquals("Open · about 16 min wait (estimate)", liftBusyLine(area, 0, open, saturday))
        assertEquals("Closed", liftBusyLine(area, 0, LiftStatus(listOf(false, null), "x"), saturday))
        assertEquals("About 6 min wait (estimate)", liftBusyLine(area, 1, open, saturday))
        val waits = liftWaits(area, LiftStatus(listOf(false, null), "x"), saturday)
        assertEquals(Double.POSITIVE_INFINITY, waits[0], 0.0)
        assertTrue(waits[1] in 60.0..1500.0)
        assertEquals(
            "Outside the usual opening hours",
            liftBusyLine(area, 0, null, ZonedDateTime.of(2027, 1, 16, 6, 0, 0, 0, zone)),
        )
    }

    @Test
    fun liftRadarIsReadOncePerHourAndOnlyForTheAreasResorts() {
        val area = parseArea(Sport.SKI, SKI_FILE)!!
        val info = AreaInfo("adelboden-lenk", "Adelboden - Lenk", 7.44166, 46.42621, 7.58734, 46.49995)
        val asked = ArrayList<String>()
        val fresh = java.time.Instant.now().toString()
        val fetcher = JsonFetcher { url ->
            asked.add(url)
            when (url) {
                "https://liftradar.eu/json/index.json" ->
                    MiniJson.parse(
                        """{"resorts":[{"id":"adelboden","country":"ch","name":"Adelboden","location":{"lat":46.49,"lon":7.56},"linked_area":null},
                      {"id":"zermatt","country":"ch","name":"Zermatt","location":{"lat":46.02,"lon":7.75}}]}""",
                    )
                "https://liftradar.eu/json/ch/adelboden.json" -> MiniJson.parse("""{"details":"d/adelboden.json"}""")
                "https://liftradar.eu/d/adelboden.json" ->
                    MiniJson.parse(
                        """{"updated_at":"$fresh","lifts":[{"name":"Geils Hahnenmoos Gondelbahn","type":"gondola","status":"closed"},{"name":"Other","type":"drag_lift","status":"open"}]}""",
                    )
                else -> null
            }
        }
        val radar = LiftRadar(fetcher)
        val status = runBlocking { radar.status(info, area) }
        assertNotNull(status)
        assertEquals(false, status!!.open[0])
        assertNull(status.open[1])
        assertEquals(3, asked.size)
        // asked again at once: nothing is read
        runBlocking { radar.status(info, area) }
        assertEquals(3, asked.size)
    }

    @Test
    fun aLiftRadarThatCannotBeReadIsNotAskedAgainAtOnce() {
        val area = parseArea(Sport.SKI, SKI_FILE)!!
        val info = AreaInfo("a", "A", 7.44, 46.42, 7.58, 46.49)
        var asked = 0
        val radar =
            LiftRadar({
                asked++
                null
            })
        assertNull(runBlocking { radar.status(info, area) })
        assertNull(runBlocking { radar.status(info, area) })
        assertEquals(1, asked)
    }
}
