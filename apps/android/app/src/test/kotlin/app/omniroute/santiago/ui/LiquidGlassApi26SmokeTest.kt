package app.omniroute.santiago.ui

import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.glass.readGlassConditions
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/**
 * Minimum-supported Android 8.0 (API 26) Robolectric smoke test covering policy evaluation, [readGlassConditions],
 * Compose glass fallback on/off, foreground high-contrast switching, and listener cleanup without touching Android 14+
 * contrast APIs.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26], qualifiers = "w412dp-h892dp-mdpi")
class LiquidGlassApi26SmokeTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    private val highTextContrastUri
        get() = SystemSettings.Secure.getUriFor("high_text_contrast_enabled")

    @Before
    fun setup() {
        val app = ApplicationProvider.getApplicationContext<Context>()
        app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        SystemSettings.Secure.putInt(app.contentResolver, "high_text_contrast_enabled", 0)
        app.getSystemService(PowerManager::class.java)?.let { power ->
            Shadows.shadowOf(power).setIsPowerSaveMode(false)
        }
    }

    @After
    fun tearDown() {
        val app = ApplicationProvider.getApplicationContext<Context>()
        runCatching {
            SystemSettings.Secure.putInt(app.contentResolver, "high_text_contrast_enabled", 0)
        }
        runCatching {
            app.getSystemService(PowerManager::class.java)?.let { power ->
                Shadows.shadowOf(power).setIsPowerSaveMode(false)
            }
        }
        if (::host.isInitialized) {
            host.pause().stop().destroy()
        }
    }

    @Test
    fun api26PolicyAndReadGlassConditionsHandleHighTextContrastAndPowerSaveSafely() {
        assertEquals(Build.VERSION_CODES.O, Build.VERSION.SDK_INT)

        val app = ApplicationProvider.getApplicationContext<Context>()
        val power = requireNotNull(app.getSystemService(PowerManager::class.java))

        assertFalse(readSystemHighContrast(app))
        val baseline = readGlassConditions(app)
        assertFalse(baseline.powerSave)
        assertEquals(0, baseline.thermalStatus)
        assertFalse(baseline.highContrast)
        assertTrue(baseline.allowed)

        // Power saver blocks live glass on API 26 while thermal status safely stays 0 (API < 29).
        Shadows.shadowOf(power).setIsPowerSaveMode(true)
        val powerSave = readGlassConditions(app)
        assertTrue(powerSave.powerSave)
        assertEquals(0, powerSave.thermalStatus)
        assertFalse(powerSave.allowed)
        Shadows.shadowOf(power).setIsPowerSaveMode(false)

        // High text contrast blocks both LiquidGlassPolicy and readGlassConditions on API 26.
        SystemSettings.Secure.putInt(app.contentResolver, "high_text_contrast_enabled", 1)
        assertTrue(readSystemHighContrast(app))
        val highContrast = readGlassConditions(app)
        assertTrue(highContrast.highContrast)
        assertFalse(highContrast.allowed)
        assertFalse(LiquidGlassPolicy(highContrastActive = true).effectiveEnabled(optedIn = true))
        assertTrue(LiquidGlassPolicy(highContrastActive = false).effectiveEnabled(optedIn = true))
        assertFalse(LiquidGlassPolicy(highContrastActive = false).effectiveEnabled(optedIn = false))

        SystemSettings.Secure.putInt(app.contentResolver, "high_text_contrast_enabled", 0)
        assertFalse(readSystemHighContrast(app))
        assertTrue(readGlassConditions(app).allowed)
    }

    @Test
    fun api26ComposeFallbackOnOffForegroundHighContrastSwitchAndCleanup() {
        assertEquals(Build.VERSION_CODES.O, Build.VERSION.SDK_INT)

        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        val resolverShadow = Shadows.shadowOf(activity.applicationContext.contentResolver)
        val lifecycleOwner = Api26LifecycleOwner(Lifecycle.State.RESUMED)
        val settings = Settings(NativeStorage(activity)).apply { load() }

        var observedEnabled = true
        var observedHighContrast = true
        var registry: GlassRegistry? = null

        activity.setContent {
            CompositionLocalProvider(LocalLifecycleOwner provides lifecycleOwner) {
                SantiagoTheme("en", dark = true) {
                    GlassHost {
                        registry = LocalGlassRegistry.current
                        ProvideLiquidGlassPreference(settings) {
                            Column {
                                Api26GlassProbe { enabled, highContrast ->
                                    observedEnabled = enabled
                                    observedHighContrast = highContrast
                                }
                                // Exercises both registered surface and Compose-only frosted fallback on API 26.
                                Box(
                                    Modifier.size(160.dp, 48.dp)
                                        .liquidGlassSurface(kind = GlassKind.BAR, radius = 24.dp, liveBackdrop = true)
                                        .testTag("api26-live-surface"),
                                )
                                Box(
                                    Modifier.size(160.dp, 48.dp)
                                        .liquidGlassSurface(kind = GlassKind.CARD, radius = 16.dp, liveBackdrop = false)
                                        .testTag("api26-fallback-surface"),
                                )
                                LiquidGlassDevRow(
                                    checked = settings.liquidGlass,
                                    highContrastActive = LocalLiquidGlassPolicy.current.highContrastActive,
                                    onCheckedChange = settings::setLiquidGlass,
                                )
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        // Default off: standard chrome, zero registration, zero observers.
        assertFalse(observedEnabled)
        assertFalse(observedHighContrast)
        assertTrue(requireNotNull(registry).registered.isEmpty())
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOff()
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()

        // Opt in: Compose fallback + surface registration activate, single observer attaches.
        ui.runOnIdle { settings.setLiquidGlass(true) }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertEquals(1, requireNotNull(registry).registered.size)
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()

        // Foreground high-text-contrast switch without pausing drops Compose glass and shows pause note.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 1)
        }
        ui.waitForIdle()
        assertFalse(observedEnabled)
        assertTrue(observedHighContrast)
        assertTrue(settings.liquidGlass)
        assertTrue(Settings(NativeStorage(activity)).apply { load() }.liquidGlass)
        assertTrue(requireNotNull(registry).registered.isEmpty())
        assertFalse(readGlassConditions(activity).allowed)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText(PAUSE_NOTE).assertIsDisplayed()

        // Foreground high-text-contrast off resumes saved preference immediately.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertEquals(1, requireNotNull(registry).registered.size)
        assertTrue(readGlassConditions(activity).allowed)
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()

        // ON_STOP releases the ContentObserver; ON_START/ON_RESUME re-attaches cleanly.
        ui.runOnIdle {
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_STOP)
        }
        ui.waitForIdle()
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())

        ui.runOnIdle {
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
        ui.waitForIdle()
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)

        // Turning preference off restores non-glass fallback and leaves zero observers.
        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()
        assertFalse(observedEnabled)
        assertTrue(requireNotNull(registry).registered.isEmpty())
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOff()
    }

    companion object {
        private const val PAUSE_NOTE = "Paused while Android high contrast is on. Your choice stays saved."
    }
}

private class Api26LifecycleOwner(initialState: Lifecycle.State) : LifecycleOwner {
    val registry: LifecycleRegistry =
        LifecycleRegistry.createUnsafe(this).apply {
            currentState = initialState
        }
    override val lifecycle: Lifecycle
        get() = registry
}

@Composable
private fun Api26GlassProbe(onRead: (enabled: Boolean, highContrast: Boolean) -> Unit) {
    val enabled = LocalLiquidGlassEnabled.current
    val highContrast = LocalLiquidGlassPolicy.current.highContrastActive
    SideEffect { onRead(enabled, highContrast) }
    Text(if (enabled) "api26-on" else "api26-off")
}
