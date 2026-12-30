package app.omniroute.santiago.hiking

import app.omniroute.santiago.kante.SharedRules
import java.io.IOException
import java.net.URLDecoder
import okio.Buffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class SwisstopoHikingApiTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun parseIdentifyResponseParsesDeduplicatesAndStripsHtml() {
        val raw =
            """
            {
              "results": [
                {"featureId": "2.09", "attributes": {"label": "Trans Swiss Trail (Laupen - Bern)"}},
                {"featureId": "2.09", "attributes": {"label": "Trans Swiss Trail (Laupen - Bern)"}},
                {"featureId": "38.01", "attributes": {"chmobil_title": "<b>ViaBerna</b> (Bellelay - Reconvilier)"}},
                {"featureId": "../bad", "attributes": {"label": "Traversal"}},
                {"featureId": "4.29", "attributes": {"label": null}}
              ]
            }
            """
                .trimIndent()
        val rows = parseIdentifyResponse(raw)
        assertEquals(2, rows.size)
        assertEquals(RouteRow("s:2.09", "Trans Swiss Trail", "Laupen – Bern"), rows[0])
        assertEquals(RouteRow("s:38.01", "ViaBerna", "Bellelay – Reconvilier"), rows[1])
    }

    @Test
    fun parseSearchResponseParsesHighlightsAndFallbackFeatureId() {
        val raw =
            """
            {
              "results": [
                {"attrs": {"featureId": "1.01", "label": "<b>Via Alpina</b> (Vaduz (Gaflei, FL) - Sargans)"}},
                {"attrs": {"feature_id": "3.01", "label": "Alpenpanorama-Weg (Rorschach - Trogen)"}},
                {"attrs": {"featureId": "1.01", "label": "Duplicate"}}
              ]
            }
            """
                .trimIndent()
        val rows = parseSearchResponse(raw)
        assertEquals(2, rows.size)
        assertEquals("s:1.01", rows[0].id)
        assertEquals("Via Alpina", rows[0].name)
        assertEquals("Vaduz (Gaflei, FL) – Sargans", rows[0].stretch)
        assertEquals("s:3.01", rows[1].id)
    }

    @Test
    fun parseRouteFeatureResponseJoinsMultiLineStringAndFiltersBadCoords() {
        val raw =
            """
            {
              "feature": {
                "properties": {"label": "Trans Swiss Trail (Laupen - Bern)"},
                "geometry": {
                  "type": "MultiLineString",
                  "coordinates": [
                    [[7.30, 46.92], [7.35, 46.93]],
                    [[7.45, 46.95], [7.40, 46.94], [0, 0]],
                    [[7.35, 46.93], [7.40, 46.94]]
                  ]
                }
              }
            }
            """
                .trimIndent()
        val hike = parseRouteFeatureResponse("2.09", raw)
        assertEquals("s:2.09", hike.id)
        assertEquals("Trans Swiss Trail", hike.name)
        assertEquals("Laupen – Bern", hike.stretch)
        assertEquals(6, hike.points.size)
        assertEquals(7.30, hike.points.first().lon, 1e-6)
        assertEquals(7.45, hike.points.last().lon, 1e-6)
    }

    @Test(expected = IOException::class)
    fun parseRouteFeatureResponseRejectsEmptyLine() {
        val raw =
            """
            {
              "feature": {
                "properties": {"label": "Broken"},
                "geometry": {"type": "LineString", "coordinates": [[7.44, 46.95]]}
              }
            }
            """
                .trimIndent()
        parseRouteFeatureResponse("9.01", raw)
    }

    @Test
    fun parseProfileResponsePrefersCombThenDtm2ThenDtm25() {
        val raw =
            """
            [
              {"alts": {"COMB": 555.5, "DTM2": 554.0, "DTM25": 550.0}},
              {"alts": {"DTM2": 610.2, "DTM25": 605.0}},
              {"alts": {"DTM25": 700.0}},
              {"alts": {}}
            ]
            """
                .trimIndent()
        val hs = parseProfileResponse(raw)
        assertEquals(4, hs.size)
        assertEquals(555.5, hs[0], 1e-6)
        assertEquals(610.2, hs[1], 1e-6)
        assertEquals(700.0, hs[2], 1e-6)
        assertTrue(hs[3].isNaN())
    }

    @Test
    fun buildProfileRequestBodyUsesExactPlainFormMediaTypeWithoutCharsetAndThinsTo300() {
        val pts = List(450) { i -> HikePoint(7.43 + i * 0.0001, 46.94 + i * 0.0001) }
        val body = buildProfileRequestBody(pts)

        // Swisstopo profile.json returns HTTP 415 if "; charset=utf-8" is present!
        assertEquals("application/x-www-form-urlencoded", body.contentType()?.toString())

        val buffer = Buffer()
        body.writeTo(buffer)
        val encoded = buffer.readUtf8()
        val params =
            encoded.split('&').associate { pair ->
                val idx = pair.indexOf('=')
                pair.substring(0, idx) to URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
            }
        assertEquals("2056", params["sr"])
        assertEquals("300", params["nb_points"])

        val geom = JSONObject(params["geom"]!!)
        assertEquals("LineString", geom.getString("type"))
        val coords = geom.getJSONArray("coordinates")
        assertEquals(300, coords.length())
        val firstLv95 = coords.getJSONArray(0)
        assertTrue(firstLv95.getDouble(0) in 2_590_000.0..2_610_000.0)
        assertTrue(firstLv95.getDouble(1) in 1_190_000.0..1_210_000.0)
    }

    @Test
    fun sanitizeLangAndFeatureIdValidation() {
        assertEquals("de", sanitizeLang(" DE "))
        assertEquals("fr", sanitizeLang("fr"))
        assertEquals("en", sanitizeLang("es"))

        assertTrue(isValidFeatureId("2.09"))
        assertTrue(isValidFeatureId("379.00"))
        assertFalse(isValidFeatureId(""))
        assertFalse(isValidFeatureId("../etc/passwd"))
        assertFalse(isValidFeatureId("2.09/extra"))
        assertFalse(isValidFeatureId("2.09?foo=bar"))
    }
}
