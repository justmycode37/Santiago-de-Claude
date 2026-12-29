package app.omniroute.santiago

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.data.AppLanguage
import app.omniroute.santiago.data.AppStorage
import app.omniroute.santiago.data.I18n
import app.omniroute.santiago.data.SavedJourney
import app.omniroute.santiago.data.SavedPlace
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.data.StoredPlace
import app.omniroute.santiago.data.ThemePreference
import app.omniroute.santiago.data.UserSettings
import app.omniroute.santiago.data.WalkSpeed
import java.util.Locale
import kante.v1.Mode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AppStorageAndI18nTest {
    private lateinit var app: Application
    private lateinit var storage: AppStorage

    @Before
    fun setup() {
        app = ApplicationProvider.getApplicationContext()
        app.getSharedPreferences(AppStorage.PREFS_NAME, Context.MODE_PRIVATE).edit().clear().commit()
        storage = AppStorage(app)
    }

    @Test
    fun persistsAndRestoresUserSettingsAndAllowedModes() {
        val defaults = storage.loadSettings()
        assertEquals(AppLanguage.AUTO, defaults.language)
        assertEquals(ThemePreference.SYSTEM, defaults.theme)
        assertEquals(WalkSpeed.NORMAL, defaults.walkSpeed)
        assertFalse(defaults.stepFree)
        assertTrue(defaults.allowedModes().isEmpty())

        val custom =
            UserSettings(
                language = AppLanguage.DE,
                theme = ThemePreference.DARK,
                walkSpeed = WalkSpeed.FAST,
                stepFree = true,
                excludedModes = setOf(Mode.MODE_BUS.name, Mode.MODE_BOAT.name),
                showLiveVehicles = false,
            )
        storage.saveSettings(custom)

        val restored = storage.loadSettings()
        assertEquals(custom, restored)
        assertFalse(Mode.MODE_BUS in restored.allowedModes())
        assertTrue(Mode.MODE_RAIL in restored.allowedModes())
    }

    @Test
    fun managesSavedPlacesHomeWorkDeduplicationAndDeletion() {
        val bern = StoredPlace("8507000", "Bern", "BE", 46.9488, 7.4391)
        val zurich = StoredPlace("8503000", "Zürich HB", "ZH", 47.3779, 8.5402)
        val basel = StoredPlace("8500010", "Basel SBB", "BS", 47.5474, 7.5896)

        storage.upsertSavedPlace(SavedPlace("home", "Home", SavedPlaceRole.HOME, bern))
        storage.upsertSavedPlace(SavedPlace("work", "Work", SavedPlaceRole.WORK, zurich))
        storage.upsertSavedPlace(SavedPlace("fav-1", "Basel", SavedPlaceRole.FAVORITE, basel))
        // Replacing HOME should not duplicate the slot
        storage.upsertSavedPlace(SavedPlace("home", "Home", SavedPlaceRole.HOME, basel))

        val places = storage.loadSavedPlaces()
        assertEquals(3, places.size)
        assertEquals("Basel SBB", storage.findSavedPlaceByRole(SavedPlaceRole.HOME)?.place?.name)
        assertEquals("Zürich HB", storage.findSavedPlaceByRole(SavedPlaceRole.WORK)?.place?.name)

        storage.removeSavedPlace("fav-1")
        assertEquals(2, storage.loadSavedPlaces().size)
    }

    @Test
    fun managesSavedJourneysAndSearchHistoryWithCapsAndDeduplication() {
        val bern = StoredPlace("8507000", "Bern")
        val zurich = StoredPlace("8503000", "Zürich HB")

        val j1 = SavedJourney("j-1", bern, zurich, emptyList(), 1000L, 4600L, 3600, 0, listOf("IC8"), "tok1")
        val j2 = SavedJourney("j-2", bern, zurich, emptyList(), 1000L, 4600L, 3600, 0, listOf("IC8"), "tok1")
        storage.saveJourney(j1)
        storage.saveJourney(j2) // same share token replaces j1
        assertEquals(1, storage.loadSavedJourneys().size)
        assertEquals("j-2", storage.loadSavedJourneys().first().id)

        storage.removeSavedJourney("j-2")
        assertTrue(storage.loadSavedJourneys().isEmpty())

        for (i in 1..25) {
            storage.recordSearchHistory(StoredPlace("id-$i", "Stop $i"))
        }
        val history = storage.loadSearchHistory()
        assertEquals(20, history.size)
        assertEquals("Stop 25", history.first().name)

        // Recording an existing place moves it to the top without duplicating
        storage.recordSearchHistory(StoredPlace("id-10", "Stop 10"))
        assertEquals(20, storage.loadSearchHistory().size)
        assertEquals("Stop 10", storage.loadSearchHistory().first().name)

        storage.clearSearchHistory()
        assertTrue(storage.loadSearchHistory().isEmpty())
    }

    @Test
    fun recoversGracefullyFromCorruptSharedPreferencesJson() {
        val prefs = app.getSharedPreferences(AppStorage.PREFS_NAME, Context.MODE_PRIVATE)
        prefs
            .edit()
            .putString("settings_v1", "{not-valid-json")
            .putString("saved_places_v1", "[corrupt")
            .putString("saved_journeys_v1", "nope")
            .putString("search_history_v1", "123")
            .commit()

        assertEquals(UserSettings(), storage.loadSettings())
        assertTrue(storage.loadSavedPlaces().isEmpty())
        assertTrue(storage.loadSavedJourneys().isEmpty())
        assertTrue(storage.loadSearchHistory().isEmpty())
    }

    @Test
    fun loadsBundledGermanFrenchAndItalianTranslationsAndSubstitutesPlaceholders() {
        val de = I18n.load(app, AppLanguage.DE)
        assertEquals("de", de.languageCode)
        assertTrue(de.entryCount >= 100)
        assertEquals("Suchen", de.t("Search"))
        assertEquals("Abfahrten", de.t("Departures"))
        assertEquals("Knappes Umsteigen", de.t("Tight connection"))
        assertEquals("Anschluss verpasst", de.t("Missed connection"))
        assertEquals("Erneut versuchen", de.t("Try again"))
        assertEquals("Einstellungen", de.t("Settings"))
        assertEquals("Bern nach Zürich HB", de.t("{1} to {2}", "Bern", "Zürich HB"))

        val fr = I18n.load(app, AppLanguage.FR)
        assertEquals("fr", fr.languageCode)
        assertTrue(fr.entryCount >= 100)
        assertNotEquals("Departures", fr.t("Departures"))

        val it = I18n.load(app, AppLanguage.IT)
        assertEquals("it", it.languageCode)
        assertTrue(it.entryCount >= 100)
        assertNotEquals("Departures", it.t("Departures"))

        val en = I18n.load(app, AppLanguage.EN)
        assertEquals("en", en.languageCode)
        assertEquals("Search", en.t("Search"))
        assertEquals("Bern to Zürich HB", en.t("{1} to {2}", "Bern", "Zürich HB"))

        // Auto resolves system locale cleanly
        assertEquals("de", I18n.resolveLanguageCode(AppLanguage.AUTO, Locale.GERMAN))
        assertEquals("fr", I18n.resolveLanguageCode(AppLanguage.AUTO, Locale.FRENCH))
        assertEquals("it", I18n.resolveLanguageCode(AppLanguage.AUTO, Locale.ITALIAN))
        assertEquals("en", I18n.resolveLanguageCode(AppLanguage.AUTO, Locale.JAPANESE))
    }
}
