package app.omniroute.santiago.ui

import android.content.Context
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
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
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapSheetUxTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            host.pause().stop().destroy()
        }
    }

    @Test
    fun pureSheetPositionsAccessibilityCompactAndElasticClampContracts() {
        val a = SheetPositions(available = 800f, peek = 116f, middle = 0.5f, inset = 12f)
        val b = SheetPositions(available = 800f, peek = 116f, middle = 0.5f, inset = 12f)
        val c = SheetPositions(available = 800f, peek = 116f, middle = 0.45f, inset = 12f)
        assertEquals(a, b)
        assertEquals(a.hashCode(), b.hashCode())
        assertNotEquals(a, c)

        // Three-stop phone: tap toggles low -> mid / mid|full -> low; accessibility steps all 3 detents
        assertTrue(a.hasMultipleStops)
        assertEquals(0.5f, a.tapTargetFraction(0.12f), 0f)
        assertEquals(0.12f, a.tapTargetFraction(0.5f), 0f)
        assertEquals(0.12f, a.tapTargetFraction(0.97f), 0f)
        assertEquals(0.97f, a.expandTargetFraction(0.12f)!!, 0f)
        assertEquals(0.97f, a.expandTargetFraction(0.5f)!!, 0f)
        assertNull(a.expandTargetFraction(0.97f))
        assertNull(a.collapseTargetFraction(0.12f))
        assertEquals(0.12f, a.collapseTargetFraction(0.5f)!!, 0f)
        assertEquals(0.5f, a.collapseTargetFraction(0.97f)!!, 0f)
        assertEquals(26f, sheetHandleHeightDp(a), 0f)

        // Two-stop compact screen (mid == null): tap from low expands directly to 0.97f
        val compact = SheetPositions(available = 310f, peek = 116f, middle = 0.5f, inset = 12f)
        assertNull(compact.mid)
        assertTrue(compact.hasMultipleStops)
        assertEquals(0.97f, compact.tapTargetFraction(0.12f), 0f)
        assertTrue(compact.isAtFull(0.5f))
        assertNull(compact.expandTargetFraction(0.5f))
        assertEquals(0.12f, compact.collapseTargetFraction(0.97f)!!, 0f)
        assertEquals(26f, sheetHandleHeightDp(compact), 0f)

        // Single-stop ultra-compact window: handle height trims to 20dp and exposes no dead actions
        val singleStop = SheetPositions(available = 110f, peek = 116f, middle = 0.5f, inset = 12f)
        assertFalse(singleStop.hasMultipleStops)
        assertNull(singleStop.expandTargetFraction(0.12f))
        assertNull(singleStop.collapseTargetFraction(0.97f))
        assertEquals(20f, sheetHandleHeightDp(singleStop), 0f)

        // Deep downward drag clamps raw travel at the 48dp elastic floor so upward reversal has zero dead zone
        val clampedMin = a.clampRawDrag(-500f)
        assertEquals(48f, a.elastic(clampedMin), 0.01f)
        assertTrue(a.elastic(clampedMin + 10f) > 51f)
    }

    @Test
    fun handleAccessibilityActionsReachAllDetentsAndCompactHeightSuppressesDeadActions() {
        var stops by mutableStateOf(SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f))
        var fraction by mutableFloatStateOf(0.12f)

        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    Box(Modifier.size(412.dp, 800.dp)) {
                        MapSheet(
                            target =
                                SheetTarget(
                                    panel = Panel.Details,
                                    fraction = fraction,
                                    stops = stops,
                                    side = 0.dp,
                                    bottom = 80.dp,
                                ),
                            onAdjust = { fraction = it },
                        ) { _, modifier ->
                            Box(modifier.testTag("sheet-body"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        // Low stop: "Expand" + state "Collapsed", Expand action present, Collapse absent
        val lowSem = ui.onNodeWithContentDescription("Expand").fetchSemanticsNode()
        assertEquals("Collapsed", lowSem.config.getOrNull(SemanticsProperties.StateDescription))
        assertTrue(SemanticsActions.Expand in lowSem.config)
        assertNull(lowSem.config.getOrNull(SemanticsActions.Collapse))

        // Accessibility Expand jumps to full (0.97f)
        ui.onNodeWithContentDescription("Expand").performSemanticsAction(SemanticsActions.Expand)
        ui.waitForIdle()
        assertEquals(0.97f, fraction, 0.001f)
        val fullSem = ui.onNodeWithContentDescription("Collapse").fetchSemanticsNode()
        assertEquals("Expanded", fullSem.config.getOrNull(SemanticsProperties.StateDescription))
        assertNull(fullSem.config.getOrNull(SemanticsActions.Expand))
        assertTrue(SemanticsActions.Collapse in fullSem.config)

        // Accessibility Collapse from full steps through mid (0.5f) so TalkBack reaches all 3 stops
        ui.onNodeWithContentDescription("Collapse").performSemanticsAction(SemanticsActions.Collapse)
        ui.waitForIdle()
        assertEquals(0.5f, fraction, 0.001f)
        val midSem = ui.onNodeWithContentDescription("Collapse").fetchSemanticsNode()
        assertTrue(SemanticsActions.Expand in midSem.config)
        assertTrue(SemanticsActions.Collapse in midSem.config)

        // Accessibility Collapse from mid lands at low (0.12f)
        ui.onNodeWithContentDescription("Collapse").performSemanticsAction(SemanticsActions.Collapse)
        ui.waitForIdle()
        assertEquals(0.12f, fraction, 0.001f)

        // Compact 2-stop layout: tapping Expand jumps directly to 0.97f
        ui.runOnIdle {
            stops = SheetPositions(available = 310f, peek = 116f, middle = 0.5f, inset = 12f)
            fraction = 0.12f
        }
        ui.waitForIdle()
        ui.onNodeWithContentDescription("Expand").performClick()
        ui.waitForIdle()
        assertEquals(0.97f, fraction, 0.001f)

        // Ultra-compact single-stop layout: handle trims to 20dp and suppresses dead button actions
        ui.runOnIdle {
            stops = SheetPositions(available = 110f, peek = 116f, middle = 0.5f, inset = 12f)
        }
        ui.waitForIdle()
        val singleHandle = ui.onNodeWithTag(SHEET_HANDLE_TAG, useUnmergedTree = true).fetchSemanticsNode()
        assertEquals(20f, singleHandle.boundsInRoot.height, 1f)
        assertNull(singleHandle.config.getOrNull(SemanticsActions.OnClick))
        assertNull(singleHandle.config.getOrNull(SemanticsActions.Expand))
        assertNull(singleHandle.config.getOrNull(SemanticsActions.Collapse))
    }

    @Test
    fun settleDoesNotSnapWhenStopsRecomputeMidFlightAndReducedMotionSnaps() {
        val rootHeight = 800f
        val bottomReserve = 80f
        val available = rootHeight - bottomReserve
        var stops by mutableStateOf(SheetPositions(available = available, peek = 116f, middle = 0.5f, inset = 12f))
        var fraction by mutableFloatStateOf(0.97f)
        var reduced by mutableStateOf(false)

        host.get().setContent {
            SantiagoTheme("en", true) {
                CompositionLocalProvider(LocalReducedMotion provides reduced) {
                    Box(Modifier.size(412.dp, rootHeight.dp)) {
                        MapSheet(
                            target =
                                SheetTarget(
                                    panel = Panel.Results,
                                    fraction = fraction,
                                    stops = stops,
                                    side = 0.dp,
                                    bottom = bottomReserve.dp,
                                ),
                            onAdjust = { fraction = it },
                        ) { _, modifier ->
                            Box(modifier.testTag("sheet-body"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.mainClock.autoAdvance = false
        try {
            // Programmatically settle from full (708dp) to mid (360dp)
            ui.runOnIdle { fraction = 0.5f }
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeBy(64L)

            val beforeRecomputeTop =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top
            // Still mid-flight between full top (12) and mid top (360)
            assertTrue("Expected sheet in-flight, got top=$beforeRecomputeTop", beforeRecomputeTop in 25f..320f)

            // Simulate PlannerBar mounting below 0.80f and recomputing SheetPositions mid-settle
            stops = SheetPositions(available = available, peek = 116f, middle = 330f / available, inset = 12f)
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeBy(16L)

            val afterRecomputeTop =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top
            // Must NOT teleport straight to final top (720 - 330 = 390) in one 16ms frame
            assertTrue(
                "Mid-flight stops update snapped from $beforeRecomputeTop to $afterRecomputeTop",
                abs(afterRecomputeTop - beforeRecomputeTop) < 85f && afterRecomputeTop < 375f,
            )

            // Toggling reduced motion mid-flight immediately snaps to final resting height (390)
            reduced = true
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeBy(16L)
            val snappedTop =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top
            assertEquals(available - 330f, snappedTop, 1f)
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    @Config(sdk = [35], qualifiers = "w840dp-h760dp-mdpi")
    fun wideSideSheetSafeBottomInsetAndImmediatePinDragClearOnDismiss() {
        val rootHeight = 760f
        val navInset = 48f
        val stops = SheetPositions(available = rootHeight - navInset, peek = 116f, middle = 0.5f, inset = 12f)
        val pinDrag =
            PinDragController().apply {
                updateDensity(1f)
                updateMapBounds(Rect(0f, 0f, 840f, rootHeight))
            }
        var open by mutableStateOf(true)

        host.get().setContent {
            SantiagoTheme("en", true) {
                CompositionLocalProvider(
                    LocalReducedMotion provides false,
                ) {
                    Box(Modifier.size(840.dp, rootHeight.dp)) {
                        MapSheet(
                            target =
                                if (open) {
                                    SheetTarget(
                                        panel = Panel.FollowRide,
                                        fraction = 0.5f,
                                        stops = stops,
                                        side = 420.dp,
                                        bottom = navInset.dp,
                                    )
                                } else {
                                    null
                                },
                            onAdjust = {},
                            pinDrag = pinDrag,
                        ) { _, modifier ->
                            Box(modifier.testTag("wide-body"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val surfaceBounds =
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val bodyBounds = ui.onNodeWithTag("wide-body", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals(420f, surfaceBounds.width, 1f)
        assertEquals(rootHeight, surfaceBounds.bottom, 1f)
        assertEquals(rootHeight - navInset, bodyBounds.bottom, 1f)
        ui.onNodeWithTag(SHEET_BOTTOM_FILLER_TAG, useUnmergedTree = true).assertDoesNotExist()

        // Pin drop over open side sheet (x=200, tipY=400) is blocked
        val s1 = pinDrag.begin(start = false, pointerInRoot = Offset(200f, 452f), liftPx = 52f)
        assertFalse(pinDrag.active!!.canDrop)
        pinDrag.cancel()
        assertFalse(pinDrag.isSessionActive(s1))

        // Dismissing sheet clears pinDrag bounds immediately without waiting for the 190ms exit slide
        ui.mainClock.autoAdvance = false
        try {
            open = false
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeBy(16L)

            val s2 = pinDrag.begin(start = false, pointerInRoot = Offset(200f, 452f), liftPx = 52f)
            assertTrue("Expected pin drop unblocked immediately upon dismissal", pinDrag.active!!.canDrop)
            pinDrag.cancel()
            assertFalse(pinDrag.isSessionActive(s2))
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun normalMotionFlingNearBoundsNeverOvershootsFullOrLow() {
        val stops = SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f)
        val committed = mutableListOf<Float>()
        lateinit var drag: SheetDrag

        host.get().setContent {
            val scope = rememberCoroutineScope()
            drag =
                remember(scope) {
                    SheetDrag(
                        stops = stops,
                        density = 1f,
                        scope = scope,
                        reduced = false,
                        initialFraction = 0.5f,
                        commit = { committed.add(it) },
                    )
                }
        }
        ui.waitForIdle()

        ui.mainClock.autoAdvance = false
        try {
            // Extreme upward fling 8dp below full must settle monotonically without overshooting full
            drag.beginTouchDrag()
            drag.drag(-340f)
            assertEquals(700f, drag.height, 0.01f)
            drag.finish(-3600f)
            var prev = drag.height
            repeat(35) {
                ui.mainClock.advanceTimeBy(16L)
                val h = drag.height
                assertTrue("Upward fling overshot full (${stops.full}): h=$h", h <= stops.full + 0.01f)
                assertTrue("Upward fling reversed below previous ($prev): h=$h", h >= prev - 0.01f)
                prev = h
            }
            assertEquals(stops.full, drag.height, 0.01f)
            assertEquals(0.97f, committed.last(), 0f)

            // Extreme downward fling 8dp above low must settle monotonically without dipping below low
            drag.beginTouchDrag()
            drag.drag(584f)
            assertEquals(124f, drag.height, 0.01f)
            drag.finish(3600f)
            prev = drag.height
            repeat(35) {
                ui.mainClock.advanceTimeBy(16L)
                val h = drag.height
                assertTrue("Downward fling undershot low (${stops.low}): h=$h", h >= stops.low - 0.01f)
                assertTrue("Downward fling reversed above previous ($prev): h=$h", h <= prev + 0.01f)
                prev = h
            }
            assertEquals(stops.low, drag.height, 0.01f)
            assertEquals(0.12f, committed.last(), 0f)
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun quickRegrabAfterFinishAndElasticReboundPreservesContinuityWithoutDeadZone() {
        val stops = SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f)
        val committed = mutableListOf<Float>()
        lateinit var drag: SheetDrag

        host.get().setContent {
            val scope = rememberCoroutineScope()
            drag =
                remember(scope) {
                    SheetDrag(
                        stops = stops,
                        density = 1f,
                        scope = scope,
                        reduced = false,
                        initialFraction = 0.5f,
                        commit = { committed.add(it) },
                    )
                }
        }
        ui.waitForIdle()

        ui.mainClock.autoAdvance = false
        try {
            // Re-grab right after finish before committed fraction echoes back via updateConfig
            drag.beginTouchDrag()
            drag.drag(-250f)
            drag.finish(-1500f)
            assertEquals(0.97f, committed.last(), 0f)
            ui.mainClock.advanceTimeBy(32L)

            drag.beginTouchDrag()
            drag.drag(40f)
            val heldHeight = drag.height
            drag.updateConfig(stops, 1f, false, externalFraction = 0.97f)
            assertTrue("Echoed commit must not wipe active drag", drag.activelyDragging)
            assertEquals("Echoed commit must not yank height during active drag", heldHeight, drag.height, 0.01f)
            ui.mainClock.advanceTimeBy(64L)
            assertEquals(heldHeight, drag.height, 0.01f)
            drag.finish(1200f)
            drag.updateConfig(stops, 1f, false, externalFraction = committed.last())
            repeat(35) { ui.mainClock.advanceTimeBy(16L) }
            assertEquals(stops.mid!!, drag.height, 0.01f)

            // Deep over-full drag clamps at visible ceiling and reverses on first downward pixel
            drag.updateConfig(stops, 1f, false, externalFraction = 0.97f)
            repeat(35) { ui.mainClock.advanceTimeBy(16L) }
            assertEquals(stops.full, drag.height, 0.01f)

            drag.beginTouchDrag()
            drag.drag(-300f)
            assertEquals(720f, drag.height, 0.01f)
            drag.drag(2f)
            assertTrue("Over-full reversal must move on first downward drag, got ${drag.height}", drag.height < 720f)

            // Mid-rebound re-grab above full must not double-apply elastic and jump downward
            drag.drag(-20f)
            assertEquals(720f, drag.height, 0.01f)
            drag.finish(0f)
            ui.mainClock.advanceTimeBy(48L)
            val overFullMidRebound = drag.height
            assertTrue(
                "Expected over-full rebound in flight, got $overFullMidRebound",
                overFullMidRebound in 709f..719.8f,
            )
            drag.beginTouchDrag()
            drag.drag(-2f)
            assertTrue(
                "Upward re-grab during over-full rebound jumped down: before=$overFullMidRebound after=${drag.height}",
                drag.height > overFullMidRebound,
            )
            drag.finish(0f)
            repeat(35) { ui.mainClock.advanceTimeBy(16L) }

            // Mid-rebound re-grab below low must not double-apply elastic and jump upward
            drag.updateConfig(stops, 1f, false, externalFraction = 0.12f)
            repeat(35) { ui.mainClock.advanceTimeBy(16L) }
            assertEquals(stops.low, drag.height, 0.01f)
            drag.beginTouchDrag()
            drag.drag(150f)
            assertTrue(drag.height < 80f)
            drag.finish(0f)
            ui.mainClock.advanceTimeBy(48L)
            val belowLowMidRebound = drag.height
            assertTrue("Expected below-low rebound in flight, got $belowLowMidRebound", belowLowMidRebound in 50f..112f)
            drag.beginTouchDrag()
            drag.drag(2f)
            assertTrue(
                "Downward re-grab during below-low rebound jumped up: before=$belowLowMidRebound after=${drag.height}",
                drag.height < belowLowMidRebound,
            )
            drag.finish(0f)
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun nestedScrollHandsOffFlingsToChildAcrossFullAndHandlesWideRotationAndIme() {
        val stops = SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f)
        val committed = mutableListOf<Float>()
        lateinit var drag: SheetDrag

        host.get().setContent {
            val scope = rememberCoroutineScope()
            drag =
                remember(scope) {
                    SheetDrag(
                        stops = stops,
                        density = 1f,
                        scope = scope,
                        reduced = false,
                        initialFraction = 0.5f,
                        commit = { committed.add(it) },
                    )
                }
        }
        ui.waitForIdle()

        // Crossing full hands off immediately: child receives upward AND reversed downward flings
        val consumed = drag.onPreScroll(Offset(0f, -500f), NestedScrollSource.UserInput)
        assertEquals(-348f, consumed.y, 0.5f)
        assertEquals(stops.full, drag.height, 0.01f)
        assertEquals(0.97f, committed.last(), 0f)
        assertEquals(Velocity.Zero, runBlocking { drag.onPreFling(Velocity(0f, -2400f)) })
        assertFalse("Sheet must not double-consume upward fling into a spring", drag.isSettling)
        assertEquals(Velocity.Zero, runBlocking { drag.onPreFling(Velocity(0f, 1800f)) })
        assertEquals(stops.full, drag.height, 0.01f)

        // Near-full with non-null raw still yields upward prefling to child without double-consuming
        drag.updateConfig(stops, 1f, false, externalFraction = 0.97f)
        drag.updateConfig(stops, 1f, true, externalFraction = 0.5f)
        drag.updateConfig(stops, 1f, false, externalFraction = 0.5f)
        committed.clear()
        drag.onPreScroll(Offset(0f, -347.7f), NestedScrollSource.UserInput)
        assertEquals(stops.full - 0.3f, drag.height, 0.05f)
        assertEquals(Velocity.Zero, runBlocking { drag.onPreFling(Velocity(0f, -2400f)) })
        assertFalse(drag.isSettling)
        assertEquals(stops.full, drag.height, 0.01f)
        assertEquals(0.97f, committed.last(), 0f)

        // Rotating into wide side-sheet mode cancels active drag; returning to portrait snaps cleanly
        drag.beginTouchDrag()
        drag.drag(120f)
        assertTrue(drag.activelyDragging)
        drag.updateConfig(stops, 1f, false, externalFraction = 0.97f, newWide = true)
        assertFalse(drag.activelyDragging)
        assertFalse(drag.isSettling)
        assertEquals(stops.full, drag.height, 0.01f)

        val portraitStops = SheetPositions(available = 680f, peek = 116f, middle = 0.5f, inset = 12f)
        drag.updateConfig(portraitStops, 1f, false, externalFraction = 0.97f, newWide = false)
        assertEquals(portraitStops.full, drag.height, 0.01f)
        assertFalse(drag.isSettling)

        // IME inset frames shrink available height synchronously without launching a lagging tween
        for (imeAvailable in listOf(580f, 460f, 360f)) {
            val imeStops = SheetPositions(available = imeAvailable, peek = 116f, middle = 0.5f, inset = 12f)
            drag.updateConfig(imeStops, 1f, false, externalFraction = 0.97f, newWide = false)
            assertEquals(imeStops.full, drag.height, 0.01f)
            assertFalse(drag.isSettling)
        }

        // End-to-end LazyColumn nested scroll crosses full and scrolls child in one gesture
        var fraction by mutableFloatStateOf(0.5f)
        var observedListState: LazyListState? = null
        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalReducedMotion provides false) {
                    Box(Modifier.size(412.dp, 800.dp)) {
                        MapSheet(
                            target =
                                SheetTarget(
                                    panel = Panel.Results,
                                    fraction = fraction,
                                    stops = stops,
                                    side = 0.dp,
                                    bottom = 80.dp,
                                ),
                            onAdjust = { fraction = it },
                        ) { _, modifier ->
                            val listState = rememberLazyListState()
                            observedListState = listState
                            LazyColumn(state = listState, modifier = modifier.testTag("handoff-list")) {
                                items(40) { index ->
                                    Box(Modifier.fillMaxWidth().height(48.dp)) {
                                        Text("Item $index")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.onNodeWithTag("handoff-list").performTouchInput {
            down(Offset(width * 0.5f, height * 0.85f))
            // Vary step delta around -48px (same -576px total) so moving the sheet by the exact
            // previous step never leaves an identical local Offset that Compose deduplicates.
            repeat(12) { step -> moveBy(Offset(0f, -(44f + (step % 3) * 4f))) }
            up()
        }
        ui.waitForIdle()
        assertEquals(0.97f, fraction, 0.001f)
        val scrolled = observedListState!!
        assertTrue(
            "Child LazyColumn should scroll seamlessly after crossing full",
            scrolled.firstVisibleItemIndex > 0 || scrolled.firstVisibleItemScrollOffset > 0,
        )
    }

    @Test
    fun holdingTheHandleDoesNotRecomposeTheSheet() {
        val stops = SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f)
        var fraction by mutableFloatStateOf(0.5f)
        var bodyCompositions = 0

        host.get().setContent {
            SantiagoTheme("en", true) {
                CompositionLocalProvider(
                    LocalReducedMotion provides false,
                ) {
                    Box(Modifier.size(412.dp, 800.dp)) {
                        MapSheet(
                            target =
                                SheetTarget(
                                    panel = Panel.Details,
                                    fraction = fraction,
                                    stops = stops,
                                    side = 0.dp,
                                    bottom = 80.dp,
                                ),
                            onAdjust = { fraction = it },
                        ) { _, modifier ->
                            SideEffect { bodyCompositions++ }
                            Box(modifier.testTag("recomp-body"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        val baseline = bodyCompositions

        ui.mainClock.autoAdvance = false
        try {
            val handle = ui.onNodeWithTag(SHEET_HANDLE_TAG, useUnmergedTree = true)
            val restTop =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top
            handle.performTouchInput {
                down(center)
                moveBy(Offset(0f, -30f), delayMillis = 80L)
            }
            repeat(12) {
                Snapshot.sendApplyNotifications()
                ui.mainClock.advanceTimeBy(16L)
            }
            val draggedTop =
                ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top
            assertTrue(
                "Expected drag to move sheet upward: rest=$restTop dragged=$draggedTop",
                draggedTop < restTop - 2f,
            )
            handle.performTouchInput {
                advanceEventTime(100L)
                up()
            }
            repeat(20) {
                Snapshot.sendApplyNotifications()
                ui.mainClock.advanceTimeBy(16L)
            }
            assertEquals("The handle's animation must not recompose sheet content", baseline, bodyCompositions)
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun compactInteractiveHandleKeepsAccessibleTapTarget() {
        val compactInteractive = SheetPositions(available = 175f, peek = 116f, middle = 0.5f, inset = 12f)
        var fraction by mutableFloatStateOf(0.12f)

        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    Box(Modifier.size(412.dp, 223.dp)) {
                        MapSheet(
                            target =
                                SheetTarget(
                                    panel = Panel.Details,
                                    fraction = fraction,
                                    stops = compactInteractive,
                                    side = 0.dp,
                                    bottom = 48.dp,
                                ),
                            onAdjust = { fraction = it },
                        ) { _, modifier ->
                            Box(modifier.testTag("compact-interactive-body"))
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val handleNode = ui.onNodeWithTag(SHEET_HANDLE_TAG, useUnmergedTree = true).fetchSemanticsNode()
        assertEquals(26f, handleNode.boundsInRoot.height, 1f)
        assertTrue(SemanticsActions.OnClick in handleNode.config)
        assertTrue(SemanticsActions.Expand in handleNode.config)

        ui.onNodeWithContentDescription("Expand").performClick()
        ui.waitForIdle()
        assertEquals(0.97f, fraction, 0.001f)
    }
}
