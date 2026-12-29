package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.CommunitySettings
import app.omniroute.santiago.community.EventFilters
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.community.communityGroupKeys
import app.omniroute.santiago.community.communityLayersFlow
import app.omniroute.santiago.hiking.FileHikeStore
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.json
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsStore
import kante.v1.Place
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SettingsLibraryTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val base
        get() = sharedKeys.associateWith { null as String? }

    private val places = """{"v":1,"items":[{"id":"h1","role":"home","t":1,"p":{"title":"Home","ll":[7.44,46.95]}}]}"""

    @Test
    fun resetKeepsLibraryLanguageIntroAndAddonsButClearsSettings() {
        val db = WebStorage(app)
        db["saved-places-v1"] = places
        db["onboarding"] = "done"
        db["app-language"] = "de"
        db["theme"] = "dark"
        db["timeMode"] = "arr"
        db["app-extensions"] = """{"v":1,"on":{"ski":true}}"""
        db["app-settings"] = Preferences(wheelchair = true, walkKmh = 3.0).encode().toString()
        val settings = Settings(db).apply { load() }
        assertTrue(settings.prefs.wheelchair)
        settings.reset()
        assertEquals(Preferences(), settings.prefs)
        assertEquals(places, db["saved-places-v1"])
        assertEquals("done", db["onboarding"])
        assertEquals("de", db["app-language"])
        assertNull(db["theme"])
        assertNull(db["timeMode"])
        val reloaded = Settings(db).apply { load() }
        assertTrue(reloaded.onboarded)
        assertEquals(mapOf("ski" to true), reloaded.addons)
        assertEquals(Preferences(), reloaded.prefs)
        assertEquals(1, Library(db).apply { load() }.places.size)
    }

    @Test
    fun startedIntroStaysUnfinishedAndOldEventTagsCarryOver() {
        val db = WebStorage(app)
        db["onboarding"] = "started"
        db["lastLocation"] = "[7.44,46.95]"
        assertFalse(Settings(db).apply { load() }.onboarded)
        db["onboarding"] = null
        db["event-preferences"] = """["women","language","junk"]"""
        val settings = Settings(db).apply { load() }
        assertTrue(settings.onboarded)
        assertTrue(settings.prefs.women && settings.prefs.newcomer)
        assertFalse(settings.prefs.lowVision)
        // Once settings exist, the old tags are not read again (as on the web).
        db["app-settings"] = Preferences().encode().toString()
        assertFalse(Settings(db).apply { load() }.prefs.women)
    }

    private fun kept(from: String, to: String, at: Int, rides: String) =
        SharedTrip(
            Place.newBuilder().setName(from).setPos(coord(46.95, 7.44)).build(),
            Place.newBuilder().setName(to).setPos(coord(47.13, 7.24)).build(),
            at,
            rides,
        )

    @Test
    fun journeysUnderTheOldNamesOfTheirRidesAreDroppedAndTheOthersStay() {
        val db = WebStorage(app)
        val now = (System.currentTimeMillis() / 1000).toInt()
        val trip = kept("Bern", "Biel", now + 60, "st:1|${now + 60}|st:2|IC1")
        fun entry(id: String, j: JSONObject) =
            JSONObject().put("id", id).put("j", j).put("dep", now + 60).put("arr", now + 3600)
        val old = trip.json().put("rides", "1.TA.91-8-B-j26-1.1.H|2026-12-28|3|5")
        val items = listOf(entry("old", old), entry("other", JSONObject().put("format", 9)), entry("new", trip.json()))
        db["saved-journeys-v1"] = JSONObject().put("v", 1).put("items", org.json.JSONArray(items)).toString()
        val library = Library(db).apply { load() }
        assertEquals(listOf("new"), library.trips.map { it.id })
        assertEquals(trip, library.trips.single().trip)
        // Seen again under a new timetable: the same entry, by its new name.
        val moved = trip.copy(rides = "st:1|${now + 180}|st:2|IC1")
        // (opened by a link, whose places the engine has described)
        val opened = trip.copy(from = trip.from.toBuilder().setDetail("Bern").build())
        library.renewTrip(opened, moved, now + 180, now + 3700)
        assertEquals(moved, Library(db).apply { load() }.trips.single().trip)
        assertNull(library.findTrip(trip))
    }

    @Test
    fun aDelayedJourneyExtendsItsExpiryWithoutChangingWhatWasBooked() {
        val db = WebStorage(app)
        val now = (System.currentTimeMillis() / 1000).toInt()
        val library = Library(db).apply { load() }
        val journey = kept("Bern", "Biel", now + 60, "st:1|${now + 60}|st:2|IC1")
        val arrival = now + 2400
        assertTrue(library.saveTrip(journey, now + 90, arrival))
        val entry = requireNotNull(library.findTrip(journey))
        library.extendTrip("not-this-journey", arrival + 7200)
        assertEquals(entry, library.findTrip(journey))
        library.extendTrip(entry.id, arrival + 3000)
        library.extendTrip(entry.id, arrival + 60)
        val reloaded = Library(db)
        reloaded.refreshTrips((arrival + 7200L) * 1000)
        assertEquals(entry.copy(arr = arrival + 3000), reloaded.findTrip(journey))
        reloaded.refreshTrips((arrival + 10200L) * 1000)
        assertNull(reloaded.findTrip(journey))
        reloaded.extendTrip(entry.id, arrival + 6000)
        assertTrue(reloaded.trips.isEmpty())
    }

    @Test
    fun legacyMtbHistoryIsImportedOnceAndNotWrittenBack() = runBlocking {
        val db = WebStorage(app)
        val legacy = """{"2026-07-01":{"down2:-10":{"s":60,"m":300,"dz":-30,"top":25}}}"""
        val web = base + (LEGACY_MTB_HISTORY to legacy)
        assertTrue(db.reconcile(web, false) { error("read only") })
        val history = JSONObject(SportsStore.of(app).history(Sport.BIKE)!!)
        assertTrue(history.getJSONObject("2026-07-01").has("down2:-10"))
        var sent: Map<String, String?>? = null
        assertTrue(
            db.reconcile(web, true) {
                sent = it
                true
            },
        )
        assertNull(sent)
        // Deleting the rides natively clears both keys, so they cannot return.
        SportsStore.of(app).setHistory(Sport.BIKE, null)
        assertTrue(
            db.reconcile(web, true) {
                sent = it
                true
            },
        )
        assertEquals(mapOf("ext:mtb:history2" to null, LEGACY_MTB_HISTORY to null), sent)
    }

    @Test
    fun oneMalformedHikeDoesNotBlockTheOthers() = runBlocking {
        val db = WebStorage(app)
        val hikes =
            """[{"name":"Bern","stretch":"","id":"g:b1","points":[[7.4,46.9],[7.5,47.1]]},
            {"name":"Broken","stretch":"","id":"g:x","points":[[999,999]]}]"""
        assertTrue(db.reconcile(base + (HIKES_KEY to hikes), false) { error("read only") })
        assertEquals(listOf("Bern"), FileHikeStore(app).load().map { it.name })
        assertFalse(db.needsImport)
    }

    @Test
    fun permanentlyUnreadableRecordStopsCostingEveryLaunchButKeepsTheRest() = runBlocking {
        val db = WebStorage(app)
        val web = base + mapOf(HIKES_KEY to "[{\"id\"", "app-language" to "fr")
        repeat(3) {
            assertTrue(db.needsImport)
            assertFalse(db.reconcile(web, false) { error("read only") })
        }
        assertFalse(db.needsImport)
        assertEquals("fr", db["app-language"])
        // The Classic value was only read, never cleared, so a later visit retries it.
        assertTrue(FileHikeStore(app).load().isEmpty())
    }

    @Test
    fun communityLayersSyncClassicMapHiddenAndSurviveBroadFilterUpdates() = runBlocking {
        app.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        val community = CommunityEngine.of(app).settings
        community.setFilters(EventFilters(kinds = setOf("sport"), languageCourses = true))
        community.awaitPersisted()

        val db = WebStorage(app)
        val initialHidden = communityGroupKeys() - setOf("events", "health")
        db["app-settings"] =
            Preferences(lowVision = true).encode().put("mapHidden", org.json.JSONArray(initialHidden)).toString()

        val settings =
            Settings(db, app).apply {
                load()
                applyCommunitySettings(app)
            }
        community.awaitPersisted()
        assertEquals(setOf("events", "health"), communityLayersFlow(app).value.on)
        assertEquals(
            EventFilters(lowVision = true, kinds = setOf("sport"), languageCourses = true),
            community.filters(),
        )

        // Rapid layer toggles update both observable state and Classic mapHidden in order.
        settings.toggleCommunityLayer(app, "toilets")
        settings.toggleCommunityLayer(app, "water")
        settings.toggleCommunityLayer(app, "toilets")
        settings.toggleCommunityLayer(app, "health")
        assertEquals(setOf("events", "water"), communityLayersFlow(app).value.on)

        // Updating Classic-shared broad event filters must not clobber layer toggles.
        settings.update(settings.prefs.copy(newcomer = true, freeFood = true))
        assertEquals(setOf("events", "water"), communityLayersFlow(app).value.on)

        val storedHidden = db.json("app-settings").getJSONArray("mapHidden")
        val hiddenSet = (0 until storedHidden.length()).mapTo(mutableSetOf()) { storedHidden.optString(it) }
        assertEquals((communityGroupKeys() - setOf("events", "water")).toSet(), hiddenSet)

        community.awaitPersisted()
        assertEquals(setOf("events", "water"), CommunitySettings(PrefsValues(app)).layers().on)
        assertEquals(
            EventFilters(
                newcomer = true,
                lowVision = true,
                freeFood = true,
                kinds = setOf("sport"),
                languageCourses = true,
            ),
            CommunitySettings(PrefsValues(app)).filters(),
        )
    }
}
