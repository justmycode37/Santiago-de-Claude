package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Versions up to 2026 could turn on Liquid Glass. What they stored must not disturb a later one. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class RetiredGlassKeysTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    @Test
    fun settingsLoadSaveAndResetWithOldGlassKeysInAnyShape() {
        val raw = app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
        val shapes =
            listOf<Pair<Any, Any>>(
                "1" to """{"frost":0.8,"tint":0.5,"depth":0.5,"tone":"light","calm":true}""",
                "unexpected" to "{broken",
                42 to true,
            )
        for ((switch, look) in shapes) {
            raw.edit().clear().commit()
            raw.edit().run {
                for ((key, value) in listOf("native:liquid-glass" to switch, "native:glass-appearance" to look)) {
                    when (value) {
                        is Int -> putInt(key, value)
                        is Boolean -> putBoolean(key, value)
                        else -> putString(key, value.toString())
                    }
                }
                putString("theme", "dark")
                putString("app-language", "fr")
                commit()
            }

            val settings = Settings(NativeStorage(app)).apply { load() }
            assertEquals("dark", settings.theme)
            assertEquals("fr", settings.language)
            settings.update(settings.prefs.copy(wheelchair = true))
            assertTrue(Settings(NativeStorage(app)).apply { load() }.prefs.wheelchair)

            settings.reset()
            val again = Settings(NativeStorage(app)).apply { load() }
            assertEquals("system", again.theme)
            assertEquals("fr", again.language)
        }
    }
}
