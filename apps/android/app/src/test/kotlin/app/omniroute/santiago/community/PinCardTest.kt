package app.omniroute.santiago.community

import java.io.InputStream
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The compact card of a tapped pin, and the store reads it stands on. */
class PinCardTest {
    @Test
    fun mappedHoursKeepTimesAndQuotedNotesInEachLanguage() {
        val hours = "Mo-Th 06:00-24:00, Fr-Sa 06:00-02:30, Su 06:00-24:00"
        assertEquals(
            "Lu-Je 06:00-24:00, Ve-Sa 06:00-02:30, Di 06:00-24:00",
            displayMappedHours(hours, "fr-CH"),
        )
        assertEquals(
            "Di,Mi 09:00-17:00 \"Mo oder Fr\"",
            displayMappedHours("Tu,We 09:00-17:00 \"Mo oder Fr\"", "de"),
        )
        assertEquals("Festivi chiuso", displayMappedHours("PH off", "it"))
        assertEquals(hours, displayMappedHours(hours, "en"))
    }

    private val now = parseThrough("2026-12-16T12:00:00+01:00")!!
    private val cats =
        listOf(
            listOf("toilets", "wc", 2, "Public toilet"),
            listOf("health", "cross", 2, "Pharmacy"),
        )
    private val rows =
        listOf(
            SampleRow(
                7.439,
                46.948,
                0,
                "Bahnhofplatz WC",
                mapOf(
                    "a" to "Bahnhofplatz 1, 3011 Bern",
                    "f" to "yes",
                    "pr" to "CHF 1.00",
                    "w" to "yes",
                    "tw" to "yes",
                    "e" to 1,
                    "c" to 1,
                    "h" to "24/7",
                ),
            ),
            SampleRow(7.4430, 46.9520, 0, null, mapOf("f" to "no", "k" to "key")),
            SampleRow(
                7.4410,
                46.9500,
                1,
                "Apotheke am Bahnhof",
                mapOf("p" to "+41 31 123 45 67", "u" to "https://www.apotheke.example/bern", "s" to 1),
            ),
        )
    private val view = GeoBox(7.43, 46.94, 7.45, 46.96)

    private class CountingAssets(private val inner: MemoryAssets) : AssetSource {
        val opened = CopyOnWriteArrayList<String>()

        override fun open(path: String): InputStream {
            opened += path
            return inner.open(path)
        }
    }

    private fun engineOf(vararg events: JSONObject): Pair<CommunityEngine, CountingAssets> {
        val files = MemoryAssets()
        files["public/map-places/index.json"] =
            indexJson(
                "v1",
                cats,
                listOf(listOf("t", 7.375, 46.875, 7.5, 47.0, rows.size)),
                listOf("OpenStreetMap", "Stadt Bern"),
            )
        files["public/map-places/t.c.json"] = tileJson("v1", rows)
        files[CommunityEngine.EVENTS_FILE] = eventsFile(*events)
        val counting = CountingAssets(files)
        return CommunityEngine(counting, CommunitySettings(MemoryValues())) { now } to counting
    }

    private fun pinsOf(engine: CommunityEngine, group: String) =
        Pins.places(engine.places, setOf(group), 46.949, 7.44, view)

    // ---------- a place's card, at once ----------

    @Test
    fun `a pin whose tile is in memory has its whole card at once and no file is read for it`() {
        val (engine, files) = engineOf()
        val pin = pinsOf(engine, "toilets").first { it.name == "Bahnhofplatz WC" } // (the map read the tile to make it)
        val reads = files.opened.size
        val card = pinCardNow(engine, pin)
        assertEquals("no file for a tap", reads, files.opened.size)
        assertTrue(card.complete)
        assertFalse(card.isEvent)
        assertEquals("Bahnhofplatz WC", card.title)
        assertEquals("Public toilet", card.subtitle)
        assertEquals(
            listOf("Fee CHF 1.00", "Wheelchair accessible", "Wheelchair toilet", "Eurokey", "Baby changing"),
            card.tags,
        )
        assertEquals(listOf("Address", "Open"), card.lines.map { it.label })
        assertEquals("OpenStreetMap", card.source)
        assertEquals(PlaceCatalog.glyphs["wc"], card.style!!.glyph)
        assertFalse(card.translateTitle) // a name is never put through the translator
    }

    @Test
    fun `a pin whose tile is not in memory shows what the pin says, then the record from the files`() {
        val (warm, _) = engineOf()
        val pin = pinsOf(warm, "health").first { it.name == "Apotheke am Bahnhof" }
        val (cold, files) = engineOf()
        val first = pinCardNow(cold, pin)
        assertTrue("nothing was read for the first frame: ${files.opened}", files.opened.isEmpty())
        assertFalse(first.complete)
        assertEquals("Apotheke am Bahnhof", first.title)
        assertEquals("Pharmacy", first.subtitle)
        assertEquals(
            "tel:+41311234567",
            first.lines.first { it.label == "Phone" }.link,
        ) // the pin carries the phone and the page

        val whole = pinCardFull(cold, pin)
        assertTrue(whole.complete)
        assertEquals("Stadt Bern", whole.source)
        assertEquals("apotheke.example", whole.lines.first { it.label == "Website" }.value)
        // and from then on the first frame has it
        assertTrue(pinCardNow(cold, pin).complete)
    }

