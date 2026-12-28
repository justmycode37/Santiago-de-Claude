package app.omniroute.santiago.incoming

import app.omniroute.santiago.SITE
import app.omniroute.santiago.kante.ENGINE
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import java.io.IOException
import java.util.concurrent.ConcurrentLinkedQueue
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.ReverseRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

class IncomingTest {
    private val short = "https://maps.app.goo.gl/AbC123"
    private val noExpansion: suspend (String) -> String? = { error("Unexpected short link resolution") }
    private val noReverse: suspend (Coord) -> String? = { error("Unexpected reverse lookup") }

    @Test
    fun anAddressIsSearchedRatherThanPickedAutomatically() = runBlocking {
        val result =
            resolveFields(
                SharedFields(text = "Kunsthaus Zürich\nHeimplatz 1\n8001 Zürich\nSchweiz"),
                noExpansion,
                noReverse,
            )
        assertEquals(Incoming.Query("Heimplatz 1, 8001 Zürich", "Kunsthaus Zürich"), result)
        assertEquals(
            Incoming.Query("Zytglogge"),
            resolveFields(SharedFields(title = "Zytglogge"), noExpansion, noReverse),
        )
        assertNull(resolveFields(SharedFields(), noExpansion, noReverse))
    }

    @Test
    fun anExplicitNameAndPinNeedNoLookup() = runBlocking {
        val result =
            resolveFields(
                SharedFields(text = "Kunsthaus Zürich\ngeo:47.37,8.54\n$short"),
                noExpansion,
                noReverse,
            )
                as Incoming.Destination
        assertEquals("Kunsthaus Zürich", result.place.name)
        assertEquals(coord(47.37, 8.54), result.place.pos)
        assertEquals(PlaceKind.PLACE_KIND_COORD, result.place.kind)
        assertEquals("", result.place.id)
    }

    @Test
    fun anUnnamedSwissPinUsesOnlyTheCoordinatesForItsLabel() = runBlocking {
        val fields = SharedFields(text = "Standort: https://maps.google.com/?q=46.9480,7.4474")
        val pos = coord(46.948, 7.4474)
        val requests = mutableListOf<Coord>()
        val result =
            resolveFields(fields, noExpansion) {
                requests.add(it)
                "Bundesplatz"
            }
                as Incoming.Destination
        assertEquals(listOf(pos), requests)
        assertEquals("Bundesplatz", result.place.name)
        assertEquals(pos, result.place.pos)
    }

