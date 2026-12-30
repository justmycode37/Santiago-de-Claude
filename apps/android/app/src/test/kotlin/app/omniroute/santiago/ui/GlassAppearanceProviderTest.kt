package app.omniroute.santiago.ui

import android.content.Context
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class GlassAppearanceProviderTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var settings: Settings

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        SystemSettings.Global.putFloat(activity.contentResolver, SystemSettings.Global.ANIMATOR_DURATION_SCALE, 1f)
        settings = Settings(NativeStorage(activity)).apply { load() }
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun localsDefaultToDefaultTuningAndDarkGlass() {
        var appearance: GlassAppearance? = null
        var light = true
        host.get().setContent {
            appearance = LocalGlassAppearance.current
            light = LocalGlassLight.current
        }
        ui.waitForIdle()

        assertEquals(GlassAppearance(), appearance)
        assertFalse(light)
    }

    @Test
    fun toneResolvesAgainstTheAppThemeUnlessChosen() {
        var dark by mutableStateOf(false)
        var light = false
        host.get().setContent {
            SantiagoTheme("en", dark) {
                ProvideLiquidGlassPreference(settings) { light = LocalGlassLight.current }
            }
        }
        fun resolved(tone: GlassTone, darkTheme: Boolean): Boolean {
            ui.runOnIdle {
                dark = darkTheme
                settings.previewGlassAppearance(GlassAppearance(tone = tone))
            }
            ui.waitForIdle()
            return light
        }

        assertTrue(resolved(GlassTone.Auto, darkTheme = false))
        assertFalse(resolved(GlassTone.Auto, darkTheme = true))
        assertTrue(resolved(GlassTone.Light, darkTheme = true))
        assertTrue(resolved(GlassTone.Light, darkTheme = false))
        assertFalse(resolved(GlassTone.Dark, darkTheme = false))
        assertFalse(resolved(GlassTone.Dark, darkTheme = true))
    }

    @Test
    fun adjustingReachesReadersWithoutRecomposingSiblingsOrLosingState() {
        var seen = GlassAppearance()
        var kept: Any? = null
        var siblings = 0
        host.get().setContent {
            ProvideLiquidGlassPreference(settings, policyOverride = LiquidGlassPolicy()) {
                AppearanceReader { appearance, state ->
                    seen = appearance
                    kept = state
                }
                AppearanceSibling { siblings++ }
            }
        }
        ui.waitForIdle()
        val first = requireNotNull(kept)

        val preview = GlassAppearance(frost = 0.9f)
        ui.runOnIdle { settings.previewGlassAppearance(preview) }
        ui.waitForIdle()
        assertEquals(preview, seen)

        val committed = GlassAppearance(tint = 0.2f, tone = GlassTone.Light)
        ui.runOnIdle { settings.setGlassAppearance(committed) }
        ui.waitForIdle()
        assertEquals(committed, seen)

        ui.runOnIdle { settings.resetGlassAppearance() }
        ui.waitForIdle()
        assertEquals(GlassAppearance(), seen)
        assertSame(first, kept)
        assertEquals(1, siblings)
    }

    @Test
    fun calmReducesMotionOnlyWhileGlassIsEffectiveAndKeepsContentState() {
        var policy by mutableStateOf(LiquidGlassPolicy())
        var reduced = true
        var kept: Any? = null
        host.get().setContent {
            SantiagoTheme("en", false) {
                ProvideLiquidGlassPreference(settings, policyOverride = policy) {
                    val state = remember { Any() }
                    val now = isReducedMotion
                    SideEffect {
                        kept = state
                        reduced = now
                    }
                }
            }
        }
        ui.waitForIdle()
        val first = requireNotNull(kept)
        assertFalse(reduced)

        fun after(change: () -> Unit): Boolean {
            ui.runOnIdle(change)
            ui.waitForIdle()
            assertSame(first, kept)
            return reduced
        }

        assertFalse(after { settings.previewGlassAppearance(GlassAppearance(calm = true)) })
        assertTrue(after { settings.setLiquidGlass(true) })
        assertFalse(after { policy = LiquidGlassPolicy(highContrastActive = true) })
        assertTrue(after { policy = LiquidGlassPolicy() })
        assertFalse(after { settings.previewGlassAppearance(null) })
        assertTrue(after { settings.setGlassAppearance(GlassAppearance(calm = true)) })
        assertFalse(after { settings.setLiquidGlass(false) })
    }

    @Test
    fun calmNeverTurnsOffReducedMotionAskedForAboveTheProvider() {
        SystemSettings.Global.putFloat(host.get().contentResolver, SystemSettings.Global.ANIMATOR_DURATION_SCALE, 0f)
        var reduced = false
        host.get().setContent {
            SantiagoTheme("en", false) {
                ProvideLiquidGlassPreference(settings) { reduced = isReducedMotion }
            }
        }
        ui.waitForIdle()

        assertTrue(reduced)
    }
}

@Composable
private fun AppearanceReader(onRead: (GlassAppearance, Any) -> Unit) {
    val appearance = LocalGlassAppearance.current
    val state = remember { Any() }
    SideEffect { onRead(appearance, state) }
}

@Composable
private fun AppearanceSibling(onComposed: () -> Unit) {
    SideEffect(onComposed)
}
