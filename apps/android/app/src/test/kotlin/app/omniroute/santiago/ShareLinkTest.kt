package app.omniroute.santiago

import app.omniroute.santiago.api.IncomingLink
import app.omniroute.santiago.api.ShareLink
import app.omniroute.santiago.api.SharedPlace
import app.omniroute.santiago.api.SharedTrip
import java.nio.charset.StandardCharsets
import java.util.Base64
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ShareLinkTest {
    @Test
    fun roundTripsSharedTripWithExactCompactJsonSchemaAndUnpaddedBase64Url() {
        val original =
            SharedTrip(
                version = 1,
                from = SharedPlace(id = "8507000", name = "Bern", lat = 46.9488, lon = 7.4391),
                to = SharedPlace(id = "8503000", name = "Zürich HB", lat = 47.3779, lon = 8.5402),
                via = listOf(SharedPlace(id = "8500218", name = "Olten", lat = 47.3519, lon = 7.9077)),
                atEpochSec = 1767000000L,
                arriveBy = false,
                wantedRides = listOf("IC8|8507000|1767000000|8503000"),
            )

        val token = ShareLink.encodeToken(original)
        assertFalse("Base64url token must be unpadded", token.contains('='))
        assertFalse(token.contains('+'))
        assertFalse(token.contains('/'))

        val jsonText = String(Base64.getUrlDecoder().decode(token), StandardCharsets.UTF_8)
        assertTrue(jsonText.contains("\"v\":1"))
        assertTrue(jsonText.contains("\"f\":"))
        assertTrue(jsonText.contains("\"t\":"))
        assertTrue(jsonText.contains("\"via\":"))
        assertTrue(jsonText.contains("\"at\":1767000000"))
        assertTrue(jsonText.contains("\"ab\":false"))
        assertTrue(jsonText.contains("\"w\":[\"IC8|8507000|1767000000|8503000\"]"))

        val decoded = ShareLink.decodeToken(token)
        assertEquals(original, decoded)
        assertEquals("st:8507000|1767000000|st:8503000|IC8", decoded?.toKanteWantedRides())
    }

    @Test
    fun matchesSharedCrossPlatformFixtureVectorsAndHandlesOpaqueCustomSchemeUris() {
        val fixtureFile = java.io.File("../../../shared/fixtures/share-links.json")
        assertTrue("Expected shared fixture at ${fixtureFile.canonicalPath}", fixtureFile.isFile)
        val root = org.json.JSONObject(fixtureFile.readText(StandardCharsets.UTF_8))
        val vectors = root.getJSONArray("vectors")
        assertTrue(vectors.length() >= 2)
        for (i in 0 until vectors.length()) {
            val vec = vectors.getJSONObject(i)
            val payloadJson = vec.getJSONObject("payload").toString()
            val expectedWanted = vec.getString("expectedWantedRides")
            val token = encodeRaw(payloadJson)
            val decoded = ShareLink.decodeToken(token)
            assertNotNull("Failed to decode fixture ${vec.getString("name")}", decoded)
            assertEquals(expectedWanted, decoded?.toKanteWantedRides())
            val roundTrip = ShareLink.decodeToken(ShareLink.encodeToken(decoded!!))
            assertEquals(decoded, roundTrip)
        }

        // Opaque custom-scheme URI must never crash with UnsupportedOperationException
        val opaque = ShareLink.parseUri("santiago:opaque-payload")
        assertTrue(opaque is IncomingLink.Invalid)
    }

    @Test
    fun createsSharedTripFromProtoJourneyAndParsesHashAndQueryUrls() {
        val journey = TestFixtures.directJourney()
        val trip = ShareLink.fromJourney(journey, TestFixtures.bern, TestFixtures.zurich, listOf(TestFixtures.olten))

        assertEquals("Bern", trip.from?.name)
        assertEquals("Zürich HB", trip.to.name)
        assertEquals(1, trip.via.size)
        assertEquals(listOf("IC8|8507000|1767000000|8503000"), trip.wantedRides)

        val hashUrl = ShareLink.encodeUrl(trip)
        assertTrue(hashUrl.startsWith("${ShareLink.DEFAULT_BASE_URL}#trip="))
        val parsedHash = ShareLink.parseUri(hashUrl)
        assertTrue(parsedHash is IncomingLink.Trip)
        assertEquals(trip, (parsedHash as IncomingLink.Trip).sharedTrip)

        val token = ShareLink.encodeToken(trip)
        val parsedQuery = ShareLink.parseUri("https://justmycode37.github.io/Santiago-de-Claude/?trip=$token")
        assertTrue(parsedQuery is IncomingLink.Trip)
        assertEquals(trip, (parsedQuery as IncomingLink.Trip).sharedTrip)

        val parsedScheme = ShareLink.parseUri("santiago://trip?trip=$token")
        assertTrue(parsedScheme is IncomingLink.Trip)
        assertEquals(trip, (parsedScheme as IncomingLink.Trip).sharedTrip)
    }

    @Test
    fun parsesShortcutsBoardGeoAndSharedTextLinks() {
        assertEquals(
            IncomingLink.Shortcut("home"),
            ShareLink.parseUri("https://justmycode37.github.io/Santiago-de-Claude/#go=home"),
        )
        assertEquals(
            IncomingLink.Shortcut("work"),
            ShareLink.parseUri("https://justmycode37.github.io/Santiago-de-Claude/#go=work"),
        )
        assertEquals(
            IncomingLink.Board(null),
            ShareLink.parseUri("https://justmycode37.github.io/Santiago-de-Claude/#go=departures"),
        )
        assertEquals(
            IncomingLink.Board("8507000"),
            ShareLink.parseUri("https://justmycode37.github.io/Santiago-de-Claude/#go=board&id=8507000"),
        )
        assertEquals(
            IncomingLink.Board("8503000"),
            ShareLink.parseUri("santiago://board?id=8503000"),
        )

        val geo = ShareLink.parseUri("geo:46.9488,7.4391?q=46.9488,7.4391(Bern%20Bahnhof)")
        assertTrue(geo is IncomingLink.Destination)
        val dest = (geo as IncomingLink.Destination).place
        assertEquals("Bern Bahnhof", dest.name)
        assertEquals(46.9488, dest.lat!!, 1e-4)
        assertEquals(7.4391, dest.lon!!, 1e-4)

        val sharedPlain = ShareLink.parseSharedText("Zürich HB")
        assertEquals(IncomingLink.SearchQuery("Zürich HB"), sharedPlain)

        val trip = SharedTrip(to = SharedPlace(id = "8503000", name = "Zürich HB"))
        val embedded = ShareLink.parseSharedText("Take this train: ${ShareLink.encodeUrl(trip)}")
        assertTrue(embedded is IncomingLink.Trip)
        assertEquals("Zürich HB", (embedded as IncomingLink.Trip).sharedTrip.to.name)
    }

    @Test
    fun rejectsMalformedPaddedOversizedWrongVersionAndInvalidCoordinateTokens() {
        assertNull(ShareLink.decodeToken(""))
        assertNull(ShareLink.decodeToken("not-valid-json"))
        assertNull(ShareLink.decodeToken("a".repeat(9_000)))

        // Padded base64 must be rejected (25 bytes -> requires '=' padding)
        val rawValid = """{"v":1,"t":{"n":"Bern!"}}"""
        val padded = Base64.getUrlEncoder().encodeToString(rawValid.toByteArray())
        assertTrue(padded.contains('='))
        assertNull(ShareLink.decodeToken(padded))

        // Unsupported version
        val wrongVersion = encodeRaw("""{"v":2,"t":{"n":"Bern"}}""")
        assertNull(ShareLink.decodeToken(wrongVersion))

        // Out-of-range coordinates
        val badCoords = encodeRaw("""{"v":1,"t":{"n":"Mars","y":120.0,"x":7.0}}""")
        assertNull(ShareLink.decodeToken(badCoords))

        // Half-specified coordinates (lat without lon)
        val halfCoords = encodeRaw("""{"v":1,"t":{"n":"Bern","y":46.9}}""")
        assertNull(ShareLink.decodeToken(halfCoords))

        // Bad trip URL surfaces IncomingLink.Invalid
        val invalidUri = ShareLink.parseUri("https://justmycode37.github.io/Santiago-de-Claude/#trip=%%%bad%%%")
        assertNotNull(invalidUri)
        assertTrue(invalidUri is IncomingLink.Invalid)

        // Blank destination name or too many via stops must be rejected
        val blankName = encodeRaw("""{"v":1,"t":{"n":"   "}}""")
        assertNull(ShareLink.decodeToken(blankName))

        val nineVias = (1..9).joinToString(",") { """{"n":"Stop $it"}""" }
        val tooManyVia = encodeRaw("""{"v":1,"t":{"n":"Bern"},"via":[$nineVias]}""")
        assertNull(ShareLink.decodeToken(tooManyVia))
    }

    @Test
    fun parsesGeoVariantsAndSantiagoSchemeShortcuts() {
        val plainGeo = ShareLink.parseUri("geo:47.3779,8.5402")
        assertTrue(plainGeo is IncomingLink.Destination)
        assertEquals(47.3779, (plainGeo as IncomingLink.Destination).place.lat!!, 1e-4)

        val queryOnlyGeo = ShareLink.parseUri("geo:0,0?q=Luzern")
        assertEquals(IncomingLink.SearchQuery("Luzern"), queryOnlyGeo)

        val badGeo = ShareLink.parseUri("geo:invalid")
        assertTrue(badGeo is IncomingLink.Invalid)

        assertEquals(IncomingLink.Shortcut("home"), ShareLink.parseUri("santiago://home"))
        assertEquals(IncomingLink.Shortcut("work"), ShareLink.parseUri("santiago://work"))
        assertEquals(IncomingLink.Board(null), ShareLink.parseUri("santiago://departures"))
    }

    private fun encodeRaw(json: String): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(json.toByteArray(StandardCharsets.UTF_8))
}