    @Test
    fun `an unnamed toilet is called by its kind, once, like the web card`() {
        val (engine, _) = engineOf()
        val pin = pinsOf(engine, "toilets").first { it.name == "Public toilet" }
        val card = pinCardNow(engine, pin)
        assertEquals("Public toilet", card.title)
        assertNull(card.subtitle)
        assertEquals(listOf("Free", "Key needed"), card.tags)
    }

    @Test
    fun `the app's own words are marked for the app's language and names are not`() {
        val (engine, _) = engineOf()
        val open =
            pinCardNow(engine, pinsOf(engine, "toilets").first { it.name == "Bahnhofplatz WC" }).lines.first {
                it.label == "Open"
            }
        assertEquals("Day and night", open.value)
        assertTrue(open.translate)
        val address =
            pinCardNow(engine, pinsOf(engine, "toilets").first { it.name == "Bahnhofplatz WC" }).lines.first {
                it.label == "Address"
            }
        assertFalse(address.translate)
    }

    @Test
    fun `a pin that is not a place of the tiles still gets a card`() {
        val (engine, _) = engineOf()
        val card = pinCardNow(engine, testPlace(placeId("toilets", 7.0, 46.0)))
        assertEquals("x", card.title)
        assertFalse(card.complete)
        assertTrue(pinCardFull(engine, testPlace(placeId("toilets", 7.0, 46.0))).complete) // nothing more to come
    }

    // ---------- an event's card ----------

    private fun eventsAtADoor() =
        arrayOf(
            eventJson("a", "food", title = "Soup night", lon = 7.44, lat = 46.95, tags = listOf("free-food")) {
                put("image", "event-images/a.webp")
            },
            eventJson("b", lon = 7.44, lat = 46.95),
            eventJson("gone", lon = 7.44, lat = 46.95, through = "2026-12-01T23:59:59+01:00"),
        )

    private fun eventPin(engine: CommunityEngine) =
        engine.pins(46.95, 7.44, GeoBox(7.43, 46.94, 7.48, 46.98), events = true, places = false).first()

    @Test
    fun `an event pin shows what the pin says until the events are read, then the whole card`() {
        val (warm, _) = engineOf(*eventsAtADoor())
        val pin = eventPin(warm)
        assertEquals("ev:a", pin.id)

        val (cold, files) = engineOf(*eventsAtADoor())
        assertNull(cold.cachedEvents())
        val first = pinCardNow(cold, pin)
        assertTrue(files.opened.isEmpty())
        assertTrue(first.isEvent)
        assertFalse(first.complete)
        assertEquals("Soup night", first.title)
        assertFalse(first.translateTitle) // the pin's text is in the app's language already
        assertEquals("Community meal", first.subtitle)
        assertEquals(pin.detail, first.lines.single().value)

        val whole = pinCardFull(cold, pin)
        assertTrue(whole.complete)
        assertTrue(whole.translateTitle)
        assertEquals("event-images/a.webp", whole.photo)
        assertEquals("example.org", whole.source)
        assertEquals(listOf("Tuesdays", "Venue, Street 1, Zürich", DEFAULT_COST), whole.lines.take(3).map { it.value })
        assertEquals(listOf(true, false, true), whole.lines.take(3).map { it.translate })
        // two events are on at this door (the one that is over does not count)
        assertEquals(PlaceLine("Events at this map pin", "2"), whole.lines.last())
        assertNotNull(cold.cachedEvents())
        assertTrue(pinCardNow(cold, pin).complete) // now at once
    }

    @Test
    fun `directions to an event with only its town known name the town area`() {
        val (engine, _) = engineOf(eventJson("t", title = "Town fair") { put("areaOnly", true) })
        val pin = eventPin(engine)
        val card = pinCardFull(engine, pin)
        assertEquals("Town fair (Zürich area)", directionsTarget(card, "area").name)
        assertTrue(card.lines.any { it.value.startsWith("Only the town is known") && it.translate })
        assertEquals(pin.pos, directionsTarget(card, "area").pos)
        // a place, or an event at its venue, is just the pin
        val (plain, _) = engineOf(eventJson("v", title = "Venue fair"))
        val venuePin = eventPin(plain)
        assertEquals(venuePin, directionsTarget(pinCardFull(plain, venuePin), "area"))
    }

    @Test
    fun `an event that is gone from the files still has the card of its pin`() {
        val (warm, _) = engineOf(*eventsAtADoor())
        val pin = eventPin(warm)
        val (empty, _) = engineOf()
        val card = pinCardFull(empty, pin)
        assertTrue(card.complete)
        assertEquals("Soup night", card.title)
    }

    // ---------- a sheet opened on a pin ----------

