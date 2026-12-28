package app.omniroute.santiago.community

import java.io.File
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeNotNull
import org.junit.Test

class CommunityEngineTest {
    private val now = parseThrough("2026-12-16T12:00:00+01:00")!!

    private fun engine(vararg events: JSONObject, values: MemoryValues = MemoryValues()): CommunityEngine {
        val assets = MemoryAssets()
        assets[CommunityEngine.EVENTS_FILE] = eventsFile(*events)
        return CommunityEngine(assets, CommunitySettings(values)) { now }
    }

    @Test
    fun `events are read with their defaults and bad records are left out`() {
        val list =
            parseEvents(
                eventsFile(
                    eventJson("ok", "workshop", through = "2026-12-20T23:59:59+01:00") {
                        put("image", "event-images/a.webp")
                        put("imageSource", "https://example.org/x.jpg")
                    },
                    eventJson("remote-image") { put("image", "https://example.org/x.jpg") },
                    eventJson("dots") { put("image", "event-images/../../x.webp") },
                    eventJson("bad-kind", cat = "party"),
                    eventJson("far", lat = 999.0),
                    JSONObject().put("cat", "food").put("title", "no id"),
                ),
            )
        assertEquals(listOf("ok", "remote-image", "dots"), list.map { it.id })
        val ok = list[0]
        assertEquals(EventKind.WORKSHOP, ok.kind)
        assertEquals("Creative workshop", ok.category)
        assertEquals(DEFAULT_COST, ok.cost)
        assertEquals(DEFAULT_ATTENDANCE, ok.attendance)
        assertEquals("event-images/a.webp", ok.image)
        assertEquals("https://example.org/x.jpg", ok.imageSource)
        assertEquals(parseThrough("2026-12-20T23:59:59+01:00"), ok.through)
        assertNull(list[1].image) // an address is never loaded on the device
        assertNull(list[2].image)
        assertFalse(ok.areaOnly)
    }

    @Test
    fun `a text that is no date means the event goes on`() {
        assertNull(parseThrough(null))
        assertNull(parseThrough("soon"))
        assertEquals(
            java.time.Instant.parse("2026-12-20T22:59:59Z").toEpochMilli(),
            parseThrough("2026-12-20T23:59:59+01:00"),
        )
    }

    @Test
    fun `missing events file gives an empty list and no pins`() {
        val engine = CommunityEngine(MemoryAssets(), CommunitySettings(MemoryValues())) { now }
        assertEquals(emptyList<CommunityEvent>(), engine.allEvents())
        assertEquals(emptyList<Any>(), engine.pins(46.95, 7.44, null, events = true, places = false))
    }

    @Test
    fun `pins for events show the venues in view, the most useful first`() {
        val engine =
            engine(
                eventJson("a", "food", lon = 7.440, lat = 46.950, tags = listOf("free-food")),
                eventJson("b", lon = 7.440, lat = 46.950, tags = listOf("families")),
                eventJson("c", lon = 7.470, lat = 46.970),
                eventJson("gone", lon = 7.441, lat = 46.951, through = "2026-12-01T23:59:59+01:00"),
                eventJson("hidden", lon = 7.442, lat = 46.952, tags = listOf("newcomers", "language")),
            )
        val view = GeoBox(7.43, 46.94, 7.48, 46.98)
        val pins = engine.pins(46.95, 7.44, view, events = true, places = false)
        assertEquals(listOf("ev:a", "ev:c"), pins.map { it.id })
        assertTrue(pins[0].detail.endsWith("+1 more event"))
        assertEquals("food", pins[0].icon)
        assertEquals("Community meal", pins[0].category)
        assertEquals("https://example.org/a", pins[0].info.website)
    }

    @Test
    fun `no event in view shows the nearest ones so the map is never blank`() {
        val engine = engine(eventJson("near", lon = 7.50, lat = 46.95), eventJson("far", lon = 9.0, lat = 47.4))
        val pins = engine.pins(46.95, 7.44, GeoBox(7.43, 46.94, 7.45, 46.96), events = true, places = false)
        assertEquals(listOf("ev:near", "ev:far"), pins.map { it.id })
    }

