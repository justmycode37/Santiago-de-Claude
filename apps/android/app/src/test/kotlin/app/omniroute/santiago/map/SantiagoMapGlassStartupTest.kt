package app.omniroute.santiago.map

import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.provider.Settings as SystemSettings
import android.view.View
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.WindowInfo
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.glass.GlassBounds
import app.omniroute.santiago.map.glass.GlassDrawLedger
import app.omniroute.santiago.map.glass.GlassLayer
import app.omniroute.santiago.map.glass.GlassSnapshot
import app.omniroute.santiago.map.glass.MapGlass
import app.omniroute.santiago.map.glass.layoutGlass
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.ProvideLiquidGlassPreference
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistration
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import app.omniroute.santiago.ui.glass.rememberGlassRegistration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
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
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SantiagoMapGlassStartupTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setUp() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        activity.applicationContext.getSystemService(PowerManager::class.java)?.let { power ->
            Shadows.shadowOf(power).setIsPowerSaveMode(false)
        }
        activity.applicationContext.getSystemService(UiModeManager::class.java)?.let { uiMode ->
            Shadows.shadowOf(uiMode).setContrast(0f)
        }
        Shadows.shadowOf(activity).setInMultiWindowMode(false)
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) {
            val activity = host.get()
            runCatching {
                SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
            }
            runCatching {
                activity.applicationContext.getSystemService(PowerManager::class.java)?.let { power ->
                    Shadows.shadowOf(power).setIsPowerSaveMode(false)
                }
            }
            runCatching {
                activity.applicationContext.getSystemService(UiModeManager::class.java)?.let { uiMode ->
                    Shadows.shadowOf(uiMode).setContrast(0f)
                }
            }
            runCatching { Shadows.shadowOf(activity).setInMultiWindowMode(false) }
            host.pause().stop().destroy()
        }
    }

    private fun powerSaveReceiverCount(): Int =
        Shadows.shadowOf(host.get().application)
            .getReceiversForIntent(Intent(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
            .size

    @Test
    fun offPathSkipsWindowInfoReadsListenersCapabilityAndMapGlassLink() {
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val initialWindowInfo = MutableTestWindowInfo(initialFocused = false)
        var windowInfo by mutableStateOf(initialWindowInfo)
        var glass: MapGlass? = null
        var hostRecompositions = 0

        host.get().setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides lifecycleOwner,
                LocalWindowInfo provides windowInfo,
            ) {
                GlassHost {
                    MapGlassProbe(
                        onCompose = { hostRecompositions++ },
                        onGlass = { glass = it },
                    )
                }
            }
        }
        ui.waitForIdle()

        assertNull(glass)
        assertEquals(1, hostRecompositions)
        assertEquals("OFF path must not read LocalWindowInfo", 0, initialWindowInfo.focusReads)
        assertEquals("OFF path must not attach lifecycle observers", 0, lifecycleOwner.registry.observerCount)
        assertEquals("OFF path must not compose rememberGlassAllowed", 0, powerSaveReceiverCount())

        // Toggling window focus while OFF must cause zero reads and zero recompositions.
        ui.runOnIdle { initialWindowInfo.setFocused(true) }
        ui.waitForIdle()
        ui.runOnIdle { initialWindowInfo.setFocused(false) }
        ui.waitForIdle()

        assertNull(glass)
        assertEquals(1, hostRecompositions)
        assertEquals(0, initialWindowInfo.focusReads)

        // Even a forced subtree recomposition (static LocalWindowInfo swap) must not read it while OFF.
        val replacementWindowInfo = MutableTestWindowInfo(initialFocused = true)
        ui.runOnIdle { windowInfo = replacementWindowInfo }
        ui.waitForIdle()

        assertNull(glass)
        assertEquals(0, initialWindowInfo.focusReads)
        assertEquals(0, replacementWindowInfo.focusReads)
        assertEquals(0, lifecycleOwner.registry.observerCount)
        assertEquals(0, powerSaveReceiverCount())

        // Without a GlassHost registry, even enabled=true stays completely inert.
        var orphanGlass: MapGlass? = null
        val orphanWindowInfo = MutableTestWindowInfo(initialFocused = true)
        host.get().setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides lifecycleOwner,
                LocalWindowInfo provides orphanWindowInfo,
                LocalLiquidGlassEnabled provides true,
            ) {
                orphanGlass =
                    rememberMapGlass(
                        registry = LocalGlassRegistry.current,
                        root = LocalView.current,
                        lifecycle = LocalLifecycleOwner.current.lifecycle,
                    )
            }
        }
        ui.waitForIdle()

        assertNull(orphanGlass)
        assertEquals(0, orphanWindowInfo.focusReads)
        assertEquals(0, lifecycleOwner.registry.observerCount)
        assertEquals(0, powerSaveReceiverCount())
    }

    @Test
    fun deferralWhileUnfocusedActivationAfterFocusPlusUiFrameAndNoLiveClaimBeforeDraw() {
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val windowInfo = MutableTestWindowInfo(initialFocused = false)
        val glassLayer = GlassLayer()
        var registry: GlassRegistry? = null
        var registration = GlassRegistration.Inert
        var glass: MapGlass? = null

        ui.mainClock.autoAdvance = false
        try {
            host.get().setContent {
                CompositionLocalProvider(
                    LocalLifecycleOwner provides lifecycleOwner,
                    LocalWindowInfo provides windowInfo,
                    LocalLiquidGlassEnabled provides true,
                ) {
                    GlassHost {
                        registry = LocalGlassRegistry.current
                        glass =
                            rememberMapGlass(
                                registry = LocalGlassRegistry.current,
                                root = LocalView.current,
                                lifecycle = LocalLifecycleOwner.current.lifecycle,
                            )
                        SideEffect { glassLayer.bind(glass) }
                        Box(Modifier.size(412.dp, 892.dp).then(glass?.modifier ?: Modifier)) {
                            registration = rememberGlassRegistration(GlassKind.BAR, 24.dp)
                            Box(Modifier.size(200.dp, 60.dp).then(registration.modifier))
                        }
                    }
                }
            }
            ui.waitForIdle()

            // Multiple frames while unfocused: live GL link and rememberGlassAllowed stay deferred,
            // while Compose chrome stays registered on frosted fallback.
            repeat(4) { ui.mainClock.advanceTimeByFrame() }
            assertNull("MapGlass must stay deferred before window focus", glass)
            assertEquals("rememberGlassAllowed must stay deferred before focus", 0, powerSaveReceiverCount())
            assertEquals(
                "Only startup gate observer should be attached while waiting",
                1,
                lifecycleOwner.registry.observerCount,
            )
            assertEquals(1, requireNotNull(registry).registered.size)
            assertFalse("Chrome must stay on Compose frost while deferred", registration.live)
            assertTrue(glassLayer.liveRegions.isEmpty())

            // Transient focus lost before a UI frame passes must NOT admit live glass.
            ui.runOnIdle { windowInfo.setFocused(true) }
            ui.mainClock.advanceTimeByFrame() // Gate recomposes and suspends on withFrameNanos.
            assertNull("Admission must wait for a UI frame after window focus", glass)
            assertEquals(0, powerSaveReceiverCount())

            ui.runOnIdle { windowInfo.setFocused(false) }
            repeat(3) { ui.mainClock.advanceTimeByFrame() }
            assertNull("Losing focus before the UI frame passes must cancel admission", glass)
            assertEquals(0, powerSaveReceiverCount())
            assertFalse(registration.live)

            // Genuine focus followed by a UI frame admits rememberGlassAllowed and MapGlass.
            ui.runOnIdle { windowInfo.setFocused(true) }
            ui.mainClock.advanceTimeByFrame() // Gate recomposes and starts waiting for the next UI frame.
            assertNull("Still deferred until a UI frame passes after focus", glass)
            assertEquals(0, powerSaveReceiverCount())

            ui.mainClock.autoAdvance = true
            ui.waitForIdle()

            val admittedGlass = requireNotNull(glass)
            assertEquals("rememberGlassAllowed activates on admission", 1, powerSaveReceiverCount())
            assertEquals(
                "Startup gate removes its observer on admission, leaving only rememberGlassAllowed",
                1,
                lifecycleOwner.registry.observerCount,
            )

            // Binding MapGlass and resuming GlassLayer must still make NO live claim before GL draws.
            glassLayer.resume()
            ui.waitForIdle()
            assertFalse("Surface must stay frosted until GL actually draws it", registration.live)
            assertTrue(glassLayer.liveRegions.isEmpty())

            // Confirm the draw ledger still gates live status until a frame draws the surface.
            val bounds = GlassBounds(0f, 0f, 412f, 892f)
            val snapshot = GlassSnapshot.of(1L, layoutGlass(admittedGlass.specs(), bounds, bounds))
            val ledger = GlassDrawLedger()
            val glassRegistry = requireNotNull(registry)
            glassRegistry.showLive(ledger.live(snapshot, drawing = true))
            ui.waitForIdle()
            assertFalse(registration.live)

            ledger.record(snapshot, 1L, ledger.epoch)
            glassRegistry.showLive(ledger.live(snapshot, drawing = true))
            ui.waitForIdle()
            assertTrue("Surface goes live only after the draw ledger records its frame", registration.live)
        } finally {
            ui.mainClock.autoAdvance = true
            glassLayer.release()
        }
    }

    @Test
    fun realActivityWindowFocusSignalAdmitsWithoutFakeWindowInfo() {
        host.windowFocusChanged(false)
        var glass: MapGlass? = null
        var hostRecompositions = 0

        host.get().setContent {
            CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                GlassHost {
                    MapGlassProbe(
                        onCompose = { hostRecompositions++ },
                        onGlass = { glass = it },
                    )
                }
            }
        }
        ui.waitForIdle()

        assertNull("Unfocused Activity window must defer MapGlass", glass)
        assertEquals(0, powerSaveReceiverCount())

        host.windowFocusChanged(true)
        ui.waitForIdle()

        val admitted = requireNotNull(glass)
        assertEquals(1, powerSaveReceiverCount())
        val recompositionsAfterAdmit = hostRecompositions

        // Real window focus loss/regain after admission must not churn or reset the latch.
        host.windowFocusChanged(false)
        ui.waitForIdle()
        host.windowFocusChanged(true)
        ui.waitForIdle()

        assertSame(admitted, glass)
        assertEquals(recompositionsAfterAdmit, hostRecompositions)
        assertEquals(1, powerSaveReceiverCount())
    }

    @Test
    fun focusLossRegainStyleChangesAndLifecycleDoNotChurnOrResetAfterAdmissionWhilePowerGateStillWorks() {
        val activity = host.get()
        val power = requireNotNull(activity.applicationContext.getSystemService(PowerManager::class.java))
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val initialWindowInfo = MutableTestWindowInfo(initialFocused = true)
        var windowInfo by mutableStateOf(initialWindowInfo)
        var darkStyle by mutableStateOf(false)
        var glass: MapGlass? = null
        var hostRecompositions = 0

        host.get().setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides lifecycleOwner,
                LocalWindowInfo provides windowInfo,
                LocalLiquidGlassEnabled provides true,
            ) {
                GlassHost {
                    @Suppress("UNUSED_VARIABLE") val currentDark = darkStyle
                    MapGlassProbe(
                        onCompose = { hostRecompositions++ },
                        onGlass = { glass = it },
                    )
                }
            }
        }
        ui.waitForIdle()

        val initialGlass = requireNotNull(glass)
        assertEquals(1, powerSaveReceiverCount())
        val readsAtAdmission = initialWindowInfo.focusReads
        val recompositionsAtAdmission = hostRecompositions

        // Repeated focus loss/regain (menus, dialogs, input focus, app switching) causes zero churn.
        repeat(4) {
            ui.runOnIdle { initialWindowInfo.setFocused(false) }
            ui.waitForIdle()
            ui.runOnIdle { initialWindowInfo.setFocused(true) }
            ui.waitForIdle()
        }

        assertSame(initialGlass, glass)
        assertEquals("No LocalWindowInfo reads after admission", readsAtAdmission, initialWindowInfo.focusReads)
        assertEquals("Zero focus churn recompositions after admission", recompositionsAtAdmission, hostRecompositions)

        // Style changes, forced subtree recomposition, and normal lifecycle pause/resume do not reset the latch.
        ui.runOnIdle { darkStyle = true }
        ui.waitForIdle()
        assertSame(initialGlass, glass)
        assertEquals(readsAtAdmission, initialWindowInfo.focusReads)

        val swappedWindowInfo = MutableTestWindowInfo(initialFocused = false)
        ui.runOnIdle { windowInfo = swappedWindowInfo }
        ui.waitForIdle()
        assertSame(initialGlass, glass)
        assertEquals("Replacement LocalWindowInfo must not be read after admission", 0, swappedWindowInfo.focusReads)

        ui.runOnIdle {
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_STOP)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
        ui.waitForIdle()
        assertSame(initialGlass, glass)
        assertEquals(0, swappedWindowInfo.focusReads)

        // Normal power-save gating still works cleanly after admission, even while unfocused.
        ui.runOnIdle {
            Shadows.shadowOf(power).setIsPowerSaveMode(true)
            activity.applicationContext.sendBroadcast(Intent(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
        }
        ui.waitForIdle()
        assertNull("Battery saver must still suppress live MapGlass", glass)

        ui.runOnIdle {
            Shadows.shadowOf(power).setIsPowerSaveMode(false)
            activity.applicationContext.sendBroadcast(Intent(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED))
        }
        ui.waitForIdle()
        assertNotNull("Turning battery saver off restores MapGlass without re-gating on focus", glass)
        assertEquals(0, swappedWindowInfo.focusReads)
    }

    @Test
    fun multiWindowVisibilityPredicateAndUnfocusedSplitScreenAdmission() {
        // Exhaustive check of genuine multi-window visibility conditions.
        assertFalse(isMultiWindowGenuinelyVisible(false, Lifecycle.State.RESUMED, true, View.VISIBLE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.INITIALIZED, true, View.VISIBLE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.CREATED, true, View.VISIBLE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.DESTROYED, true, View.VISIBLE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.STARTED, false, View.VISIBLE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.STARTED, true, View.INVISIBLE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.STARTED, true, View.GONE, true))
        assertFalse(isMultiWindowGenuinelyVisible(true, Lifecycle.State.STARTED, true, View.VISIBLE, false))
        assertTrue(isMultiWindowGenuinelyVisible(true, Lifecycle.State.STARTED, true, View.VISIBLE, true))
        assertTrue(isMultiWindowGenuinelyVisible(true, Lifecycle.State.RESUMED, true, View.VISIBLE, true))

        // Unfocused multi-window activity stays deferred while CREATED or hidden, then admits once
        // STARTED and genuinely visible without ever receiving window focus.
        val activity = host.get()
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.CREATED)
        val windowInfo = MutableTestWindowInfo(initialFocused = false)
        Shadows.shadowOf(activity).setInMultiWindowMode(true)
        var glass: MapGlass? = null

        activity.setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides lifecycleOwner,
                LocalWindowInfo provides windowInfo,
                LocalLiquidGlassEnabled provides true,
            ) {
                GlassHost {
                    glass =
                        rememberMapGlass(
                            registry = LocalGlassRegistry.current,
                            root = LocalView.current,
                            lifecycle = LocalLifecycleOwner.current.lifecycle,
                        )
                }
            }
        }
        ui.waitForIdle()
        assertNull("Multi-window CREATED activity must not admit before STARTED", glass)
        assertEquals(0, powerSaveReceiverCount())

        // STARTED but hidden decorView is still not genuinely visible.
        ui.runOnIdle {
            activity.window.decorView.visibility = View.INVISIBLE
            lifecycleOwner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        }
        ui.waitForIdle()
        assertNull("Hidden multi-window activity must stay deferred", glass)
        assertEquals(0, powerSaveReceiverCount())

        // Becoming genuinely visible in STARTED split-screen admits without window focus.
        ui.runOnIdle {
            activity.window.decorView.visibility = View.VISIBLE
        }
        ui.waitForIdle()
        assertNotNull("Genuinely visible unfocused multi-window activity must admit", glass)
        assertEquals(1, powerSaveReceiverCount())
    }

    @Test
    fun enteringMultiWindowMidSessionAdmitsUnfocusedVisibleActivity() {
        val activity = host.get()
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val windowInfo = MutableTestWindowInfo(initialFocused = false)
        var glass: MapGlass? = null

        activity.setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides lifecycleOwner,
                LocalWindowInfo provides windowInfo,
                LocalLiquidGlassEnabled provides true,
            ) {
                GlassHost {
                    glass =
                        rememberMapGlass(
                            registry = LocalGlassRegistry.current,
                            root = LocalView.current,
                            lifecycle = LocalLifecycleOwner.current.lifecycle,
                        )
                }
            }
        }
        ui.waitForIdle()
        assertNull("Single-window unfocused launch stays deferred", glass)
        assertEquals(0, powerSaveReceiverCount())

        // Switching into multi-window while still unfocused wakes the gate and admits after a UI frame.
        ui.runOnIdle {
            Shadows.shadowOf(activity).setInMultiWindowMode(true)
            activity.onMultiWindowModeChanged(true, activity.resources.configuration)
        }
        ui.waitForIdle()

        assertNotNull("Entering visible multi-window mode must admit without focus", glass)
        assertEquals(1, powerSaveReceiverCount())
        assertEquals(1, lifecycleOwner.registry.observerCount)
    }

    @Test
    fun optOutReenableAndHighContrastPauseCleanUpListenersAndReGateSafely() {
        val activity = host.get()
        val lifecycleOwner = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val windowInfo = MutableTestWindowInfo(initialFocused = true)
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        var registry: GlassRegistry? = null
        var registration = GlassRegistration.Inert
        var glass: MapGlass? = null

        activity.setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides lifecycleOwner,
                LocalWindowInfo provides windowInfo,
            ) {
                GlassHost {
                    registry = LocalGlassRegistry.current
                    ProvideLiquidGlassPreference(settings) {
                        glass =
                            rememberMapGlass(
                                registry = LocalGlassRegistry.current,
                                root = LocalView.current,
                                lifecycle = LocalLifecycleOwner.current.lifecycle,
                            )
                        registration = rememberGlassRegistration(GlassKind.PILL, 16.dp)
                        Box(Modifier.size(120.dp, 46.dp).then(registration.modifier))
                    }
                }
            }
        }
        ui.waitForIdle()

        assertNotNull(glass)
        assertEquals(1, powerSaveReceiverCount())
        assertEquals(1, requireNotNull(registry).registered.size)

        // Opt-out tears down MapGlass, rememberGlassAllowed, and reads nothing from LocalWindowInfo while OFF.
        val readsBeforeOptOut = windowInfo.focusReads
        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()

        assertNull(glass)
        assertEquals(0, powerSaveReceiverCount())
        assertEquals(0, lifecycleOwner.registry.observerCount)
        assertTrue(requireNotNull(registry).registered.isEmpty())

        ui.runOnIdle { windowInfo.setFocused(false) }
        ui.waitForIdle()
        assertEquals("OFF path after opt-out must not read LocalWindowInfo", readsBeforeOptOut, windowInfo.focusReads)

        // Re-enabling while unfocused restores Compose frost immediately but defers live GL until focus returns.
        ui.runOnIdle { settings.setLiquidGlass(true) }
        ui.waitForIdle()

        assertNull("Re-enabling while unfocused must defer live GL", glass)
        assertEquals(0, powerSaveReceiverCount())
        assertEquals(1, requireNotNull(registry).registered.size)
        assertFalse(registration.live)

        ui.runOnIdle { windowInfo.setFocused(true) }
        ui.waitForIdle()
        assertNotNull("Regaining focus after re-enable admits live GL", glass)
        assertEquals(1, powerSaveReceiverCount())

        // High contrast pauses LocalLiquidGlassEnabled and cleans up capability/link; clearing it restores cleanly.
        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 1)
        }
        ui.waitForIdle()
        assertNull(glass)
        assertEquals(0, powerSaveReceiverCount())

        ui.runOnIdle {
            SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        }
        ui.waitForIdle()
        assertNotNull(glass)
        assertEquals(1, powerSaveReceiverCount())
    }

    @Test
    fun disposalWhileWaitingForFocusOrPendingUiFrameCleansUpWithoutLateAdmission() {
        // Case 1: disposed while waiting for window focus.
        val unfocusedLifecycle = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val unfocusedWindow = MutableTestWindowInfo(initialFocused = false)
        var mounted by mutableStateOf(true)
        var unfocusedGlass: MapGlass? = null
        var unfocusedReady = false

        host.get().setContent {
            CompositionLocalProvider(
                LocalLifecycleOwner provides unfocusedLifecycle,
                LocalWindowInfo provides unfocusedWindow,
                LocalLiquidGlassEnabled provides true,
            ) {
                GlassHost {
                    if (mounted) {
                        val ready =
                            rememberLiveGlassReady(
                                view = LocalView.current,
                                lifecycle = LocalLifecycleOwner.current.lifecycle,
                            )
                        unfocusedReady = ready
                        unfocusedGlass =
                            rememberMapGlass(
                                registry = LocalGlassRegistry.current,
                                root = LocalView.current,
                                lifecycle = LocalLifecycleOwner.current.lifecycle,
                            )
                    }
                }
            }
        }
        ui.waitForIdle()
        assertFalse(unfocusedReady)
        assertNull(unfocusedGlass)
        assertEquals(2, unfocusedLifecycle.registry.observerCount)
        assertEquals(0, powerSaveReceiverCount())

        ui.runOnIdle { mounted = false }
        ui.waitForIdle()
        assertEquals(
            "Disposing while waiting must remove all gate observers",
            0,
            unfocusedLifecycle.registry.observerCount,
        )
        assertEquals(0, powerSaveReceiverCount())

        ui.runOnIdle { unfocusedWindow.setFocused(true) }
        ui.waitForIdle()
        assertFalse(unfocusedReady)
        assertNull(unfocusedGlass)
        assertEquals(0, unfocusedLifecycle.registry.observerCount)
        assertEquals(0, powerSaveReceiverCount())

        // Case 2: disposed synchronously while focused and suspended on the pending UI frame.
        // Replace Case 1's ComposeView so Case 2 attaches a fresh composition synchronously while autoAdvance is off.
        host.get().setContentView(View(host.get()))
        val pendingFrameLifecycle = ControlledLifecycleOwner(Lifecycle.State.RESUMED)
        val focusedWindow = MutableTestWindowInfo(initialFocused = true)
        var pendingGlass: MapGlass? = null
        var pendingReady = false

        ui.mainClock.autoAdvance = false
        try {
            host.get().setContent {
                CompositionLocalProvider(
                    LocalLifecycleOwner provides pendingFrameLifecycle,
                    LocalWindowInfo provides focusedWindow,
                    LocalLiquidGlassEnabled provides true,
                ) {
                    GlassHost {
                        pendingReady =
                            rememberLiveGlassReady(
                                view = LocalView.current,
                                lifecycle = LocalLifecycleOwner.current.lifecycle,
                            )
                        pendingGlass =
                            rememberMapGlass(
                                registry = LocalGlassRegistry.current,
                                root = LocalView.current,
                                lifecycle = LocalLifecycleOwner.current.lifecycle,
                            )
                    }
                }
            }
            ui.waitForIdle()

            assertFalse("Must stay deferred before the first UI frame passes", pendingReady)
            assertNull(pendingGlass)
            assertEquals(2, pendingFrameLifecycle.registry.observerCount)
            assertEquals(0, powerSaveReceiverCount())

            // Replace root content immediately so the composition disposes synchronously before the next frame fires.
            host.get().setContentView(View(host.get()))
            repeat(4) { ui.mainClock.advanceTimeByFrame() }

            assertFalse("Disposed latch must never fire after cancellation", pendingReady)
            assertNull(pendingGlass)
            assertEquals(0, pendingFrameLifecycle.registry.observerCount)
            assertEquals(0, powerSaveReceiverCount())
        } finally {
            ui.mainClock.autoAdvance = true
        }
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

private class MutableTestWindowInfo(initialFocused: Boolean) : WindowInfo {
    private var focusedState by mutableStateOf(initialFocused)
    var focusReads: Int = 0
        private set

    override val isWindowFocused: Boolean
        get() {
            focusReads++
            return focusedState
        }

    fun setFocused(focused: Boolean) {
        focusedState = focused
    }
}

@Composable
private fun MapGlassProbe(
    onCompose: () -> Unit,
    onGlass: (MapGlass?) -> Unit,
) {
    val glass =
        rememberMapGlass(
            registry = LocalGlassRegistry.current,
            root = LocalView.current,
            lifecycle = LocalLifecycleOwner.current.lifecycle,
        )
    SideEffect {
        onCompose()
        onGlass(glass)
    }
}