    @Test
    fun `a sheet opened on a pin starts on its page, never on the list`() {
        assertEquals(SheetStart("abc", null), sheetStartOf(testPlace("ev:abc")))
        val place = testPlace(placeId("toilets", 7.439, 46.948))
        assertEquals(SheetStart(null, place), sheetStartOf(place))
        assertEquals(SheetStart(null, null), sheetStartOf(testPlace("st:1")))
        assertEquals(SheetStart(null, null), sheetStartOf(testPlace("pl:broken")))
        assertEquals(SheetStart(null, null), sheetStartOf(null))
    }

    // ---------- the store under a tap ----------

    private fun twoTiles(slow: () -> Unit = {}, count: AtomicInteger = AtomicInteger()): PlaceStore {
        val files = MemoryAssets()
        files["public/map-places/index.json"] =
            indexJson(
                "v1",
                cats,
                listOf(
                    listOf("fast", 7.375, 46.875, 7.5, 47.0, rows.size),
                    listOf("slow", 8.0, 47.0, 8.125, 47.125, 1),
                    listOf("third", 9.0, 47.0, 9.125, 47.125, 1),
                ),
            )
        files["public/map-places/fast.c.json"] = tileJson("v1", rows)
        files["public/map-places/slow.c.json"] = tileJson("v1", listOf(SampleRow(8.01, 47.01, 0, "Far WC")))
        files["public/map-places/third.c.json"] = tileJson("v1", listOf(SampleRow(9.01, 47.01, 1, "Third pharmacy")))
        return PlaceStore({ path ->
            if (path.endsWith("fast.c.json")) count.incrementAndGet()
            if (path.endsWith("slow.c.json")) slow()
            files.open(path)
        })
    }

    @Test
    fun `what is in memory is found without any file`() {
        val store = twoTiles()
        assertNull("the index is not loaded yet", store.cachedIndex())
        assertNull(store.cachedPlaceAt(7.439, 46.948))
        assertNotNull(store.placeAt(7.439, 46.948))
        assertNotNull(store.cachedIndex())
        assertEquals("Bahnhofplatz WC", store.cachedPlaceAt(7.439, 46.948)!!.row.name)
        assertNull(store.cachedPlaceAt(7.5, 46.9))
        assertNull("another tile that was never read", store.cachedPlaceAt(8.01, 47.01))
    }

    @Test
    fun `a tile that is slow to read holds up neither what is loaded nor another tile`() {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val store =
            twoTiles(
                slow = {
                    started.countDown()
                    release.await(10, TimeUnit.SECONDS)
                },
            )
        assertNotNull(store.tile("fast"))
        val slow = thread { store.tile("slow") }
        assertTrue(started.await(5, TimeUnit.SECONDS))

        val ok = AtomicBoolean(false)
        val done = CountDownLatch(1)
        thread {
            ok.set(
                store.cachedPlaceAt(7.439, 46.948) != null &&
                    store.tile("fast") != null &&
                    store.index() != null &&
                    store.tile("third") != null &&
                    store.placeAt(7.439, 46.948) != null,
            )
            done.countDown()
        }
        val finished = done.await(3, TimeUnit.SECONDS)
        release.countDown()
        slow.join(5000)
        assertTrue("a card waited for a tile it does not need", finished)
        assertTrue(ok.get())
        assertNotNull(store.cachedTile("slow"))
    }

    @Test
    fun `callers that want the same tile at the same time read it once`() {
        val reads = AtomicInteger()
        val store = twoTiles(count = reads)
        store.index()
        val go = CountDownLatch(1)
        val results = CopyOnWriteArrayList<Boolean>()
        val threads =
            List(8) {
                thread {
                    go.await()
                    results += store.tile("fast") != null
                }
            }
        go.countDown()
        threads.forEach { it.join(5000) }
        assertEquals(List(8) { true }, results.toList())
        assertEquals(1, reads.get())
    }

    @Test
    fun `only the last tiles used are kept`() {
        val files = MemoryAssets()
        files["public/map-places/index.json"] =
            indexJson(
                "v1",
                cats,
                listOf("a", "b", "c").mapIndexed { i, k -> listOf(k, 7.0 + i, 46.0, 7.5 + i, 46.5, 1) },
            )
        listOf("a", "b", "c").forEach {
            files["public/map-places/$it.c.json"] = tileJson("v1", listOf(SampleRow(7.1, 46.1, 0, it)))
        }
        val store = PlaceStore(files, keep = 2)
        store.tile("a")
        store.tile("b")
        store.tile("a") // a is used again: b is the one that goes
        store.tile("c")
        assertNotNull(store.cachedTile("a"))
        assertNull(store.cachedTile("b"))
        assertNotNull(store.cachedTile("c"))
        assertNotNull("a tile that went is read again", store.tile("b"))
    }

    @Test
    fun `a missing tile or index leaves the cached lookups empty`() {
        val empty = PlaceStore(MemoryAssets())
        assertNull(empty.cachedPlaceAt(7.0, 46.0))
        assertNull(empty.placeAt(7.0, 46.0))
        assertNull(empty.cachedTile("x"))
    }
}
