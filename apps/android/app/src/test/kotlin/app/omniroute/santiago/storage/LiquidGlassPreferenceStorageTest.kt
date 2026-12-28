package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.coord
import kante.v1.Place
import kante.v1.PlaceKind
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class LiquidGlassPreferenceStorageTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val base
        get() = sharedKeys.associateWith { null as String? }

    @Before
    fun clearPrefs() {
        app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
    }

    @Test
    fun defaultsToOffOnFreshInstallAndAfterLoad() {
        val db = WebStorage(app)
        val settings = Settings(db)
        assertFalse(settings.liquidGlass)
        settings.load()
        assertFalse(settings.liquidGlass)
        assertFalse(db.nativeFlag(NATIVE_LIQUID_GLASS_KEY))
        assertFalse(settings.onboarded)
    }

    @Test
    fun persistsAcrossRelaunchInBothDirections() {
        val firstStorage = WebStorage(app)
        val firstSession = Settings(firstStorage).apply { load() }
        assertFalse(firstSession.liquidGlass)

        firstSession.setLiquidGlass(true)
        assertTrue(firstSession.liquidGlass)

        // Simulate cold relaunch with brand-new WebStorage and Settings instances.
        val relaunched = Settings(WebStorage(app)).apply { load() }
        assertTrue(relaunched.liquidGlass)

        relaunched.setLiquidGlass(false)
        assertFalse(relaunched.liquidGlass)

        val secondRelaunch = Settings(WebStorage(app)).apply { load() }
        assertFalse(secondRelaunch.liquidGlass)
    }

    @Test
    fun preservedAcrossClassicUpgradeSyncRoundTripAndClassicAppSettingsEdits() = runBlocking {
        val db = WebStorage(app)
        val settings = Settings(db).apply { load() }
        settings.setLiquidGlass(true)

        // Native-only flag must not be exported to Classic localStorage.
        var exported: Map<String, String?>? = null
        assertTrue(
            db.reconcile(base, enteringWeb = true) {
                exported = it
                true
            },
        )
        assertNull(exported)

        // Classic edits app-settings and strips any keys it does not know about.
        val classicAppSettings = JSONObject().put("liveVehicles", true).put("wheelchair", true).toString()
        val afterClassicVisit = base + mapOf("app-settings" to classicAppSettings, "theme" to "dark")
        assertTrue(db.reconcile(afterClassicVisit, enteringWeb = false) { error("read only") })

        val reloaded = Settings(WebStorage(app)).apply { load() }
        assertTrue(reloaded.liquidGlass)
        assertTrue(reloaded.prefs.liveVehicles)
        assertTrue(reloaded.prefs.wheelchair)
        assertEquals("dark", reloaded.theme)
    }

    @Test
    fun preservedAcrossUnrelatedSettingsUpdatesAndSearchHistoryClear() {
        val db = WebStorage(app)
        val settings = Settings(db).apply { load() }
        val library = Library(db).apply { load() }
        settings.setLiquidGlass(true)

        settings.update(settings.prefs.copy(wheelchair = true, alternativeSettings = true))
        settings.chooseLanguage("de")
        settings.chooseTheme("dark")
        library.remember(
            Place.newBuilder()
                .setId("st:Parentch:1:sloid:7000")
                .setName("Bern")
                .setPos(coord(46.9487, 7.4392))
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .build(),
        )
        library.clear()

        val reloaded = Settings(WebStorage(app)).apply { load() }
        assertTrue(reloaded.liquidGlass)
        assertTrue(reloaded.prefs.wheelchair)
        assertTrue(reloaded.prefs.alternativeSettings)
        assertEquals("de", reloaded.language)
        assertEquals("dark", reloaded.theme)
    }

    @Test
    fun resetAllSettingsRestoresDefaultOffWhilePreservingLibraryAndLanguage() {
        val db = WebStorage(app)
        db["app-language"] = "fr"
        val settings = Settings(db).apply { load() }
        settings.setLiquidGlass(true)
        assertTrue(settings.liquidGlass)

        settings.reset()
        assertFalse(settings.liquidGlass)
        assertEquals("fr", settings.language)

        val reloaded = Settings(WebStorage(app)).apply { load() }
        assertFalse(reloaded.liquidGlass)
        assertEquals("fr", reloaded.language)
    }

    @Test
    fun corruptStoredValueFallsBackSafelyToOffAndRecoversOnWrite() {
        val rawPrefs = app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
        rawPrefs.edit().putInt(NATIVE_LIQUID_GLASS_KEY, 42).commit()

        val afterWrongType = Settings(WebStorage(app)).apply { load() }
        assertFalse(afterWrongType.liquidGlass)

        rawPrefs.edit().putString(NATIVE_LIQUID_GLASS_KEY, "unexpected").commit()
        val afterGarbageString = Settings(WebStorage(app)).apply { load() }
        assertFalse(afterGarbageString.liquidGlass)

        afterGarbageString.setLiquidGlass(true)
        assertTrue(Settings(WebStorage(app)).apply { load() }.liquidGlass)
    }
}
