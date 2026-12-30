package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.fares.FareHistoryStore
import app.omniroute.santiago.hiking.FileHikeStore
import app.omniroute.santiago.kante.SharedRules
import java.io.File
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class NativeStorageTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val raw
        get() = app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)

    @Before
    fun clearPrefs() {
        raw.edit().clear().commit()
    }

    @Test
    fun loadingIsReadOnlyAndEachEditTouchesJustItsKey() {
        val db = NativeStorage(app)
        val settings = Settings(db).apply { load() }
        Library(db).load()
        assertTrue(raw.all.isEmpty())

        settings.chooseLanguage("fr")
        settings.chooseTheme("dark")
        settings.rememberTimeMode(true)
        db["mapView"] = "satellite"
        val saved = mapOf("app-language" to "fr", "theme" to "dark", "timeMode" to "arr", "mapView" to "satellite")
        assertEquals(saved, raw.all)

        val restarted = Settings(NativeStorage(app)).apply { load() }
        assertEquals("fr", restarted.language)
        assertTrue(restarted.lastArriveBy)
        assertEquals("dark", restarted.theme)
        assertFalse(restarted.onboarded)
        restarted.chooseTheme("system")
        assertNull(db["theme"])
        assertEquals(saved - "theme", raw.all)
    }

    @Test
    fun liveOverlayRespectsSavedChoices() {
        val db = NativeStorage(app)
        for ((record, expected) in
            listOf(
                null to true,
                "{}" to true,
                """{"liveVehicles":false}""" to false,
                """{"liveVehicles":true}""" to true,
                """{"liveVehicles":"true"}""" to false,
                """{"liveVehicles":null}""" to false,
            )) {
            db["app-settings"] = record
            val settings = Settings(db).apply { load() }
            assertEquals(expected, settings.prefs.liveVehicles)
            assertFalse(settings.prefs.autoSpeed || settings.prefs.fareTracking)
            assertEquals(record, db["app-settings"])
        }
    }

    @Test
    fun unreadableSettingsAreNotFirstUse() {
        raw.edit().putInt("app-settings", 42).commit()
        val db = NativeStorage(app)
        val settings = Settings(db).apply { load() }
        assertFalse(settings.prefs.searchHistory || settings.prefs.liveVehicles || db.keepsSearches())
        settings.reset()
        assertFalse(db.keepsSearches())
    }

    @Test
    fun changingOnePreferenceKeepsTransferTimeAndOtherFields() {
        val db = NativeStorage(app)
        db["app-settings"] = """{"extraChangeMin":2,"wheelchair":true,"custom":"kept"}"""
        val settings = Settings(db).apply { load() }
        settings.update(settings.prefs.copy(liveVehicles = false))
        val saved = Settings(NativeStorage(app)).apply { load() }.prefs
        assertEquals(2, saved.extraChangeMin)
        assertTrue(saved.wheelchair)
        assertFalse(saved.liveVehicles)
        assertEquals("kept", db.json("app-settings").getString("custom"))
    }

    @Test
    fun malformedRecordsDoNotBlockOtherStoresOrTheNextEdit() {
        val db = NativeStorage(app)
        db["app-settings"] = "{broken"
        val invalid = """{"items":[null,7,{"id":"b","role":"fav","p":{"title":"Bern","ll":[7.44,46.95]}}]}"""
        db["saved-places-v1"] = invalid
        raw.edit().putInt("theme", 42).commit()
        File(app.filesDir, FileHikeStore.STORE_FILE_NAME).writeText("[{")
        assertTrue(FareHistoryStore.from(app).setHalfFare(true))

        val settings = Settings(db).apply { load() }
        assertEquals(Preferences(searchHistory = false, liveVehicles = false), settings.prefs)
        assertFalse(db.keepsSearches())
        assertEquals("system", settings.theme)
        settings.chooseTheme("light")
        settings.update(settings.prefs.copy(stepFree = true))

        val restarted = NativeStorage(app)
        assertEquals("light", restarted["theme"])
        assertTrue(Settings(restarted).apply { load() }.prefs.stepFree)
        assertTrue(Library(restarted).apply { load() }.places.isEmpty())
        assertEquals(invalid, restarted["saved-places-v1"])
        assertTrue(FileHikeStore(app).load().isEmpty())
        assertEquals(true, FareHistoryStore.from(app).profile().hasHalfFare)
    }
}
