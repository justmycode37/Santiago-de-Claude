package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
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
class GlassAppearanceStorageTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val raw
        get() = app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)

    private val tuned = GlassAppearance(frost = 0.1f, tint = 0.8f, depth = 1f, tone = GlassTone.Dark, calm = true)

    @Before
    fun clearPrefs() {
        raw.edit().clear().commit()
    }

    private fun relaunch() = Settings(WebStorage(app)).apply { load() }

    @Test
    fun freshInstallHasDefaultTuningAndLoadingWritesNothing() {
        val settings = relaunch()
        assertEquals(GlassAppearance(0.5f, 0.5f, 0.5f, GlassTone.Auto, false), settings.glassAppearance)
        assertFalse(settings.liquidGlass)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    @Test
    fun upgradeKeepsAnExistingOptInAndStartsWithDefaultTuning() {
        raw.edit().putString(NATIVE_LIQUID_GLASS_KEY, "1").commit()
        val settings = relaunch()
        assertTrue(settings.liquidGlass)
        assertEquals(GlassAppearance(), settings.glassAppearance)
    }

    @Test
    fun savedTuningIsRestoredUnderStableNames() {
        relaunch().setGlassAppearance(tuned)

        val stored = JSONObject(raw.getString(NATIVE_GLASS_APPEARANCE_KEY, null)!!)
        assertEquals(setOf("frost", "tint", "depth", "tone", "calm"), stored.keys().asSequence().toSet())
        assertEquals("dark", stored.getString("tone"))
        assertEquals(tuned, relaunch().glassAppearance)
        assertEquals(listOf("auto", "light", "dark"), GlassTone.entries.map { it.stored })
    }

    @Test
    fun previewShowsAtOnceAndNeverTouchesTheDisk() {
        val settings = relaunch()
        settings.setGlassAppearance(tuned)
        val before = HashMap(raw.all)

        val preview = GlassAppearance(frost = 0.9f, tone = GlassTone.Light)
        settings.previewGlassAppearance(preview)
        assertEquals(preview, settings.glassAppearance)
        assertEquals(before, raw.all)
        assertEquals(tuned, relaunch().glassAppearance)

        settings.previewGlassAppearance(null)
        assertEquals(tuned, settings.glassAppearance)

        settings.previewGlassAppearance(preview)
        settings.setGlassAppearance(preview)
        settings.previewGlassAppearance(null)
        assertEquals(preview, settings.glassAppearance)
        assertEquals(preview, relaunch().glassAppearance)
    }

    @Test
    fun committingTheSavedValueOrReloadingEndsAPreview() {
        val settings = relaunch()
        settings.setGlassAppearance(tuned)

        settings.previewGlassAppearance(GlassAppearance(depth = 0f))
        settings.setGlassAppearance(tuned)
        assertEquals(tuned, settings.glassAppearance)

        settings.previewGlassAppearance(GlassAppearance(depth = 0f))
        settings.load()
        assertEquals(tuned, settings.glassAppearance)
    }

    @Test
    fun slidersAreClampedAndNonFiniteValuesFallBack() {
        val settings = relaunch()
        val wild = GlassAppearance(frost = Float.NaN, tint = -3f, depth = 7f)
        val safe = GlassAppearance(frost = 0.5f, tint = 0f, depth = 1f)

        settings.previewGlassAppearance(wild)
        assertEquals(safe, settings.glassAppearance)
        settings.setGlassAppearance(wild)
        assertEquals(safe, settings.glassAppearance)
        assertEquals(safe, relaunch().glassAppearance)

        settings.setGlassAppearance(
            GlassAppearance(frost = Float.POSITIVE_INFINITY, tint = Float.NEGATIVE_INFINITY, depth = Float.NaN),
        )
        assertEquals(GlassAppearance(), settings.glassAppearance)
    }

    @Test
    fun malformedStoredValuesFallBackFieldByFieldAndTheNextWriteRecovers() {
        for (broken in listOf("", "nonsense", "[]", "{", "null")) {
            raw.edit().putString(NATIVE_GLASS_APPEARANCE_KEY, broken).commit()
            assertEquals(broken, GlassAppearance(), relaunch().glassAppearance)
        }
        raw.edit()
            .putString(
                NATIVE_GLASS_APPEARANCE_KEY,
                """{"frost":"0.9","tint":0.2,"depth":1e39,"tone":"sepia","calm":"true"}""",
            )
            .commit()
        assertEquals(GlassAppearance(tint = 0.2f), relaunch().glassAppearance)

        raw.edit().putString(NATIVE_GLASS_APPEARANCE_KEY, """{"frost":4,"tone":"light","calm":true}""").commit()
        assertEquals(GlassAppearance(frost = 1f, tone = GlassTone.Light, calm = true), relaunch().glassAppearance)

        raw.edit().putInt(NATIVE_GLASS_APPEARANCE_KEY, 42).commit()
        val settings = relaunch()
        assertEquals(GlassAppearance(), settings.glassAppearance)
        settings.setGlassAppearance(tuned)
        assertEquals(tuned, relaunch().glassAppearance)

        raw.edit().putInt(NATIVE_GLASS_APPEARANCE_KEY, 42).commit()
        relaunch().resetGlassAppearance()
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
    }

    @Test
    fun defaultTuningClearsTheKeyAndResetLeavesTheOptInAlone() {
        val settings = relaunch()
        settings.setLiquidGlass(true)
        settings.setGlassAppearance(tuned)
        settings.setGlassAppearance(GlassAppearance())
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))

        settings.setGlassAppearance(tuned)
        settings.previewGlassAppearance(GlassAppearance(frost = 0f))
        settings.resetGlassAppearance()
        assertEquals(GlassAppearance(), settings.glassAppearance)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        assertTrue(settings.liquidGlass)
        assertTrue(relaunch().liquidGlass)
    }

    @Test
    fun globalResetClearsTheTuning() {
        val settings = relaunch()
        settings.setGlassAppearance(tuned)
        settings.previewGlassAppearance(GlassAppearance(frost = 0f))

        settings.reset()

        assertEquals(GlassAppearance(), settings.glassAppearance)
        assertFalse(raw.contains(NATIVE_GLASS_APPEARANCE_KEY))
        assertEquals(GlassAppearance(), relaunch().glassAppearance)
    }

    @Test
    fun tuningTouchesOnlyItsOwnKey() {
        val db = WebStorage(app)
        val settings = Settings(db).apply { load() }
        settings.setLiquidGlass(true)
        settings.update(settings.prefs.copy(wheelchair = true))
        settings.chooseTheme("dark")
        val before = HashMap(raw.all)

        settings.setGlassAppearance(tuned)

        assertEquals(before, HashMap(raw.all).apply { remove(NATIVE_GLASS_APPEARANCE_KEY) })
        assertFalse(raw.contains("changed:$NATIVE_GLASS_APPEARANCE_KEY"))
    }

    @Test
    fun classicNeitherReceivesNorReplacesTheTuning() = runBlocking {
        val db = WebStorage(app)
        Settings(db).apply { load() }.setGlassAppearance(tuned)
        val empty = sharedKeys.associateWith { null as String? }

        var exported: Map<String, String?>? = null
        assertTrue(
            db.reconcile(empty, enteringWeb = true) {
                exported = it
                true
            },
        )
        assertNull(exported)

        val fromClassic =
            empty +
                mapOf(
                    "app-settings" to JSONObject().put("wheelchair", true).toString(),
                    NATIVE_GLASS_APPEARANCE_KEY to """{"tone":"light"}""",
                )
        assertTrue(db.reconcile(fromClassic, enteringWeb = false) { error("read only") })
        assertEquals(tuned, relaunch().glassAppearance)
    }
}
