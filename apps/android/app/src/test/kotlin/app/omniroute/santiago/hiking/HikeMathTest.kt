package app.omniroute.santiago.hiking

import androidx.compose.ui.graphics.vector.PathParser
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.io.ByteArrayInputStream
import kante.v1.BBox
import kante.v1.PlaceKind
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class HikeMathTest {
    @get:Rule val rules = SharedRules.use()

    private val p2 = """<trkpt lat="47" lon="8"/><trkpt lat="47.01" lon="8.01"/>"""

    @Test
    fun parseGpxMultiSegmentTrackWithEntitiesAndOptionalHeights() {
        val g =
            parseGpx(
                """<?xml version="1.0"?><gpx><metadata><name>File</name></metadata><trk><name>Gurten &amp; back</name>
            <trkseg><trkpt lat="46.919" lon="7.439"><ele>560.5</ele></trkpt><trkpt lon='7.440' lat='46.920'/></trkseg>
            <trkseg><trkpt lat="46.921" lon="7.441"><ele>600</ele><time>x</time></trkpt></trkseg></trk></gpx>""",
            )
        assertNotNull(g)
        assertEquals("Gurten & back", g!!.name)
        assertEquals(3, g.points.size)
        assertEquals(7.439, g.points[0].lon, 1e-9)
        assertEquals(46.919, g.points[0].lat, 1e-9)
        assertEquals(560.5, g.points[0].ele!!, 1e-9)
        assertNull(g.points[1].ele)
        assertEquals(600.0, g.points[2].ele!!, 1e-9)
        // the way between the two segments, which nobody recorded, is not walked
        assertEquals(distKm(g.points[1], g.points[2]), g.gapKm, 1e-9)
        val kept = prepareImportedPoints(g.points)
        val hike = Hike("g:a", "Gurten", "", kept, keptGapKm(g, kept))
        assertEquals(distKm(g.points[0], g.points[1]), hikeKm(hike), 1e-3)
        assertEquals(0.0, parseGpx("<gpx><trk><trkseg>$p2</trkseg></trk></gpx>")!!.gapKm, 0.0)
    }

    @Test
    fun parseGpxFallsBackToRouteAndRejectsInvalidInputs() {
        val g =
            parseGpx(
                """<gpx><metadata><name><![CDATA[Rundweg]]></name></metadata><rte><rtept lat="47" lon="8"/><rtept lat="47.01" lon="8.01"/></rte></gpx>""",
            )
        assertNotNull(g)
        assertEquals(2, g!!.points.size)
        assertEquals("Rundweg", g.name)

        assertNull(parseGpx("""<gpx><wpt lat="47" lon="8"/></gpx>"""))
        assertNull(parseGpx("not xml at all"))
        assertNull(parseGpx("""<gpx><trkpt lat="91" lon="8"/><trkpt lat="x" lon="8"/></gpx>"""))
    }

    @Test
    fun parseGpxHandlesRealAppQuirksAuthorExtensionsGpx10AndComments() {
        assertEquals(
            "Plan",
            parseGpx(
                    """<gpx><trk><name>Rec</name><trkseg/></trk><rte><name>Plan</name><rtept lat="47" lon="8"/><rtept lat="47.1" lon="8.1"/></rte></gpx>""",
                )!!
                .name,
        )
        assertEquals(
            "",
            parseGpx(
                    """<gpx><metadata><author><name>Max</name></author></metadata><trk><trkseg>$p2</trkseg></trk></gpx>""",
                )!!
                .name,
        )
        assertEquals(
            "Garmin",
            parseGpx(
                    """<gpx><trk><extensions><x:c>M</x:c></extensions><name>Garmin</name><trkseg>$p2</trkseg></trk></gpx>""",
                )!!
                .name,
        )
        assertEquals(
            "Napf",
            parseGpx("""<gpx version="1.0"><name>Napf</name><trk><trkseg>$p2</trkseg></trk></gpx>""")!!.name,
        )
        val c =
            parseGpx(
                """<gpx><!-- <name>Old</name> <trkpt lat="10" lon="10"/> --><trk><name>Real</name><trkseg>$p2</trkseg></trk></gpx>""",
            )!!
        assertEquals("Real", c.name)
        assertEquals(2, c.points.size)
    }

    @Test
    fun parseGpxHandlesNamespacesSpacedTagsDecimalCommaZeroFixAndCdata() {
        val g =
            parseGpx(
                """<gpx:gpx xmlns:gpx="x"><gpx:trk><gpx:name><![CDATA[A &amp; B]]></gpx:name><gpx:trkseg>
            <gpx:trkpt lat="47" lon="8"><gpx:ele >1000,5</gpx:ele ></gpx:trkpt ><gpx:trkpt lat="0" lon="0"/><gpx:trkpt lat="47.1" lon="8.1"/></gpx:trkseg></gpx:trk></gpx:gpx>""",
            )!!
        assertEquals(2, g.points.size)
        assertEquals(1000.5, g.points[0].ele!!, 1e-9)
        assertEquals("A &amp; B", g.name)

        val a =
            parseGpx(
                """<g:gpx><g:metadata><g:author><g:name>Max</g:name></g:author></g:metadata><g:trk><g:trkseg>$p2</g:trkseg></g:trk></g:gpx>""",
            )!!
        assertEquals("", a.name)
    }

    @Test
    fun parseGpxHandlesCdataHtmlAndSplitElevationWithoutLeakingPoints() {
        val g =
            parseGpx(
                """<gpx><metadata><desc><![CDATA[<trkpt lat="10" lon="10"/>]]></desc></metadata><trk><name><![CDATA[Real]]></name>
            <trkseg><trkpt lat="47" lon="8"><desc><![CDATA[<p>see <trkpt lat="40" lon="2"></trkpt></p>]]></desc></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>
            <extensions><![CDATA[<trkpt lat="45" lon="5"/><trkpt lat="45.1" lon="5.1"/>""",
            )!!
        assertEquals("Real", g.name)
        assertEquals(2, g.points.size)
        assertEquals(47.0, g.points[0].lat, 1e-9)
        assertEquals(47.01, g.points[1].lat, 1e-9)

        val splitEle =
            parseGpx(
                """<gpx><metadata><desc><![CDATA[<trk><name>Old hike</name>]]></desc></metadata><trk><name>Real</name>
            <trkseg><trkpt lat="47" lon="8"><ele>5<![CDATA[00]]></ele></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk></gpx>""",
            )!!
        assertEquals("Real", splitEle.name)
        assertEquals(500.0, splitEle.points[0].ele!!, 1e-9)

        assertEquals(
            "",
            parseGpx(
                    """<gpx><metadata><desc><![CDATA[<trk><name>Old hike</name>]]></desc></metadata><trk><trkseg>$p2</trkseg></trk></gpx>""",
                )!!
                .name,
        )
    }

    @Test
    fun parseGpxMetadataNameEdgeCasesAndBadEntities() {
        fun nameOf(body: String): String? = parseGpx("<gpx>$body<trk><trkseg>$p2</trkseg></trk></gpx>")?.name

        assertEquals(
            "Gurten",
            nameOf("""<metadata><link href="a"/><name>Gurten</name><link href="b"><text>B</text></link></metadata>"""),
        )
        assertEquals("", nameOf("""<metadata/><wpt lat="47" lon="8"><name>Parking</name></wpt>"""))
        assertEquals(
            "",
            nameOf("""<metadata><time>t</time></metadata ><wpt lat="47" lon="8"><name>Parking</name></wpt>"""),
        )
        assertEquals(
            "Rigi",
            nameOf("""<metadata><desc><![CDATA[Note <!-- unfinished]]></desc><name>Rigi</name></metadata>"""),
        )
        assertEquals("Tour: A & B & C", nameOf("""<metadata><name>Tour: <![CDATA[A & B]]> &amp; C</name></metadata>"""))
        assertEquals("Right", nameOf("""<metadata><x:name-en>Wrong</x:name-en><name>Right</name></metadata>"""))

        val bad =
            parseGpx(
                """<gpx><trk><trkseg><trkpt lat="47" lon="8"><name>Bench</name><ele>500f</ele></trkpt><trkpt lat="" lon=""/><trkpt lat="47.01" lon="8.01"/></trkseg></trk>
            <metadata><name>A &#9999999; &toString; b</name></metadata></gpx>""",
            )!!
        assertEquals(2, bad.points.size)
        assertNull(bad.points[0].ele)
        assertEquals("A &#9999999; &toString; b", bad.name)
    }

    @Test
    fun parseGpxHandlesAdversarialUnclosedTagsAndManyCommentsLinearly() {
        val t0 = System.nanoTime()
        parseGpx("<gpx><trk><trkseg>" + "<trkpt ".repeat(100_000) + "</trkseg></trk></gpx>")
        parseGpx(
            """<gpx><trk><trkseg><trkpt lat="47" lon="8.1">""" +
                "<ele ".repeat(100_000) +
                "</trkpt>" +
                p2 +
                "</trkseg></trk></gpx>",
        )
        parseGpx("<gpx>" + """<trkpt lat="47" lon="8">""".repeat(40_000) + "</gpx>")

        val pts = buildString {
            for (i in 0 until 2000) {
                append("<!-- c ")
                    .append(i)
                    .append(" --><trkpt lat=\"47.")
                    .append(i)
                    .append("\" lon=\"8\"><desc><![CDATA[d]]></desc></trkpt>")
            }
        }
        val big = parseGpx("<gpx><trk><trkseg>" + pts + "<!-- x -->".repeat(30_000) + "</trkseg></trk></gpx>")
        val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
        assertNotNull(big)
        assertEquals(2000, big!!.points.size)
        assertTrue("Expected linear runtime under 3000 ms, took $elapsedMs ms", elapsedMs < 3000L)
    }

    @Test
    fun parseGpxKeepsPointsBeforeTruncation() {
        val truncated =
            """<gpx><trk><name>Cut</name><trkseg>
            <trkpt lat="46.95" lon="7.44"><ele>540</ele></trkpt>
            <trkpt lat="46.96" lon="7.45"><ele>560</ele></trkpt>
            <trkpt lat="46.97" lon="7.4"""
        val g = parseGpx(truncated)
        assertNotNull(g)
        assertEquals("Cut", g!!.name)
        assertEquals(2, g.points.size)
    }

    @Test
    fun decodeGpxSupportsUtf16BomIso88591AndUtf8EvenWithWrongDeclaration() {
        val s = "<gpx><trk><name>Grüebli</name></trk></gpx>"

        // UTF-16LE with BOM
        val le = ByteArray(2 + s.length * 2)
        le[0] = 0xFF.toByte()
        le[1] = 0xFE.toByte()
        for (i in s.indices) {
            val ch = s[i].code
            le[2 + i * 2] = (ch and 0xFF).toByte()
            le[2 + i * 2 + 1] = (ch ushr 8).toByte()
        }
        assertEquals(s, decodeGpx(le))

        // UTF-16BE with BOM
        val be = ByteArray(2 + s.length * 2)
        be[0] = 0xFE.toByte()
        be[1] = 0xFF.toByte()
        for (i in s.indices) {
            val ch = s[i].code
            be[2 + i * 2] = (ch ushr 8).toByte()
            be[2 + i * 2 + 1] = (ch and 0xFF).toByte()
        }
        assertEquals(s, decodeGpx(be))

        // Declared ISO-8859-1 bytes
        val latin = """<?xml version="1.0" encoding="ISO-8859-1"?>""" + s
        val latinBytes = latin.toByteArray(Charsets.ISO_8859_1)
        assertEquals(latin, decodeGpx(latinBytes))

        // UTF-8
        assertEquals(s, decodeGpx(s.toByteArray(Charsets.UTF_8)))

        // .NET lying utf-16 header over UTF-8 bytes
        val lying = """<?xml version="1.0" encoding="utf-16"?>""" + s
        assertEquals(lying, decodeGpx(lying.toByteArray(Charsets.UTF_8)))
    }

    @Test
    fun readBoundedBytesEnforcesLimit() {
        val small = readBoundedBytes(ByteArrayInputStream(ByteArray(128)), maxBytes = 128)
        assertNotNull(small)
        assertEquals(128, small!!.size)

        val oversized = readBoundedBytes(ByteArrayInputStream(ByteArray(129)), maxBytes = 128)
        assertNull(oversized)
    }

    @Test
    fun serializeGpxRoundTripsNameStretchAndPoints() {
        val original =
            Hike(
                id = "g:abc",
                name = "Gurten & Ulmizberg",
                stretch = "Wabern – Köniz",
                points =
                    listOf(
                        HikePoint(lon = 7.441234, lat = 46.918765, ele = 560.5),
                        HikePoint(lon = 7.445000, lat = 46.921000, ele = null),
                        HikePoint(lon = 7.450123, lat = 46.925432, ele = 858.2),
                    ),
            )
        val xml = serializeGpx(original)
        val parsed = parseGpx(xml)
        assertNotNull(parsed)
        val split = splitTitle(parsed!!.name)
        assertEquals("Gurten & Ulmizberg", split.name)
        assertEquals("Wabern – Köniz", split.stretch)
        assertEquals(3, parsed.points.size)
        assertEquals(560.5, parsed.points[0].ele!!, 1e-6)
        assertNull(parsed.points[1].ele)
        assertEquals(858.2, parsed.points[2].ele!!, 1e-6)
        assertEquals("Gurten-Ulmizberg.gpx", suggestedGpxFilename(original))
    }

    @Test
    fun routeSignClassifiesNationalRegionalAndLocalRoutes() {
        assertEquals(RouteSign(2, RouteKind.NATIONAL), routeSign("s:2.09"))
        assertEquals(RouteSign(38, RouteKind.REGIONAL), routeSign("s:38.01"))
        assertEquals(RouteSign(379, RouteKind.LOCAL), routeSign("s:379.00"))
        assertNull(routeSign("g:abc"))
        assertNull(routeSign("s:x"))
        assertNull(routeSign("s:0.01"))
    }

    @Test
    fun splitTitlePreservesNestedBracketsAndNumericParentheses() {
        val t = splitTitle("Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)")
        assertEquals("Gantrisch-Panoramaweg", t.name)
        assertEquals("Plaffeien (Zollhaus) – Gurnigelbad", t.stretch)

        assertEquals(SplitTitle("Aareweg", ""), splitTitle("Aareweg"))
        assertEquals(SplitTitle("(Only brackets)", ""), splitTitle("(Only brackets)"))
        assertEquals(SplitTitle("Säntis (2502 m)", ""), splitTitle("Säntis (2502 m)"))
        assertEquals(SplitTitle("Track (1)", ""), splitTitle("Track (1)"))
    }

    @Test
    fun thinAndThinHikePreserveEndsAndSparseHeights() {
        val nums = (0 until 1000).toList()
        val thinned = thin(nums, 10)
        assertEquals(10, thinned.size)
        assertEquals(0, thinned.first())
        assertEquals(999, thinned.last())
        assertEquals(2, thin(listOf(1, 2), 10).size)

        val flat = listOf(HikePoint(8.0, 47.0), HikePoint(8.1, 47.1), HikePoint(8.2, 47.2))
        assertEquals(1, thinHike(flat, 1).size)
        assertEquals(0, thinHike(flat, 0).size)

        // Every 6th point missing elevation: thinHike should borrow nearest within half a step
        val pts =
            List(8995) { i ->
                if (i % 6 != 0) HikePoint(8.0, 47.0 + i / 1e5, 500.0 + i / 10.0)
                else HikePoint(8.0, 47.0 + i / 1e5, null)
            }
        val kept = thinHike(pts, 1500)
        assertEquals(1500, kept.size)
        assertEquals(pts.first().lat, kept.first().lat, 1e-12)
        assertEquals(pts.last().lat, kept.last().lat, 1e-12)
        assertTrue(kept.all { it.ele != null && abs(it.ele - (500.0 + (it.lat - 47.0) * 1e4)) < 1.0 })

        val noEle = List(3000) { i -> HikePoint(8.0, 47.0 + i / 1e5, null) }
        assertTrue(thinHike(noEle, 1500).all { it.ele == null })
    }

    @Test
    fun aSparseImportAndItsReverseNeverRequestHeights() {
        val points = listOf(HikePoint(8.0, 47.0, 100.0), HikePoint(8.0, 47.1), HikePoint(8.0, 47.2, 200.0))
        assertEquals(FileProfile(listOf(100.0, 200.0), false), fileProfile(points, imported = true))
        assertEquals(FileProfile(listOf(200.0, 100.0), false), fileProfile(points.reversed(), imported = true))
        assertTrue(fileProfile(points, imported = false).measure)
        assertFalse(fileProfile(points.map { it.copy(ele = null) }, imported = true).measure)
    }

    @Test
    fun ownHeightsFiltersBeforeThinning() {
        val pts =
            List(1496) { i ->
                if (i > 0 && i % 5 == 0) HikePoint(8.0, 47.0, null) else HikePoint(8.0, 47.0, 500.0 + i)
            }
        val hs = ownHeights(pts)
        assertEquals(300, hs.size)
        assertTrue(hs.all { it.isFinite() })
    }

    @Test
    fun joinPartsOrdersAndReversesMultiLineSegments() {
        val line =
            joinParts(
                listOf(
                    listOf(HikePoint(0.0, 0.0), HikePoint(1.0, 0.0)),
                    listOf(HikePoint(2.0, 0.0), HikePoint(1.0, 0.0)),
                    listOf(HikePoint(-1.0, 0.0), HikePoint(0.0, 0.0)),
                ),
            )
        assertEquals(listOf(-1.0, 0.0, 0.0, 1.0, 1.0, 2.0), line.map { it.lon })

        val outOfOrder =
            joinParts(
                listOf(
                    listOf(HikePoint(0.0, 0.0), HikePoint(1.0, 0.0)),
                    listOf(HikePoint(2.0, 0.0), HikePoint(3.0, 0.0)),
                    listOf(HikePoint(1.0, 0.0), HikePoint(2.0, 0.0)),
                ),
            )
        assertEquals(listOf(0.0, 1.0, 1.0, 2.0, 2.0, 3.0), outOfOrder.map { it.lon })
        assertTrue(joinParts(emptyList()).isEmpty())
    }

    @Test
    fun climbDurationDistanceAndLv95MatchWebReference() {
        assertEquals(ClimbStats(0, 0), climb(listOf(500.0, 501.0, 500.0, 501.0, 500.0)))
        assertEquals(ClimbStats(250, 50), climb(listOf(500.0, 600.0, 550.0, Double.NaN, 700.0)))

        assertEquals(120, hikeMinutes(8.0, 0, 0))
        assertEquals(150, hikeMinutes(4.0, 600, 0))
        assertEquals("2 h 30 min", formatDuration(152))
        assertEquals("2 h", formatDuration(120))
        assertEquals("5 min", formatDuration(2))

        val km = hikeKm(listOf(HikePoint(7.44, 46.95), HikePoint(7.44, 46.96)))
        assertEquals(1.112, km, 0.01)

        val (e, n) = toLv95(7.438632495, 46.951082877)
        assertTrue("Expected E ~2600000, got $e", abs(e - 2_600_000.0) < 2.0)
        assertTrue("Expected N ~1200000, got $n", abs(n - 1_200_000.0) < 2.0)
    }

    @Test
    fun reverseTrailMapTrailsAndEndpointPrivacy() {
        val gpxHike =
            Hike(
                id = "g:secret1",
                name = "My Private Farm Trail",
                stretch = "Home – Cabin",
                points = listOf(HikePoint(7.44, 46.95, 540.0), HikePoint(7.46, 46.96, 720.0)),
            )
        val start = endpointPlace(gpxHike, atEnd = false)
        assertEquals(PlaceKind.PLACE_KIND_COORD, start.kind)
        assertEquals("Start of hike", start.name)
        assertFalse(start.name.contains("Private"))
        assertEquals(46.95, start.pos.lat, 1e-6)
        assertEquals(7.44, start.pos.lon, 1e-6)

        val end = endpointPlace(gpxHike, atEnd = true)
        assertEquals("End of hike", end.name)
        assertEquals(46.96, end.pos.lat, 1e-6)
        assertEquals(7.46, end.pos.lon, 1e-6)

        val signed = gpxHike.copy(id = "s:2.09", name = "Trans Swiss Trail")
        assertEquals("Start of Trans Swiss Trail", endpointPlace(signed, atEnd = false).name)
        assertEquals("End of Trans Swiss Trail", endpointPlace(signed, atEnd = true).name)
        val fr = mapOf("End of {1}" to "Fin de {1}", "End of hike" to "Fin de la randonnée")
        assertEquals("Fin de Trans Swiss Trail", endpointPlace(signed, true, fr::getValue).name)
        assertEquals("Fin de la randonnée", endpointPlace(gpxHike, true, fr::getValue).name)

        val flipped = reverseHike(gpxHike)
        assertEquals("Cabin – Home", flipped.stretch)
        assertEquals(7.46, flipped.points.first().lon, 1e-9)

        val trails = toMapTrails(flipped)
        assertEquals(1, trails.size)
        assertEquals(HIKE_TRAIL_COLOR, trails[0].color)
        assertFalse(trails[0].dashed)
        assertEquals(2, trails[0].points.size)
        assertTrue(toMapTrails(null).isEmpty())
    }

    @Test
    fun boundsHelpersDetectZoomedOutViewportAndFallback() {
        val wide = BBox.newBuilder().setSouthWest(coord(45.5, 5.5)).setNorthEast(coord(48.0, 10.5)).build()
        assertTrue(isTooZoomedOut(wide))

        val local = fallbackBoundsFor(coord(46.9480, 7.4474))
        assertFalse(isTooZoomedOut(local))
        assertTrue(local.northEast.lat > local.southWest.lat)
        assertTrue(local.northEast.lon > local.southWest.lon)
    }

    @Test
    fun trailDistanceIndexMatchesDistanceHandlesDuplicateSegmentsAndScrubsLongGpxFast() {
        val dup =
            listOf(
                HikePoint(7.000, 46.0, 500.0),
                HikePoint(7.005, 46.0, 550.0),
                HikePoint(7.005, 46.0, 550.0),
                HikePoint(7.010, 46.0, null),
            )
        val dupIdx = TrailDistanceIndex(dup)
        assertEquals(hikeKm(dup), dupIdx.totalKm, 1e-12)
        val mid = dupIdx.pointAtFraction(0.5)!!
        assertEquals(7.005, mid.lon, 1e-6)
        assertEquals(550.0, mid.ele!!, 1e-6)

        val longTrail =
            List(10_000) { i ->
                HikePoint(lon = 7.0 + i * 0.00005, lat = 46.9 + (i % 7) * 0.00001, ele = 500.0 + i * 0.1)
            }
        val t0 = System.nanoTime()
        val index = TrailDistanceIndex(longTrail)
        var prevLon = -1.0
        for (step in 0..1000) {
            val pt = index.pointAtFraction(step / 1000.0)!!
            assertTrue(pt.lon >= prevLon - 1e-12)
            prevLon = pt.lon
        }
        val elapsedMs = (System.nanoTime() - t0) / 1_000_000L
        assertEquals(hikeKm(longTrail), index.totalKm, 1e-9)
        assertTrue("Expected fast indexed scrubbing (<1000 ms), took $elapsedMs ms", elapsedMs < 1000L)

        val precomputedStats = computeHikeStats(index.totalKm, listOf(500.0, 620.0, 580.0), HeightsStatus.READY)
        assertEquals(ClimbStats(120, 40), precomputedStats.climb)
        assertEquals(500.0, precomputedStats.minEle!!, 1e-9)
        assertEquals(620.0, precomputedStats.maxEle!!, 1e-9)
    }

    @Test
    fun profileTouchAndCanvasCoordinatesMirrorInRtlAndHandleFontScaling() {
        // LTR: 0 on left, 1 on right
        assertEquals(0.25f, profileFractionForTouch(75f, 300f, rtl = false), 1e-6f)
        assertEquals(75f, profileXForFraction(0.25f, 300f, rtl = false), 1e-6f)

        // RTL: 0 on right (width), 1 on left (0); cursor stays directly under touchX
        val rtlFrac = profileFractionForTouch(225f, 300f, rtl = true)
        assertEquals(0.25f, rtlFrac, 1e-6f)
        assertEquals(225f, profileXForFraction(rtlFrac, 300f, rtl = true), 1e-5f)
        assertEquals(0f, profileFractionForTouch(350f, 300f, rtl = true), 1e-6f)
        assertEquals(1f, profileFractionForTouch(-20f, 300f, rtl = true), 1e-6f)
        assertEquals(0f, profileFractionForTouch(Float.NaN, 300f, rtl = false), 1e-6f)

        // Sparse NaN gap lookup
        val sparse = listOf(500.0, Double.NaN, Double.NaN, 620.0)
        assertEquals(0, nearestFiniteHeightIndex(sparse, 0.33f))
        assertEquals(3, nearestFiniteHeightIndex(sparse, 0.67f))
        assertEquals(-1, nearestFiniteHeightIndex(listOf(Double.NaN, Double.NaN), 0.5f))
        assertEquals(-1, nearestFiniteHeightIndex(emptyList(), 0.5f))

        // Responsive 200% font & narrow screen helpers
        assertFalse(useCompactStatsGrid(fontScale = 1.0f, widthDp = 390))
        assertTrue(useCompactStatsGrid(fontScale = 2.0f, widthDp = 390))
        assertTrue(useCompactStatsGrid(fontScale = 1.0f, widthDp = 320))
        assertEquals(64f, profileChartHeightDp(1.0f), 1e-6f)
        assertEquals(84f, profileChartHeightDp(2.0f), 1e-6f)
    }

    @Test
    fun hikingGlyphsParseValidSvgNodesAndTransitionsHonorReducedMotion() {
        assertEquals(
            "M2.5 19.5l6.5-11 4.5 7 2.5-3.5 5.5 7.5zM9 8.5V3.5l3.5 1.5L9 6.5",
            HikingGlyphs.Hike,
        )
        for (path in HikingGlyphs.allPaths) {
            assertTrue("Empty PathNodes for $path", PathParser().parsePathString(path).toNodes().isNotEmpty())
        }

        assertEquals(HikingViewTransition.OPEN_CARD, hikingViewTransition("list", "s:2.09", reducedMotion = false))
        assertEquals(HikingViewTransition.BACK_TO_LIST, hikingViewTransition("s:2.09", "list", reducedMotion = false))
        assertEquals(HikingViewTransition.SWITCH_CARD, hikingViewTransition("s:2.09", "s:38.01", reducedMotion = false))
        assertEquals(HikingViewTransition.NONE, hikingViewTransition("g:a1", "g:a1", reducedMotion = false))
        assertEquals(HikingViewTransition.NONE, hikingViewTransition("list", "s:2.09", reducedMotion = true))
    }
}
