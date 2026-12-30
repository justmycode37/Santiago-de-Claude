package app.omniroute.santiago.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.ViewParent
import android.view.ViewTreeObserver
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.ComposeView
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.search.Category
import app.omniroute.santiago.search.CategoryPlaceSheet
import app.omniroute.santiago.search.SearchScreen
import app.omniroute.santiago.search.msUntilNextMinute
import app.omniroute.santiago.search.rememberOpeningHoursMinuteTick
import app.omniroute.santiago.search.searchPalette
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.system.Fix
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kante.v1.BBox
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Counts recompositions (via [Recomposer.runningRecomposers]), root draw passes, and [GlassRegistry] notifications
 * across real frame-driven gestures for Compose performance verification.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ComposePerformanceTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private var registry: GlassRegistry? = null
    private var drawCount = 0
    private var drawListener: ViewTreeObserver.OnDrawListener? = null

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        for (name in listOf("santiago.shared", PrefsValues.FILE, "santiago.i18n")) {
            activity.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
        }
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.setLiquidGlass(true)
        drawCount = 0
        val listener = ViewTreeObserver.OnDrawListener { drawCount++ }
        drawListener = listener
        activity.window.decorView.viewTreeObserver.addOnDrawListener(listener)
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        drawListener?.let { listener ->
            if (::host.isInitialized) {
                val observer = host.get().window.decorView.viewTreeObserver
                if (observer.isAlive) observer.removeOnDrawListener(listener)
            }
        }
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun recomposerChanges(): Long = Recomposer.runningRecomposers.value.sumOf { it.changeCount }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
        ui.onRoot().fetchSemanticsNode()
    }

    private fun mountSantiago(around: ViewGroup? = null) {
        val view = ComposeView(host.get())
        view.setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(LocalReducedMotion provides false) {
                            Santiago(model, dark = false)
                        }
                    }
                }
            }
        }
        around?.addView(view)
        host.get().setContentView(around ?: view)
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        repeat(4) { frame() }
    }

    @Test
    fun homeMapAtRestAndPanZoomMetrics() {
        mountSantiago()
        // Without a map the start counts as over after 1.5 s, once. Rest begins after that.
        ui.mainClock.advanceTimeBy(1600)
        repeat(4) { frame() }
        var glassCalls = 0
        registry?.attach { _ -> glassCalls++ }
        glassCalls = 0

        // 1. At rest for 2 seconds (120 frames)
        val restRecompStart = recomposerChanges()
        val restDrawStart = drawCount
        repeat(120) { frame() }
        val restRecomps = recomposerChanges() - restRecompStart
        val restDraws = drawCount - restDrawStart
        val restGlass = glassCalls
        println("PERF_METRIC home_rest recomps=$restRecomps draws=$restDraws glass=$restGlass")
        assertEquals("Home map at rest must not recompose", 0L, restRecomps)
        assertEquals("Home map at rest must not touch GlassRegistry", 0, restGlass)

        // 2. Pan + zoom camera updates (30 frames inside z=13..15)
        val panRecompStart = recomposerChanges()
        val panDrawStart = drawCount
        glassCalls = 0
        for (i in 1..30) {
            val lat = 46.94 + i * 0.001
            val lon = 7.44 + i * 0.001
            ui.runOnUiThread {
                model.bounds =
                    BBox.newBuilder()
                        .setSouthWest(coord(lat - 0.02, lon - 0.02))
                        .setNorthEast(coord(lat + 0.02, lon + 0.02))
                        .build()
                model.zoom = 13.0 + i * 0.05
            }
            frame()
        }
        val panRecomps = recomposerChanges() - panRecompStart
        val panDraws = drawCount - panDrawStart
        println("PERF_METRIC home_pan_zoom recomps=$panRecomps draws=$panDraws glass=$glassCalls")
        assertEquals("Pan/zoom inside z=13..15 must not recompose MapWorkspace", 0L, panRecomps)
    }

    @Test
    fun aLocationFixDoesNotDrawTheWindowAgain() {
        // Robolectric never draws the window. What asks for it is an invalidation that reaches the view around Compose,
        // and that comes only from views that have been drawn since the last one.
        var asked = 0
        val around =
            object : FrameLayout(host.get()) {
                override fun onDescendantInvalidated(child: View, target: View) {
                    asked++
                    super.onDescendantInvalidated(child, target)
                }

                @Deprecated("Deprecated in Java")
                override fun invalidateChildInParent(location: IntArray?, dirty: Rect?): ViewParent? {
                    asked++
                    @Suppress("DEPRECATION")
                    return super.invalidateChildInParent(location, dirty)
                }
            }
        mountSantiago(around)
        ui.mainClock.advanceTimeBy(1600)
        val canvas = Canvas(Bitmap.createBitmap(412, 892, Bitmap.Config.ARGB_8888))
        fun fix(second: Int) {
            ui.runOnUiThread { around.draw(canvas) }
            ui.runOnUiThread {
                model.fix = Fix(coord(47.3782, 8.5402), 5f, SystemClock.elapsedRealtime() + second, null, null)
            }
            repeat(3) { frame() }
        }
        fix(0)
        repeat(20) { frame() }
        assertTrue("The start has to be counted", asked > 0)
        val recomps = recomposerChanges()
        asked = 0
        for (second in 1..5) fix(second)
        println("PERF_METRIC home_fix recomps=${recomposerChanges() - recomps} asked=$asked")
        assertTrue("The fixes have to arrive", recomposerChanges() > recomps)
        assertEquals("Nothing on the screen changed, so nothing may be drawn", 0, asked)
    }

    @Test
    fun draggingBottomBarAndSettingsSlideMetrics() {
        mountSantiago()
        var glassCalls = 0
        registry?.attach { _ -> glassCalls++ }
        glassCalls = 0

        val satellite = ui.onNodeWithContentDescription("Satellite").fetchSemanticsNode().boundsInRoot.center
        val maps = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
        val settings = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center

        val dragRecompStart = recomposerChanges()
        val dragDrawStart = drawCount

        ui.onRoot().performTouchInput { down(maps) }
        frame()
        // Drag Maps -> Satellite -> Settings -> Maps
        val waypoints = listOf(satellite, maps, settings, maps)
        var current = maps
        for (target in waypoints) {
            for (step in 1..8) {
                val next = current + (target - current) * (step / 8f)
                ui.onRoot().performTouchInput { moveTo(next) }
                frame()
            }
            current = target
        }
        ui.onRoot().performTouchInput { up() }
        repeat(45) { frame() }

        val dragRecomps = recomposerChanges() - dragRecompStart
        val dragDraws = drawCount - dragDrawStart
        println("PERF_METRIC bar_drag_and_settings_peek recomps=$dragRecomps draws=$dragDraws glass=$glassCalls")
        assertTrue("Drag gesture moved glass", glassCalls > 0)
        assertTrue("Expected <= 20 recompositions during bar drag, got $dragRecomps", dragRecomps <= 20L)
    }

    @Test
    fun pullingMapLayersUpAndSettlingMetrics() {
        mountSantiago()
        var glassCalls = 0
        registry?.attach { _ -> glassCalls++ }
        glassCalls = 0

        val maps = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
        val startRecomp = recomposerChanges()
        val startDraw = drawCount

        ui.onRoot().performTouchInput { down(maps) }
        frame()
        for (step in 1..12) {
            val next = maps + Offset(0f, -6f * step)
            ui.onRoot().performTouchInput { moveTo(next) }
            frame()
        }
        ui.onRoot().performTouchInput { up() }
        repeat(40) { frame() }

        val pullRecomps = recomposerChanges() - startRecomp
        val pullDraws = drawCount - startDraw
        println("PERF_METRIC pull_layers_up recomps=$pullRecomps draws=$pullDraws glass=$glassCalls")
    }

    @Test
    fun openingAndClosingSearchFromExpandedPlannerMetrics() {
        mountSantiago()
        ui.runOnUiThread { model.destination = PhoneExperienceFixtures.zurich }
        repeat(30) { frame() }

        var glassCalls = 0
        registry?.attach { _ -> glassCalls++ }
        glassCalls = 0

        val startRecomp = recomposerChanges()
        val startDraw = drawCount

        ui.runOnUiThread { model.search(start = false) }
        repeat(45) { frame() }
        ui.runOnUiThread { model.back() }
        repeat(45) { frame() }

        val searchRecomps = recomposerChanges() - startRecomp
        val searchDraws = drawCount - startDraw
        println("PERF_METRIC search_open_close recomps=$searchRecomps draws=$searchDraws glass=$glassCalls")
        assertTrue("Expected <= 16 recompositions during search open/close, got $searchRecomps", searchRecomps <= 16L)
    }

    @Test
    fun plannerExpandCollapseMetrics() {
        mountSantiago()
        val startRecomp = recomposerChanges()
        val startDraw = drawCount

        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        repeat(35) { frame() }
        ui.onNodeWithText("Close").performClick()
        repeat(35) { frame() }

        val recomps = recomposerChanges() - startRecomp
        val draws = drawCount - startDraw
        println("PERF_METRIC planner_expand_collapse recomps=$recomps draws=$draws")
    }

    @Test
    fun settingsControlsAndSwitchToggleMetrics() {
        var checked by mutableStateOf(false)
        var selectedTheme by mutableStateOf("system")
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(LocalReducedMotion provides false) {
                        Column(Modifier.fillMaxWidth()) {
                            SettingsAppearanceCard(
                                liquidGlassEnabled = true,
                                highContrastActive = false,
                                appearance = GlassAppearance(),
                                onClick = {},
                            )
                            AppThemeControl(selected = selectedTheme, onSelect = { selectedTheme = it })
                            WebSettingsToggle(
                                title = "Live vehicles",
                                checked = checked,
                                iconPath = WebIcons.LiveVehicles,
                                onCheckedChange = { checked = it },
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        repeat(3) { frame() }

        // 1. Toggle switch animation (25 frames)
        val switchStart = recomposerChanges()
        ui.runOnUiThread { checked = true }
        repeat(25) { frame() }
        val switchRecomps = recomposerChanges() - switchStart

        // 2. Theme segmented control slide animation (25 frames)
        val segStart = recomposerChanges()
        ui.runOnUiThread { selectedTheme = "dark" }
        repeat(25) { frame() }
        val segRecomps = recomposerChanges() - segStart

        // 3. Appearance card press & release (25 frames)
        val cardCenter = ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).fetchSemanticsNode().boundsInRoot.center
        val cardStart = recomposerChanges()
        ui.onRoot().performTouchInput { down(cardCenter) }
        repeat(10) { frame() }
        ui.onRoot().performTouchInput { up() }
        repeat(15) { frame() }
        val cardRecomps = recomposerChanges() - cardStart

        println("PERF_METRIC settings_controls switch=$switchRecomps segment=$segRecomps cardPress=$cardRecomps")
        assertTrue("Switch toggle should not recompose per animation frame: $switchRecomps", switchRecomps <= 2L)
        assertTrue("Segment slide should not recompose per animation frame: $segRecomps", segRecomps <= 2L)
        assertTrue("Appearance card press should not recompose per animation frame: $cardRecomps", cardRecomps <= 3L)
    }

    @Test
    fun backgroundClockTickersStopBelowStartedAndSleepToMinuteBoundary() {
        assertEquals(60_000L, msUntilNextMinute(0L))
        assertEquals(59_999L, msUntilNextMinute(1L))
        assertEquals(1L, msUntilNextMinute(59_999L))
        assertEquals(60_000L, msUntilNextMinute(60_000L))
        assertEquals(14_877L, msUntilNextMinute(60_000L * 28_000_000L + 45_123L))

        val owner =
            object : LifecycleOwner {
                val registry = LifecycleRegistry(this)
                override val lifecycle: Lifecycle
                    get() = registry
            }
        ui.runOnUiThread { owner.registry.currentState = Lifecycle.State.STARTED }

        var fakeNowMs = 120_000L + 5_000L // 55 s before minute 3
        var pillCalls = 0
        var hoursCalls = 0
        var pillNowState: androidx.compose.runtime.State<Long>? = null
        var minuteTickState: androidx.compose.runtime.State<Long>? = null

        host.get().setContent {
            CompositionLocalProvider(LocalLifecycleOwner provides owner) {
                pillNowState =
                    rememberStartedClockMs(intervalMs = 5_000L) {
                        pillCalls++
                        fakeNowMs
                    }
                minuteTickState =
                    rememberOpeningHoursMinuteTick(active = true) {
                        hoursCalls++
                        fakeNowMs
                    }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false

        val initialPillCalls = pillCalls
        val initialHoursCalls = hoursCalls
        assertEquals(2L, minuteTickState!!.value)

        // Advance 35 s while STARTED: pill ticks (every 5 s), opening hours sleeps past 30 s to the minute boundary.
        fakeNowMs = 120_000L + 40_000L
        ui.mainClock.advanceTimeBy(35_000L)
        frame()
        assertTrue("Pill clock should tick while STARTED", pillCalls > initialPillCalls)
        assertEquals("Opening-hours ticker must sleep until minute boundary, not 30 s", initialHoursCalls, hoursCalls)
        assertEquals(160_000L, pillNowState!!.value)

        // Advance another 21 s (total 56 s > 55 s): opening hours wakes at the minute boundary.
        fakeNowMs = 180_000L
        ui.mainClock.advanceTimeBy(21_000L)
        frame()
        assertTrue("Opening-hours ticker should wake on minute boundary", hoursCalls > initialHoursCalls)
        assertEquals(180_000L, pillNowState!!.value)
        assertEquals(3L, minuteTickState!!.value)

        // Move lifecycle to CREATED (background): neither loop may tick.
        ui.runOnUiThread { owner.registry.currentState = Lifecycle.State.CREATED }
        frame()
        val stoppedPillCalls = pillCalls
        val stoppedHoursCalls = hoursCalls
        fakeNowMs = 300_000L
        ui.mainClock.advanceTimeBy(120_000L)
        frame()
        assertEquals("Pill clock must not tick while CREATED", stoppedPillCalls, pillCalls)
        assertEquals("Opening-hours ticker must not tick while CREATED", stoppedHoursCalls, hoursCalls)

        // Return to STARTED: both immediately refresh with current time.
        ui.runOnUiThread { owner.registry.currentState = Lifecycle.State.STARTED }
        frame()
        assertTrue("Pill clock should resume on STARTED", pillCalls > stoppedPillCalls)
        assertTrue("Opening-hours ticker should resume on STARTED", hoursCalls > stoppedHoursCalls)
        assertEquals(300_000L, pillNowState!!.value)
        assertEquals(5L, minuteTickState!!.value)
    }

    @Test
    fun searchBusyProgressAndSkeletonAndSatelliteLoadingMetrics() {
        var satLoading by mutableStateOf(true)
        host.get().setContent {
            GlassHost {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            Box(Modifier.fillMaxSize()) {
                                CategoryPlaceSheet(
                                    category = Category("Cafes", listOf("amenity=cafe"), emptyList()),
                                    results = null,
                                    rows = emptyList(),
                                    busy = true,
                                    list = androidx.compose.foundation.lazy.rememberLazyListState(),
                                    palette = searchPalette(dark = false),
                                    reducedMotion = false,
                                    pickingRole = false,
                                    announcement = "",
                                    onSearchArea = {},
                                    onRetry = {},
                                    onClose = {},
                                    onSelectPlace = {},
                                )
                                MapBottomBar(
                                    model = model,
                                    satelliteLoading = satLoading,
                                    modifier = Modifier.align(Alignment.BottomCenter),
                                )
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.runOnUiThread { model.selectMap(true) }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        repeat(3) { frame() }

        val startRecomp = recomposerChanges()
        repeat(30) { frame() }
        val loadingRecomps = recomposerChanges() - startRecomp
        println("PERF_METRIC infinite_loading_animations recomps=$loadingRecomps")
    }
}
