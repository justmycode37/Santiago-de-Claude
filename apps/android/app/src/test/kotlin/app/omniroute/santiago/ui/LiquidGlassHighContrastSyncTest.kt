package app.omniroute.santiago.ui

import android.app.UiModeManager
import android.content.ContentResolver
import android.content.Context
import android.content.ContextWrapper
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReusableContentHost
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.glass.readGlassConditions
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import java.util.concurrent.Executor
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class LiquidGlassHighContrastSyncTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    private val highTextContrastUri
        get() = SystemSettings.Secure.getUriFor("high_text_contrast_enabled")

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        activity.applicationContext.getSystemService(UiModeManager::class.java)?.let { uiMode ->
            Shadows.shadowOf(uiMode).setContrast(0f)
        }
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            val activity = host.get()
            runCatching {
                Shadows.shadowOf(activity.applicationContext.contentResolver)
                    .clearRegisterContentProviderException(highTextContrastUri)
            }
            runCatching {
                SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
            }
            runCatching {
                activity.applicationContext.getSystemService(UiModeManager::class.java)?.let { uiMode ->
                    Shadows.shadowOf(uiMode).setContrast(0f)
                }
            }
            host.pause().stop().destroy()
        }
    }

    @Test
    fun foregroundHighTextContrastSwitchKeepsComposeAndDevNoteInSyncWithoutPause() {
        val activity = host.get()
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        var observedEnabled = false
        var observedHighContrast = true
        val siblingCounters = SiblingCounters()
        var registry: GlassRegistry? = null

        activity.setContent {
            SantiagoTheme("en", dark = true) {
                GlassHost {
                    registry = LocalGlassRegistry.current
                    ProvideLiquidGlassPreference(settings) {
                        Column {
                            SyncGlassSection(
                                settings = settings,
                                onRead = { enabled, highContrast ->
                                    observedEnabled = enabled
                                    observedHighContrast = highContrast
                                },
                            )
                            StaticSibling(siblingCounters)
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertEquals(1, requireNotNull(registry).registered.size)
        assertEquals(1, siblingCounters.count)
        assertTrue(readGlassConditions(activity).allowed)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()

        // Toggle high-text-contrast while staying resumed (e.g., accessibility shortcut or split-screen).
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 1)
        }
        ui.waitForIdle()

        assertFalse("Compose glass must pause immediately without ON_RESUME", observedEnabled)
        assertTrue("Policy must report high contrast immediately", observedHighContrast)
        assertTrue("Stored opt-in must remain saved", settings.liquidGlass)
        assertTrue(
            "Persisted opt-in must stay saved on disk",
            Settings(NativeStorage(activity)).apply { load() }.liquidGlass,
        )
        assertTrue(
            "Registered glass surfaces must unregister immediately",
            requireNotNull(registry).registered.isEmpty(),
        )
        assertFalse(readGlassConditions(activity).allowed)
        assertEquals("Unrelated sibling must not recompose on contrast change", 1, siblingCounters.count)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText(PAUSE_NOTE).assertIsDisplayed()

        // Turn high-text-contrast back off in the foreground; saved opt-in resumes immediately.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        }
        ui.waitForIdle()

        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertTrue(settings.liquidGlass)
        assertEquals(1, requireNotNull(registry).registered.size)
        assertTrue(readGlassConditions(activity).allowed)
        assertEquals(1, siblingCounters.count)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()
    }

    @Test
    fun foregroundAndroid14ContrastSwitchUpdatesComposeAndRespectsCombinedSources() {
        val activity = host.get()
        val uiMode = requireNotNull(activity.applicationContext.getSystemService(UiModeManager::class.java))
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        var observedEnabled = false
        var observedHighContrast = true

        activity.setContent {
            SantiagoTheme("en", dark = false) {
                ProvideLiquidGlassPreference(settings) {
                    ProbeReader(
                        onRead = { enabled, highContrast ->
                            observedEnabled = enabled
                            observedHighContrast = highContrast
                        },
                    )
                    LiquidGlassDevRow(
                        checked = settings.liquidGlass,
                        highContrastActive = LocalLiquidGlassPolicy.current.highContrastActive,
                        onCheckedChange = settings::setLiquidGlass,
                    )
                }
            }
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)

        // Sub-threshold contrast (< 0.5f) keeps Liquid Glass enabled.
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0.49f) }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertTrue(readGlassConditions(activity).allowed)
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()

        // Medium contrast (0.5f) pauses Compose glass and shows Dev note immediately, matching map capability.
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0.5f) }
        ui.waitForIdle()
        assertFalse(observedEnabled)
        assertTrue(observedHighContrast)
        assertTrue(settings.liquidGlass)
        assertFalse(readGlassConditions(activity).allowed)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText(PAUSE_NOTE).assertIsDisplayed()

        // High contrast text also enabled, then Android 14 contrast drops to 0.0f: must stay paused until both clear.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 1)
            Shadows.shadowOf(uiMode).setContrast(0f)
        }
        ui.waitForIdle()
        assertFalse(observedEnabled)
        assertTrue(observedHighContrast)
        ui.onNodeWithText(PAUSE_NOTE).assertIsDisplayed()

        // Clearing high-text-contrast now restores Compose glass immediately.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertTrue(settings.liquidGlass)
        assertTrue(readGlassConditions(activity).allowed)
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()
    }

    @Test
    fun preferenceOffRegistersNoListenersAndTogglingSupportsCleanReleaseAndReuse() {
        val activity = host.get()
        val uiMode = requireNotNull(activity.applicationContext.getSystemService(UiModeManager::class.java))
        val countingContext = CountingExecutorContext(activity.applicationContext)
        val resolverShadow = Shadows.shadowOf(countingContext.contentResolver)
        val settings = Settings(NativeStorage(activity)).apply { load() }

        var mounted by mutableStateOf(true)
        val seenEnabled = mutableListOf<Boolean>()
        var observedHighContrast = false

        activity.setContent {
            CompositionLocalProvider(LocalContext provides countingContext) {
                if (mounted) {
                    ProvideLiquidGlassPreference(settings) {
                        ProbeReader(
                            onRead = { enabled, highContrast ->
                                seenEnabled.add(enabled)
                                observedHighContrast = highContrast
                            },
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        // Off by default: zero ContentObservers and zero ContrastChangeListeners.
        assertEquals(listOf(false), seenEnabled)
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(1.0f) }
        ui.waitForIdle()
        assertEquals(
            "ContrastChangeListener must not be registered while preference is off",
            0,
            countingContext.executions,
        )
        assertEquals(listOf(false), seenEnabled)

        // Enabling preference while Android 14 contrast is already active must never flash enabled = true.
        ui.runOnIdle { settings.setLiquidGlass(true) }
        ui.waitForIdle()
        assertFalse(
            "Must not flash LocalLiquidGlassEnabled = true when high contrast is already on",
            true in seenEnabled,
        )
        assertTrue(observedHighContrast)
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)

        // Foreground drop of contrast invokes the single ContrastChangeListener once and enables glass.
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0f) }
        ui.waitForIdle()
        assertEquals(1, countingContext.executions)
        assertTrue(seenEnabled.last())
        assertFalse(observedHighContrast)

        // Turning preference off releases both listeners immediately.
        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()
        assertFalse(seenEnabled.last())
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        val executionsAfterOff = countingContext.executions
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(1.0f) }
        ui.waitForIdle()
        assertEquals(
            "ContrastChangeListener must be removed when preference turns off",
            executionsAfterOff,
            countingContext.executions,
        )

        // Reuse: turning preference back on attaches exactly one observer and one contrast listener.
        ui.runOnIdle {
            Shadows.shadowOf(uiMode).setContrast(0f)
            settings.setLiquidGlass(true)
        }
        ui.waitForIdle()
        assertTrue(seenEnabled.last())
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0.5f) }
        ui.waitForIdle()
        assertEquals(executionsAfterOff + 1, countingContext.executions)
        assertFalse(seenEnabled.last())
        assertTrue(observedHighContrast)

        // Disposing the provider removes both listeners cleanly.
        ui.runOnIdle { mounted = false }
        ui.waitForIdle()
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        val executionsAfterDispose = countingContext.executions
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0f) }
        ui.waitForIdle()
        assertEquals(
            "ContrastChangeListener must be removed on disposal",
            executionsAfterDispose,
            countingContext.executions,
        )
    }

    @Test
    fun composeReuseDeactivatesAndReattachesWithFreshContrastState() {
        val activity = host.get()
        val uiMode = requireNotNull(activity.applicationContext.getSystemService(UiModeManager::class.java))
        val countingContext = CountingExecutorContext(activity.applicationContext)
        val resolverShadow = Shadows.shadowOf(countingContext.contentResolver)
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        var active by mutableStateOf(true)
        var observedEnabled = false
        var observedHighContrast = true

        activity.setContent {
            CompositionLocalProvider(LocalContext provides countingContext) {
                ReusableContentHost(active = active) {
                    ProvideLiquidGlassPreference(settings) {
                        ProbeReader { enabled, highContrast ->
                            observedEnabled = enabled
                            observedHighContrast = highContrast
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)

        // Deactivating for Compose reuse releases listeners.
        ui.runOnIdle { active = false }
        ui.waitForIdle()
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        val executionsWhileInactive = countingContext.executions
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(1.0f) }
        ui.waitForIdle()
        assertEquals(executionsWhileInactive, countingContext.executions)

        // Reactivating the reused slot immediately refreshes contrast and re-attaches single listeners.
        ui.runOnIdle { active = true }
        ui.waitForIdle()
        assertFalse(observedEnabled)
        assertTrue(observedHighContrast)
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)

        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0f) }
        ui.waitForIdle()
        assertEquals(executionsWhileInactive + 1, countingContext.executions)
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
    }

    @Test
    fun lifecyclePauseStaysActiveForMultiWindowWhileStopReleasesAndStartResumes() {
        val activity = host.get()
        val uiMode = requireNotNull(activity.applicationContext.getSystemService(UiModeManager::class.java))
        val countingContext = CountingExecutorContext(activity.applicationContext)
        val resolverShadow = Shadows.shadowOf(countingContext.contentResolver)
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        var observedEnabled = false

        activity.setContent {
            CompositionLocalProvider(
                LocalContext provides countingContext,
                LocalLifecycleOwner provides lifecycleOwner,
            ) {
                ProvideLiquidGlassPreference(settings) {
                    ProbeReader(onRead = { enabled, _ -> observedEnabled = enabled })
                }
            }
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)

        // Moving to PAUSED (STARTED, e.g., unfocused split-screen window or accessibility dialog) stays subscribed.
        ui.runOnIdle { lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE) }
        ui.waitForIdle()
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0.5f) }
        ui.waitForIdle()
        assertFalse("Visible STARTED window must react to contrast change without ON_RESUME", observedEnabled)
        assertEquals(1, countingContext.executions)

        // Moving to STOPPED detaches device listeners so no background listeners remain.
        ui.runOnIdle { lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_STOP) }
        ui.waitForIdle()
        assertTrue(resolverShadow.getContentObservers(highTextContrastUri).isEmpty())
        val executionsAtStop = countingContext.executions
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(0f) }
        ui.waitForIdle()
        assertEquals("ContrastChangeListener must detach on ON_STOP", executionsAtStop, countingContext.executions)

        // Returning to STARTED/RESUMED re-attaches single listeners and refreshes state changed in background.
        ui.runOnIdle {
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertEquals(1, resolverShadow.getContentObservers(highTextContrastUri).size)
        ui.runOnIdle { Shadows.shadowOf(uiMode).setContrast(1.0f) }
        ui.waitForIdle()
        assertEquals(executionsAtStop + 1, countingContext.executions)
        assertFalse(observedEnabled)
    }

    @Test
    fun accessDeniedDuringListenerRegistrationAndServiceReadsFallsBackSafelyToOnResume() {
        val activity = host.get()
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val deniedUiModeContext = UiModeDeniedContext(activity.applicationContext)
        Shadows.shadowOf(deniedUiModeContext.contentResolver)
            .setRegisterContentProviderException(highTextContrastUri, SecurityException("observer denied"))

        // Even a context whose contentResolver and UiModeManager both throw SecurityException must not crash.
        assertFalse(readSystemHighContrast(FullyDeniedContext(activity.applicationContext)))

        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        var observedEnabled = false
        var observedHighContrast = true

        activity.setContent {
            CompositionLocalProvider(
                LocalContext provides deniedUiModeContext,
                LocalLifecycleOwner provides lifecycleOwner,
            ) {
                SantiagoTheme("en", dark = false) {
                    ProvideLiquidGlassPreference(settings) {
                        ProbeReader(
                            onRead = { enabled, highContrast ->
                                observedEnabled = enabled
                                observedHighContrast = highContrast
                            },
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
        ui.waitForIdle()

        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        assertTrue(
            Shadows.shadowOf(deniedUiModeContext.contentResolver).getContentObservers(highTextContrastUri).isEmpty(),
        )

        // Observer registration was denied, so changing the setting waits for the ON_RESUME safety net.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 1)
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)

        ui.runOnIdle {
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
        ui.waitForIdle()
        assertFalse("ON_RESUME safety net must refresh when observer registration was denied", observedEnabled)
        assertTrue(observedHighContrast)
        assertTrue(settings.liquidGlass)
        ui.onNodeWithText(PAUSE_NOTE).assertIsDisplayed()

        // Turning high contrast back off is picked up cleanly on next ON_RESUME.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertFalse(observedHighContrast)
        ui.onNodeWithText(PAUSE_NOTE).assertDoesNotExist()
    }

    companion object {
        private const val PAUSE_NOTE = "Paused while Android high contrast is on. Your choice stays saved."
    }
}

private class ControlledLifecycleOwner(initialState: Lifecycle.State) : LifecycleOwner {
    val registry: LifecycleRegistry =
        LifecycleRegistry.createUnsafe(this).apply {
            currentState = initialState
        }
    override val lifecycle: Lifecycle
        get() = registry
}

private class CountingExecutorContext(base: Context) : ContextWrapper(base) {
    var executions: Int = 0
        private set

    override fun getApplicationContext(): Context = this

    override fun getMainExecutor(): Executor {
        val delegate = super.getMainExecutor()
        return Executor { command ->
            executions++
            delegate.execute(command)
        }
    }
}

private class UiModeDeniedContext(base: Context) : ContextWrapper(base) {
    override fun getApplicationContext(): Context = this

    override fun getSystemService(name: String): Any? {
        if (name == Context.UI_MODE_SERVICE) throw SecurityException("ui mode denied")
        return super.getSystemService(name)
    }
}

private class FullyDeniedContext(base: Context) : ContextWrapper(base) {
    override fun getApplicationContext(): Context = this

    override fun getContentResolver(): ContentResolver {
        throw SecurityException("content resolver denied")
    }

    override fun getSystemService(name: String): Any? {
        if (name == Context.UI_MODE_SERVICE) throw SecurityException("ui mode denied")
        return super.getSystemService(name)
    }
}

@Stable
private class SiblingCounters {
    var count: Int = 0
}

@Composable
private fun SyncGlassSection(
    settings: Settings,
    onRead: (enabled: Boolean, highContrast: Boolean) -> Unit,
) {
    ProbeReader(onRead = onRead)
    Box(
        Modifier.size(160.dp, 48.dp)
            .liquidGlassSurface(kind = GlassKind.BAR, radius = 24.dp)
            .testTag("sync-glass-surface"),
    )
    LiquidGlassDevRow(
        checked = settings.liquidGlass,
        highContrastActive = LocalLiquidGlassPolicy.current.highContrastActive,
        onCheckedChange = settings::setLiquidGlass,
    )
}

@Composable
private fun ProbeReader(onRead: (enabled: Boolean, highContrast: Boolean) -> Unit) {
    val enabled = LocalLiquidGlassEnabled.current
    val highContrast = LocalLiquidGlassPolicy.current.highContrastActive
    SideEffect { onRead(enabled, highContrast) }
    Text(if (enabled) "enabled" else "disabled")
}

@Composable
private fun StaticSibling(counters: SiblingCounters) {
    SideEffect { counters.count++ }
    Text("static")
}
