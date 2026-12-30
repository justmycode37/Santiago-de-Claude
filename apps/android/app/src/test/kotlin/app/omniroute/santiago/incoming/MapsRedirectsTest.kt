package app.omniroute.santiago.incoming

import app.omniroute.santiago.kante.SharedRules
import java.io.IOException
import java.net.URLEncoder
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

/** All redirects are supplied locally. Tests never contact a real shortener or follow a URL. */
class MapsRedirectsTest {
    @get:Rule val rules = SharedRules.use()

    private val short = "https://maps.app.goo.gl/AbC123"
    private val point = "https://www.google.com/maps/place/Bern/@46.9480,7.4474,17z"

    @Test
    fun detectsOnlyStandaloneMapsShortLinks() {
        assertEquals(short, shortMapsUrl("Dropped pin\n$short).")?.toString())
        assertEquals("https://goo.gl/maps/X", shortMapsUrl("Bern:https://goo.gl/maps/X!")?.toString())
        for (bad in
            listOf(
                "http://maps.app.goo.gl/AbC123",
                "https://maps.app.goo.gl/",
                "https://maps.app.goo.gl.evil.example/AbC123",
                "https://www.goo.gl/maps/X",
                "https://goo.gl/maps/../unrelated",
                "https://goo.gl/maps/%2E%2E/unrelated",
                "https://maps.app.goo.gl//outside",
                "https://maps.app.goo.gl/%2F%2Fevil.example",
                "https://goo.gl/somewhere/X",
                "https://goo.gl/maps/",
                "https://goo.gl/maps2/X",
                "https://maps.app.goo.gl:8080/AbC123",
                "https://x@maps.app.goo.gl/AbC123",
                "https://maps.app.goo.gl@outside.example/AbC123",
                "https://maps.app.goo.gl./AbC123",
                "https://outside.example/redirect?target=$short",
                "a".repeat(4_001) + short,
            )) assertNull(bad.take(90), shortMapsUrl(bad))
    }

    @Test
    fun malformedUnicodeInAnIntentOrRedirectCannotReachTheHttpClient() = runBlocking {
        for (broken in listOf("\ud800", "\udc00")) {
            assertNull(shortMapsUrl("$short?label=$broken"))
            assertNull(expandShortMap(short) { "https://maps.google.com/?q=$broken" })
            assertNull(sharedPlace(SharedFields(text = "Station $broken")))
        }
        val valid = "Bahnhof \ud83d\ude89"
        assertEquals(valid, sharedPlace(SharedFields(text = valid))?.query)
        assertEquals("Bahnhof ", valid.bounded(9))
    }

    @Test
    fun followsAllowedRelativeRedirectsButDoesNotFetchTheFinalMap() = runBlocking {
        val requests = mutableListOf<String>()
        val result =
            expandShortMap("Meet at Bern\n$short") { url ->
                requests.add(url.toString())
                if (requests.size == 1) "/second" else point
            }
        assertEquals(listOf(short, "https://maps.app.goo.gl/second"), requests)
        assertEquals(point, result)
    }

    @Test
    fun permitsKnownMapsHopsButDoesNotLookUpUnverifiedDomains() = runBlocking {
        val intermediate = "https://www.google.ch/maps/redirect"
        val calls = mutableListOf<String>()
        assertEquals(
            point,
            expandShortMap(short) {
                calls.add(it.toString())
                if (calls.size == 1) intermediate else point
            },
        )
        assertEquals(listOf(short, intermediate), calls)
        calls.clear()
        assertNull(
            expandShortMap(short) {
                calls.add(it.toString())
                "https://maps.google.zzz/redirect"
            },
        )
        assertEquals(listOf(short), calls)
    }

    @Test
    fun supportsCountryDomainsAndExtractsConsentLocally() = runBlocking {
        val target = "https://maps.google.co.uk/?q=46.9480%2C7.4474"
        val wrapper = "https://consent.google.ch/m?continue=" + URLEncoder.encode(target, "UTF-8")
        val requests = mutableListOf<String>()
        val result =
            expandShortMap(short) {
                requests.add(it.toString())
                wrapper
            }
        assertEquals(listOf(short), requests)
        assertEquals(target, result)
        val direct = "https://www.google.ch/maps/search/?api=1&query=Bundesplatz+3+Bern"
        assertEquals(direct, expandShortMap(short) { direct })
    }

    @Test
    fun unsafeRedirectsAreNeitherReturnedNorFollowed() = runBlocking {
        val unsafe =
            listOf(
                "http://maps.google.com/?q=47.2,8.5",
                "https://maps.google.com.evil.example/?q=47.2,8.5",
                "https://www.google.xyz.ch/maps/place/Bern",
                "https://evil.example/maps/@47.2,8.5",
                "https://www.google.com:9443/maps/place/Bern",
                "https://www.google.com@evil.example/maps/place/Bern",
                "https://evil.example@www.google.com/maps/place/Bern",
                "https://evil.example\\@www.google.com/maps/place/Bern",
                "https://www.google.com/%2fmaps/place/Bern",
                "https://www.google.com/redirect?q=47.2,8.5",
                "//127.0.0.1/maps/?q=47.2,8.5",
                "https://[::1]/",
                "https://goo.gl/other/",
                "content://example.org/data",
                "file:///tmp/xyz",
                "intent://maps/#Intent;end",
                "javascript:alert(0)",
                "data:text/plain,Bern",
                "geo:47.2,8.5",
                "not a link",
                "",
                "@".repeat(4_001),
            )
        for (bad in unsafe) {
            var count = 0
            assertNull(
                bad.take(100),
                expandShortMap(short) {
                    count++
                    bad
                },
            )
            assertEquals(bad.take(100), 1, count)
        }
    }

    @Test
    fun aConsentWrapperCannotAuthorizeAnotherHostOrScheme() = runBlocking {
        val unsafe =
            listOf(
                "https://evil.example/?q=47.2,8.5",
                "http://maps.google.ch/?q=47.2,8.5",
                "https://maps.google.ch:8000/?q=47.2,8.5",
                "https://www.google.com@outside.example/maps",
                "https://consent.google.ch/?continue=https://maps.google.ch/",
                "//www.google.ch/maps",
                "https://www.google.ch/redirect?q=47.2,8.5",
                "intent://www.google.ch/maps",
            )
        for (target in unsafe) {
            var requests = 0
            val wrapper = "https://consent.google.com/m?continue=" + URLEncoder.encode(target, "UTF-8")
            assertNull(
                target,
                expandShortMap(short) {
                    requests++
                    wrapper
                },
            )
            assertEquals(1, requests)
        }
    }

    @Test
    fun capsAndDeDuplicatesHops() = runBlocking {
        var requests = 0
        assertNull(expandShortMap(short) { "/hop" + ++requests })
        assertEquals(4, requests)
        requests = 0
        assertNull(
            expandShortMap(short) {
                requests++
                short
            },
        )
        assertEquals(1, requests)
        assertNull(expandShortMap(short) { null })
        assertNull(expandShortMap(short) { throw IOException("offline") })
    }

    @Test
    fun ordinaryLinksDoNotUseTheNetworkAndCancellationPropagates() = runBlocking {
        assertNull(expandShortMap(point) { error("Do not send a map address over the network") })
        try {
            expandShortMap(short) { throw CancellationException("new intent") }
            fail("Cancellation must propagate")
        } catch (_: CancellationException) {
            // The old intent cannot replace a more recent choice.
        }
    }
}