    @Test
    fun nativeEntryPointUsesOnlyKanteReverseAndKeepsTheExactPin() = runBlocking {
        // Respond in the client before any network access, including DNS. Inspect the real
        // protocol messages and ensure nothing is sent for the subsequent text-only share.
        val requests = ConcurrentLinkedQueue<Pair<String, ReverseRequest>>()
        val http =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    val request = chain.request()
                    val payload = Buffer().also { requireNotNull(request.body).writeTo(it) }
                    payload.skip(5)
                    requests.add(request.url.encodedPath to ReverseRequest.parseFrom(payload.readByteArray()))
                    val response =
                        Place.newBuilder()
                            .setName("Bundesplatz")
                            .setId("wrong-id")
                            .setPos(coord(46.949, 7.448))
                            .build()
                            .toByteArray()
                    val trailer = "grpc-status:0\r\n".toByteArray()
                    val data =
                        Buffer()
                            .writeByte(0)
                            .writeInt(response.size)
                            .write(response)
                            .writeByte(128)
                            .writeInt(trailer.size)
                            .write(trailer)
                            .readByteArray()
                    Response.Builder()
                        .request(request)
                        .protocol(Protocol.HTTP_2)
                        .code(200)
                        .message("OK")
                        .header("Content-Type", "application/grpc-web+proto")
                        .body(data.toResponseBody())
                        .build()
                }
                .build()
        val client = KanteClient(http = http)
        val near = coord(47.37, 8.54)
        val result = resolveIncoming(client, "geo:46.948,7.4474", near = near) as Incoming.Destination
        assertEquals(coord(46.948, 7.4474), result.place.pos)
        assertEquals("Bundesplatz", result.place.name)
        assertEquals("", result.place.id)
        assertEquals(
            Incoming.Query("Spitalgasse 4, 3011 Bern"),
            resolveIncoming(client, "Spitalgasse 4, 3011 Bern", near = near),
        )
        assertNull(resolveIncoming(client, short, allowShortLinks = false))
        assertEquals(
            listOf("/kante.v1.Engine/Reverse" to ReverseRequest.newBuilder().setPos(result.place.pos).build()),
            requests.toList(),
        )
    }

    @Test
    fun aPinRemainsUsableOfflineAndNoForeignPinIsLookedUp() = runBlocking {
        val fields = SharedFields(text = "geo:46.948,7.4474")
        val offline = resolveFields(fields, noExpansion) { throw IOException("offline") } as Incoming.Destination
        assertEquals(coord(46.948, 7.4474), offline.place.pos)
        assertEquals("Dropped pin", offline.place.name)
        val other = resolveFields(SharedFields(text = "geo:48.85,2.35"), noExpansion, noReverse) as Incoming.Destination
        assertEquals(coord(48.85, 2.35), other.place.pos)
    }

    @Test
    fun failedShortLinkPreservesTheAddressOrReportsNoPlace() = runBlocking {
        val failed: suspend (String) -> String? = { null }
        val withAddress = SharedFields(text = "Museum\nHeimplatz 1, 8001 Zürich\n$short")
        assertEquals(
            Incoming.Query("Heimplatz 1, 8001 Zürich", "Museum"),
            resolveFields(withAddress, failed, noReverse),
        )
        assertNull(resolveFields(SharedFields(text = "Dropped pin\n$short"), failed, noReverse))
        assertNull(resolveFields(SharedFields(text = short), null, noReverse))
    }

    @Test
    fun resolvedCoordinatesAreNotLostToLongText() = runBlocking {
        val raw = SharedFields(text = short + "\n" + "-".repeat(8_000), title = "Kunsthaus")
        val result =
            resolveFields(
                raw,
                { text ->
                    assertEquals(short, text)
                    "https://www.google.com/maps/place/Kunsthaus/@47.37,8.54,17z"
                },
                noReverse,
            )
                as Incoming.Destination
        assertEquals("Kunsthaus", result.place.name)
        assertEquals(coord(47.37, 8.54), result.place.pos)
    }

    @Test
    fun aJourneyTakesPrecedenceOverAPinOrShortener() = runBlocking {
        val mixed = SharedFields(text = "Bern → Thun\n$short\n$ENGINE/s/Ab3dE6fG9h.")
        assertNull(resolveFields(mixed, noExpansion, noReverse))
        assertNull(
            resolveFields(SharedFields(text = "geo:47.37,8.54\n" + SITE + "#r=Bern~Basel"), noExpansion, noReverse),
        )
    }

    @Test
    fun embeddedPlaceLinkIsUnwrappedOnlyOnce() = runBlocking {
        val place = Place.newBuilder().setName("My café").setPos(coord(47.37, 8.54)).build()
        val link = requireNotNull(placeShareUrl(place))
        val result =
            resolveFields(SharedFields(text = "Meet here!\n$link"), noExpansion, noReverse) as Incoming.Destination
        assertEquals("My café", result.place.name)
        assertEquals(place.pos, result.place.pos)
        val nested = SITE + "#go=share&text=https%3A%2F%2Fmaps.app.goo.gl%2FX"
        assertNull(resolveFields(SharedFields(text = nested), noExpansion, noReverse))
    }

    @Test
    fun anUnsupportedSchemeCannotBecomeASearchOrTriggerResolution() = runBlocking {
        for (bad in
            listOf(
                "intent://maps/?q=Bern#Intent;end",
                "javascript:open('$short')",
                "file:///data/person",
                "content://example.org/person?address=Bern",
                "sms:123",
                "mailto:private@example.org",
                "tel:+410000000",
                "data:text/plain,geo:47.2,8.5",
                "android-app://example.org/",
                "Location: content://example.org/_/",
                "https://maps.google.com/?q=https%3A%2F%2Fexample.com%2Fprivate",
                "geo:0,0?q=https%3A%2F%2Fexample.com%2Fprivate",
                "geo:0,0?q=intent%3A%2F%2Fexample.org",
            )) {
            assertNull(bad, resolveFields(SharedFields(text = bad), noExpansion, noReverse))
        }
    }

    @Test
    fun cancellationShouldNotResurfaceThePreviousShare() = runBlocking {
        try {
            resolveFields(SharedFields(text = "geo:46.948,7.4474"), noExpansion) {
                throw CancellationException("a new intent is active")
            }
            fail("Expected cancellation")
        } catch (_: CancellationException) {
            // Don't reinterpret cancellation as an offline lookup.
        }
    }
}