    @Test
    fun `the filters the sheet saved decide which events the closed sheet's pins show`() {
        val values = MemoryValues()
        val engine =
            engine(
                eventJson("lang", "language", tags = listOf("language", "newcomers"), lon = 7.44, lat = 46.95),
                eventJson("food", "food", tags = listOf("free-food"), lon = 7.45, lat = 46.96),
                values = values,
            )
        val view = GeoBox(7.43, 46.94, 7.48, 46.98)
        assertEquals(listOf("ev:food"), engine.pins(46.95, 7.44, view, true, false).map { it.id })
        engine.settings.setFilters(EventFilters(newcomer = true))
        assertEquals(listOf("ev:lang"), engine.pins(46.95, 7.44, view, true, false).map { it.id })
    }

    @Test
    fun `search finds events by words and places by alias, nearest first`() {
        val assets = MemoryAssets()
        assets[CommunityEngine.EVENTS_FILE] =
            eventsFile(
                eventJson("far-cafe", title = "Language café", lon = 8.5, lat = 47.4, tags = listOf("language")),
                eventJson(
                    "near-cafe",
                    title = "Language café evening",
                    lon = 7.45,
                    lat = 46.95,
                    tags = listOf("language", "newcomers"),
                ),
                eventJson(
                    "old-cafe",
                    title = "Language café old",
                    tags = listOf("language"),
                    through = "2026-01-01T00:00:00+01:00",
                ),
            )
        val engine = CommunityEngine(assets, CommunitySettings(MemoryValues())) { now }
        val found = engine.search("language cafe", 46.95, 7.44, 10)
        // an event still on is found even when "New to Switzerland" is off; a past one is not
        assertEquals(listOf("ev:near-cafe", "ev:far-cafe"), found.map { it.id })
        assertTrue(found[0].distM < found[1].distM)
        assertEquals(listOf("ev:near-cafe", "ev:far-cafe"), engine.search("Deutschkurs", 46.95, 7.44, 10).map { it.id })
        assertTrue(engine.search("   ", 46.95, 7.44, 10).isEmpty())
    }

    @Test
    fun `the switches start as on the web and are kept in their own file`() {
        val values = MemoryValues()
        val settings = CommunitySettings(values)
        assertEquals(setOf("events", "toilets", "water"), settings.layers().on)
        assertTrue(settings.layers().events)
        assertTrue(settings.layers().places)
        assertEquals(setOf("toilets", "water"), settings.layers().placeGroups)
        settings.setLayers(settings.layers().with("health", true).with("events", false))
        assertEquals(setOf("health", "toilets", "water"), CommunitySettings(values).layers().on)
        assertFalse(CommunitySettings(values).layers().events)
        settings.setLayers(CommunityLayers(emptySet()))
        assertEquals(emptySet<String>(), CommunitySettings(values).layers().on)
        assertFalse(CommunitySettings(values).layers().places)
        values.put("layers", "toilets,nonsense,events")
        assertEquals(setOf("toilets", "events"), settings.layers().on)
        assertEquals("community_layers", PrefsValues.FILE)
    }

