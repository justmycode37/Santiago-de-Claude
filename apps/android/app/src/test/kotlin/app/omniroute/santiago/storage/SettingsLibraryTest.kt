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
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsStore
import java.io.File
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

    private val places = """{"v":1,"items":[{"id":"h1","role":"home","t":1,"p":{"title":"Home","ll":[7.44,46.95]}}]}"""

    @Test
    fun resetKeepsLibraryLanguageIntroAndAddonsButClearsSettings() {
        val db = NativeStorage(app)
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
    fun onlyCompletingIntroMarksItFinishedAndKeepsExistingChoices() {
        val db = NativeStorage(app)
        db["onboarding"] = "started"
        db["lastLocation"] = "[7.44,46.95]"
        assertFalse(Settings(db).apply { load() }.onboarded)
        db["onboarding"] = null
        val settings = Settings(db).apply { load() }
        assertFalse(settings.onboarded)
        settings.chooseLanguage("it")
        settings.addon("ski", true)
        settings.addon("events", false)
        settings.completeIntro()
        val reloaded = Settings(NativeStorage(app)).apply { load() }
        assertTrue(reloaded.onboarded)
        assertEquals("it", reloaded.language)
        assertEquals(mapOf("ski" to true, "events" to false), reloaded.addons)
    }

    @Test
    fun unreadableUpcomingJourneysSurviveEditsOfOtherJourneys() {
        val db = NativeStorage(app)
        val future = System.currentTimeMillis() / 1000 + 86_400
        db["saved-journeys-v1"] =
            JSONObject()
                .put("v", 1)
                .put(
                    "items",
                    org.json
                        .JSONArray()
                        .put(
                            JSONObject()
                                .put("id", "newer")
                                .put("j", JSONObject().put("format", 9))
                                .put("dep", future)
                                .put("arr", future),
                        )
                        .put(JSONObject().put("id", "gone").put("j", JSONObject()).put("dep", 1).put("arr", 2)),
                )
                .toString()
        val library = Library(db).apply { load() }
        assertTrue(library.trips.isEmpty())
        library.removeTrip("missing")
        val kept = db.json("saved-journeys-v1").getJSONArray("items")
        assertEquals(1, kept.length())
        assertEquals("newer", kept.getJSONObject(0).getString("id"))
    }

    @Test
    fun aDelayedJourneyExtendsItsExpiryWithoutChangingWhatWasBooked() {
        val db = NativeStorage(app)
        val now = (System.currentTimeMillis() / 1000).toInt()
        val library = Library(db).apply { load() }
        val journey =
            kante.v1.SharedJourney.newBuilder()
                .setFrom(kante.v1.ShareEnd.newBuilder().setTitle("Bern").setPos(coord(46.95, 7.44)))
                .setTo(kante.v1.ShareEnd.newBuilder().setTitle("Biel").setPos(coord(47.13, 7.24)))
                .setMode(kante.v1.TimeMode.TIME_MODE_DEPART)
                .setAt(now + 60)
                .setRides("train|20270115|1|4")
                .build()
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
    fun sportsMeasurementsAndTrackingStayInTheirOwnStore() {
        val sports = SportsStore.of(app)
        val history = """{"2026-07-01":{"down2:-10":{"s":60,"m":300,"dz":-30,"top":25}}}"""
        sports.setHistory(Sport.BIKE, history)
        sports.setBikePreset(2)
        sports.setTracking(Sport.SKI, true)
        Settings(NativeStorage(app)).apply { load() }.reset()
        val reloaded = SportsStore.of(app)
        assertEquals(history, reloaded.history(Sport.BIKE))
        assertEquals(2, reloaded.bikePreset())
        assertTrue(reloaded.tracking(Sport.SKI))
        reloaded.setHistory(Sport.BIKE, null)
        assertNull(sports.history(Sport.BIKE))
    }

    @Test
    fun oneMalformedHikeDoesNotBlockTheOthers() {
        val hikes =
            """[{"name":"Bern","stretch":"","id":"g:b1","points":[[7.4,46.9],[7.5,47.1]]},
            {"name":"Broken","stretch":"","id":"g:x","points":[[999,999]]}]"""
        File(app.filesDir, FileHikeStore.STORE_FILE_NAME).writeText(hikes)
        assertEquals(listOf("Bern"), FileHikeStore(app).load().map { it.name })
    }

    @Test
    fun communityLayersPersistAndSurviveBroadFilterUpdates() = runBlocking {
        app.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        val community = CommunityEngine.of(app).settings
        community.setFilters(EventFilters(kinds = setOf("sport"), languageCourses = true))
        community.awaitPersisted()

        val db = NativeStorage(app)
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

        // Rapid layer toggles update both observable state and the saved hidden layers in order.
        settings.toggleCommunityLayer(app, "toilets")
        settings.toggleCommunityLayer(app, "water")
        settings.toggleCommunityLayer(app, "toilets")
        settings.toggleCommunityLayer(app, "health")
        assertEquals(setOf("events", "water"), communityLayersFlow(app).value.on)

        // Updating broad event filters must not clobber layer toggles.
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
