package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.fares.*
import app.omniroute.santiago.hiking.FileHikeStore
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsStore
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WebStorageTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val base
        get() = sharedKeys.associateWith { null as String? }

    @Test
    fun upgradeIsReadOnlyIncludingLargeHikesThenOnlyLocalChangesAreSent() = runBlocking {
        val db = WebStorage(app)
        val hikes = """[{"name":"Bern","stretch":"","id":"g:b1","points":[[7.4,46.9],[7.5,47.1]]}]"""
        val profile = """{"hasHalfFare":true}"""
        val web =
            base +
                mapOf(
                    "app-language" to "fr",
                    "mapView" to "satellite",
                    "timeMode" to "arr",
                    "ext:ski:track" to "1",
                    "ext:mtb:kmh" to "22",
                    "ext:mtb:climb" to "900",
                    PROFILE_STORAGE_KEY to profile,
                    HIKES_KEY to hikes,
                )
        assertTrue(db.needsImport)
        assertTrue(db.reconcile(web, false) { error("read only") })
        assertFalse(db.needsImport)
        assertEquals("fr", db["app-language"])
        assertEquals("Bern", FileHikeStore(app).load().single().name)
        assertEquals(profile, app.getSharedPreferences(FARES_PREFERENCES_NAME, 0).getString(PROFILE_STORAGE_KEY, null))
        assertEquals(2, SportsStore.of(app).bikePreset())
        assertTrue(SportsStore.of(app).tracking(Sport.SKI))
        db["theme"] = "dark"
        var sent: Map<String, String?>? = null
        assertTrue(
            db.reconcile(web, true) {
                sent = it
                true
            },
        )
        assertEquals(mapOf("theme" to "dark"), sent)
        assertTrue(db.needsImport)
        assertTrue(
            db.reconcile(
                web +
                    mapOf(
                        "theme" to "dark",
                        "app-language" to "it",
                        HIKES_KEY to null,
                        "ext:ski:track" to null,
                    ),
                false,
            ) {
                error("read only")
            },
        )
        assertEquals("it", db["app-language"])
        assertFalse(SportsStore.of(app).tracking(Sport.SKI))
        assertTrue(FileHikeStore(app).load().isEmpty())
        assertFalse(db.needsImport)
    }

    @Test
    fun failedExportRetainsEditsAndRetriesWithoutOverwritingUnrelatedChanges() = runBlocking {
        val db = WebStorage(app)
        assertFalse(db.reconcile(emptyMap(), false) { error("missing import") })
        db["app-settings"] = Preferences(stepFree = true).encode().toString()
        val old = base + mapOf("app-settings" to """{"walkKmh":3.0,"existing":true}""")
        assertTrue(db.reconcile(old, false) { error("read only") })
        assertTrue(db.json("app-settings").getBoolean("existing"))
        assertFalse(db.reconcile(old, true) { false })
        val concurrent = old + mapOf("theme" to "dark")
        var exported: String? = null
        assertTrue(
            db.reconcile(concurrent, true) {
                assertEquals(setOf("app-settings"), it.keys)
                exported = it["app-settings"]
                true
            },
        )
        assertEquals("dark", db["theme"])
        assertEquals(3.0, JSONObject(exported!!).getDouble("walkKmh"), 0.0)
        assertTrue(JSONObject(exported!!).getBoolean("stepFree"))
    }

    @Test
    fun changeWhileTheBridgeIsBusyIsPreservedForNextTime() = runBlocking {
        val db = WebStorage(app)
        assertTrue(db.reconcile(base, false) { error("read only") })
        db["theme"] = "dark"
        assertFalse(
            db.reconcile(base, true) {
                db["theme"] = "light"
                true
            },
        )
        assertEquals("light", db["theme"])
        var captured: String? = null
        assertTrue(
            db.reconcile(base + ("theme" to "dark"), true) {
                captured = it["theme"]
                true
            },
        )
        assertEquals("light", captured)
    }
}