    @Test
    fun `event filters are saved and read back`() {
        val values = MemoryValues()
        val settings = CommunitySettings(values)
        assertEquals(EventFilters(), settings.filters())
        val filters =
            EventFilters(
                newcomer = true,
                freeFood = true,
                adaptiveSport = true,
                kinds = setOf("sport", "kids"),
                languageCourses = true,
            )
        settings.setFilters(filters)
        assertEquals(filters, CommunitySettings(values).filters())
        assertEquals(listOf("newcomers", "language", "free-food", "adaptive-sport"), filters.tags())
        values.put("event_kinds", "sport,party")
        assertEquals(setOf("sport"), settings.filters().kinds)
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun `async store delivers instant state orders rapid toggle sequences and merges cold edits`() = runTest {
        val reads = mutableListOf<String>()
        val writes = mutableListOf<Pair<String, String>>()
        val backing =
            mutableMapOf(
                "layers" to "events,shops,toilets",
                "event_filters" to "languageCourses",
                "event_kinds" to "sport",
            )
        val store =
            object : KeyValues {
                override fun get(key: String): String? {
                    reads += key
                    return backing[key]
                }

                override fun put(key: String, value: String) {
                    writes += key to value
                    backing[key] = value
                }
            }
        val dispatcher = StandardTestDispatcher(testScheduler)
        val settings = CommunitySettings(store, asyncStore = true, persistenceDispatcher = dispatcher)
        settings.prewarm()
        // No synchronous preference reads on construction or prewarm.
        assertTrue(reads.isEmpty())

        // Rapid toggles before initial disk read completes update state immediately in memory.
        settings.updateLayers { it.with("toilets", false) }
        assertEquals(setOf("events", "water"), settings.layersFlow.value.on)
        settings.updateLayers { it.with("health", true) }
        settings.updateLayers { it.with("toilets", true) }
        settings.updateLayers { it.with("toilets", false) }
        assertEquals(setOf("events", "health", "water"), settings.layersFlow.value.on)

        settings.setBroadFilters(
            newcomer = true,
            lowVision = false,
            freeFood = true,
            women = false,
            adaptiveSport = false,
        )
        assertTrue(settings.filtersFlow.value.newcomer && settings.filtersFlow.value.freeFood)
        assertTrue(reads.isEmpty())

        testScheduler.advanceUntilIdle()
        settings.awaitPersisted()

        // Cold transforms fold onto saved disk groups ("events,shops,toilets") without clobbering,
        // and broad filters preserve native-only kinds and languageCourses.
        assertEquals(setOf("events", "health", "shops"), settings.layersFlow.value.on)
        assertEquals(
            EventFilters(newcomer = true, freeFood = true, kinds = setOf("sport"), languageCourses = true),
            settings.filtersFlow.value,
        )

        writes.clear()
        val readsAfterWarmUp = reads.size
        settings.updateLayers { it.with("toilets", true) }
        settings.updateLayers { it.with("water", true) }
        settings.updateLayers { it.with("shops", false) }
        settings.updateLayers { it.with("health", false) }
        settings.updateLayers { it.with("toilets", false) }
        assertEquals(setOf("events", "water"), settings.layersFlow.value.on)
        // Warm mutations never re-read preferences.
        assertEquals(readsAfterWarmUp, reads.size)
        assertTrue(writes.isEmpty())

        testScheduler.advanceUntilIdle()
        settings.awaitPersisted()

        assertEquals(
            listOf(
                "layers" to "events,health,shops,toilets",
                "layers" to "events,health,shops,toilets,water",
                "layers" to "events,health,toilets,water",
                "layers" to "events,toilets,water",
                "layers" to "events,water",
            ),
            writes,
        )
        assertEquals(setOf("events", "water"), CommunitySettings(store).layers().on)
    }

    @Test
    fun `a cold pin query cannot write an old layer selection after a later tap`() = runTest {
        val writes = mutableListOf<String>()
        val store =
            object : KeyValues {
                override fun get(key: String): String? = if (key == "layers") "health,toilets" else null

                override fun put(key: String, value: String) {
                    if (key == "layers") writes += value
                }
            }
        val settings =
            CommunitySettings(
                store,
                asyncStore = true,
                persistenceDispatcher = StandardTestDispatcher(testScheduler),
            )
        settings.updateLayers { it.with("toilets", false) }
        // A pin worker reads the saved settings before the initial load worker runs.
        assertEquals(setOf("health"), settings.layers().on)
        assertTrue("pin workers must not perform competing writes", writes.isEmpty())
        settings.updateLayers { it.with("toilets", true) }
        settings.awaitPersisted()
        assertEquals(listOf("health", "health,toilets"), writes)
    }

    @Test
    fun `the bundled events file, when it was made, reads whole`() {
        val file =
            listOfNotNull(
                    System.getenv("COMMUNITY_EVENTS_JSON")?.let { File(it) },
                    File("build/santiagoAssets/community/events.json"),
                    File("app/build/santiagoAssets/community/events.json"),
                    File("apps/android/app/build/santiagoAssets/community/events.json"),
                )
                .firstOrNull { it.isFile }
        assumeNotNull(file)
        val events = parseEvents(file!!.readText())
        assertTrue("events: ${events.size}", events.size > 1000)
        assertEquals(events.size, events.map { it.id }.toSet().size)
        assertTrue(events.any { it.image != null })
        assertNotNull(events.firstOrNull { it.id == "speak-out-dinner" })
        val visible = EventRules.visible(events, EventFilters(), System.currentTimeMillis())
        assertTrue(visible.none { it.tags.contains("newcomers") })
        val real = repoRoot()
        if (real != null) {
            val missing = events.mapNotNull { it.image }.filter { !File(real, "data/$it").isFile }
            assertEquals("pictures that are not in the checkout", emptyList<String>(), missing)
        }
    }
}
