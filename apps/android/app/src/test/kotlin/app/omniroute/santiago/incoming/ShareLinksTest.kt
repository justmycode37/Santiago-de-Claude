package app.omniroute.santiago.incoming

import app.omniroute.santiago.SITE
import app.omniroute.santiago.kante.ENGINE
import app.omniroute.santiago.kante.coord
import java.net.URI
import kante.v1.Place
import org.junit.Assert.*
import org.junit.Test

class ShareLinksTest {
    @Test
    fun directAndShareTargetFields() {
        assertEquals(SharedFields(text = "geo:47.1,8.2"), sharedIn("#go=share&text=geo%3A47.1%2C8.2"))
        assertEquals(SharedFields(text = "Bern"), sharedIn("go=share&text=Bern"))
        val target = "?title=Zytglogge&text=&url=https%3A%2F%2Fexample.ch"
        assertEquals(SharedFields("Zytglogge", "", "https://example.ch"), sharedIn("", target))
        assertEquals(SharedFields(), sharedIn("#go=share"))
        assertNull(sharedIn("#settings", "?lang=de"))
        assertNull(sharedIn("#go=shared"))
        assertNull(sharedIn("#go=share2&text=Bern"))
    }

    @Test
    fun fragmentAndFirstOccurrenceWin() {
        assertEquals("Zürich", sharedIn("#go=share&text=Z%C3%BCrich", "?text=Bern")?.text)
        assertEquals("Bern", sharedIn("#go=share&text=Bern&text=Basel")?.text)
        assertEquals("Basel", sharedIn("", "?te%78t=Basel")?.text)
        assertEquals(4_000, sharedIn("#go=share&text=" + "a".repeat(100_000))?.text?.length)
    }

    @Test
    fun removeConsumedShareFieldsOnly() {
        assertEquals("", withoutShare("?text=Bern"))
        assertEquals("", withoutShare("?title=a&text=b&url=c"))
        assertEquals("?lang=de", withoutShare("?lang=de&text=b"))
        assertEquals("?debug&a=%20", withoutShare("?debug&a=%20"))
        assertEquals("?a=one+two&a=3", withoutShare("?a=one%20two&text=b&a=3"))
    }

    @Test
    fun onlyThePublishedSiteMaySupplyShareTargetFields() {
        assertEquals(SharedFields(text = "Bern"), sharedInApprovedLink(SITE + "?text=Bern"))
        assertEquals(SharedFields(text = "Basel"), sharedInApprovedLink(SITE + "?text=Bern#go=share&text=Basel"))
        assertEquals(SharedFields(title = "Biel"), sharedInApprovedLink(SITE + "index.html#go=share&title=Biel"))
        for (bad in
            listOf(
                "https://example.org/?text=Bern",
                "http://justmycode37.github.io/Santiago-de-Claude/#go=share&text=Bern",
                "https://justmycode37.github.io.evil.example/Santiago-de-Claude/?text=Bern",
                "https://justmycode37.github.io/Santiago-de-Claude-extra/?title=Lausanne",
                "https://user@justmycode37.github.io/Santiago-de-Claude/?text=Bern",
                "https://justmycode37.github.io:444/Santiago-de-Claude/?text=Bern",
                SITE + "?text=Bern#go=home",
                SITE + "?text=Bern#go=recent&id=48",
                SITE + "?text=Bern#r=abc",
                SITE + "?text=Bern#journey=abc",
                SITE + "?text=Bern#s=Ab3dE6fG9h",
            )) assertNull(bad, sharedInApprovedLink(bad))
    }

    @Test
    fun journeyLinksAreRecognizedBeforeMapsShares() {
        assertTrue(containsJourney("Trip. $ENGINE/s/Ab3dE6fG9h)."))
        assertTrue(containsJourney("Trip. " + SITE + "#r=Bern~Basel."))
        assertTrue(containsJourney(SITE + "#journey=test"))
        assertTrue(containsJourney(SITE + "#s=Ab3dE6fG9h"))
        assertFalse(containsJourney("$ENGINE/s/Ab3dE6fG9"))
        assertFalse(containsJourney("https://${URI(ENGINE).host}.example.org/s/Ab3dE6fG9h"))
        assertFalse(containsJourney("$ENGINE/s/Ab3dE6fG9h/extra"))
        assertFalse(containsJourney(SITE + "#go=share&text=Bern"))
    }

    @Test
    fun onlyTheServerMayHaveItsPort() {
        val host = URI(ENGINE).host
        assertEquals("/s/Ab3dE6fG9h", approvedHttps("$ENGINE/s/Ab3dE6fG9h")?.path)
        assertNull(approvedHttps("https://$host:8481/s/Ab3dE6fG9h"))
        assertNull(approvedHttps("https://maps.app.goo.gl:8480/x"))
        assertTrue(isServers(host.uppercase(), URI(ENGINE).port))
        assertFalse(isServers(host, 8481))
        assertFalse(containsJourney("https://$host:8481/s/Ab3dE6fG9h"))
    }

    @Test
    fun namedPinRoundTripsWithoutCopyingOtherFields() {
        val pos = coord(47.3702167, 8.5486192)
        val label = "Museum A+B & Zürich (Ost) #1"
        val place =
            Place.newBuilder().setPos(pos).setName(label).setId("private-place-id").setDetail("private-detail").build()
        val url = requireNotNull(placeShareUrl(place))
        assertTrue(url.startsWith(SITE + "#go=share&text=geo"))
        assertFalse(url.contains("private"))
        val fields = requireNotNull(sharedInApprovedLink(url))
        assertEquals(SharedPlace(at = pos, name = label), sharedPlace(fields))
        assertEquals(fields, embeddedPlace("Treffpunkt: $url."))
    }

    @Test
    fun anUnnamedPinRoundTripsAndAnInvalidPlaceHasNoLink() {
        val pos = coord(47.0, 8.0)
        val place = Place.newBuilder().setPos(pos).build()
        val url = requireNotNull(placeShareUrl(place))
        assertEquals(SharedPlace(at = pos), sharedPlace(requireNotNull(embeddedPlace(url))))
        assertNull(placeShareUrl(Place.getDefaultInstance()))
        assertNull(placeShareUrl(place.toBuilder().setPos(coord(0.0, 0.0)).build()))
        assertNull(placeShareUrl(place.toBuilder().setPos(coord(93.0, 8.0)).build()))
    }
}
