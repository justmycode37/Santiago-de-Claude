package app.omniroute.santiago.ui.glass

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.BAR_BOTTOM_SCRIM_TAG
import app.omniroute.santiago.MapAttributionPlacement
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.RELOCATED_ATTRIBUTION_TAG
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.map.glass.MapGlass
import app.omniroute.santiago.mapAttributionHeightDp
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.resolveMapAttributionPlacement
import app.omniroute.santiago.ui.BAR_SURFACE_TAG
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.MapBottomBar
import app.omniroute.santiago.ui.PIN_DRAG_CARD_ALPHA
import app.omniroute.santiago.ui.PinDragController
import app.omniroute.santiago.ui.PinDragOverlay
import app.omniroute.santiago.ui.PlannerBar
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.SettingsPeekState
import app.omniroute.santiago.ui.TOPICS_POPOVER_TAG
import app.omniroute.santiago.ui.journeyPillLiveBackdrop
import app.omniroute.santiago.ui.plannerBarGlassKind
import app.omniroute.santiago.ui.plannerBarLiveBackdrop
import app.omniroute.santiago.ui.rememberPinDragController
import app.omniroute.santiago.ui.settingsCover
import app.omniroute.santiago.ui.settingsShownSlide
import app.omniroute.santiago.ui.topicsPopoverLiveBackdrop
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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
class MapChromeGlassMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val destPinDesc = "Destination pin: drag it onto the map, or tap it and then tap the map"

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences(PrefsValues.FILE, 0).edit().clear().commit()
        model = Planner(host.get().application)
        model.ready = true
        model.settings.completeIntro()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun flushPausedFrame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    @Test
    fun pureGlassMotionGatingRulesCoverEarlyPeekPopoverSettleAndPinRelease() {
        // 1. Settings covers its own part of the window from the first pixel on, and nothing while it is out.
        val peek = SettingsPeekState()
        fun page() =
            settingsCover(
                settingsShownSlide(settingsOpen = false, peek = peek, reducedMotion = false),
                rootWidth = 400f,
                rtl = false,
            )
        assertNull(page())

        // Dragging between Satellite and Maps (reveal == 0) while closed covers nothing
        peek.preview(0f, settingsOpen = false)
        assertNull(page())
        peek.preview(0.01f, settingsOpen = false)
        assertEquals(396f, page()!!.left, 0.01f)
        peek.preview(0.14f, settingsOpen = false)
        assertEquals(344f, page()!!.left, 0.01f)
        peek.snap(false)
        assertNull(page())

        // 2. Topics popover claims live GL only once open, not pulling, and fully settled
        assertFalse(
            topicsPopoverLiveBackdrop(
                barLiveBackdrop = true,
                topicsOpen = false,
                isPullingTopics = true,
                openAnimRunning = false,
                openAnimProgress = 1f,
                reducedMotion = false,
            ),
        )
        assertFalse(
            topicsPopoverLiveBackdrop(
                barLiveBackdrop = true,
                topicsOpen = true,
                isPullingTopics = false,
                openAnimRunning = true,
                openAnimProgress = 1.02f,
                reducedMotion = false,
            ),
        )
        assertFalse(
            topicsPopoverLiveBackdrop(
                barLiveBackdrop = true,
                topicsOpen = true,
                isPullingTopics = false,
                openAnimRunning = false,
                openAnimProgress = 0f,
                reducedMotion = true,
            ),
        )
        assertTrue(
            topicsPopoverLiveBackdrop(
                barLiveBackdrop = true,
                topicsOpen = true,
                isPullingTopics = false,
                openAnimRunning = false,
                openAnimProgress = 1f,
                reducedMotion = false,
            ),
        )
        assertFalse(
            topicsPopoverLiveBackdrop(
                barLiveBackdrop = false,
                topicsOpen = true,
                isPullingTopics = false,
                openAnimRunning = false,
                openAnimProgress = 1f,
                reducedMotion = false,
            ),
        )

        // 3. Planner bar uses lightweight PILL when collapsed, CARD when expanded, and stays frosted
        //    while dragging a pin, fading cardAlpha back to 1f, or animating expand/collapse geometry.
        assertEquals(GlassKind.PILL, plannerBarGlassKind(planOpen = false))
        assertEquals(GlassKind.CARD, plannerBarGlassKind(planOpen = true))
        assertTrue(plannerBarLiveBackdrop(isDraggingPin = false, cardAlpha = 1f))
        assertFalse(plannerBarLiveBackdrop(isDraggingPin = true, cardAlpha = 1f))
        assertFalse(plannerBarLiveBackdrop(isDraggingPin = false, cardAlpha = PIN_DRAG_CARD_ALPHA))
        assertFalse(plannerBarLiveBackdrop(isDraggingPin = false, cardAlpha = 0.92f))
        assertFalse(plannerBarLiveBackdrop(isDraggingPin = false, cardAlpha = 1f, geometrySettled = false))

        // 4. Journey progress pill waits until settled and entry translation reaches rest
        assertFalse(journeyPillLiveBackdrop(settled = false, enterOffset = 0f))
        assertFalse(journeyPillLiveBackdrop(settled = true, enterOffset = -0.05f))
        assertTrue(journeyPillLiveBackdrop(settled = true, enterOffset = 0f))
    }

    @Test
    fun topicsPopoverStaysFrostedWhilePullingAnimatingAndClosingThenClaimsGlOnceSettled() {
        var registry: GlassRegistry? = null
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                                MapBottomBar(model = model, overSheet = false)
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val glass = registry!!
        assertEquals(1, glass.registered.count { it.kind == GlassKind.BAR })
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })

        ui.mainClock.autoAdvance = false
        val mapsNode = ui.onNodeWithContentDescription("Maps")

        // Tap Maps -> popover animates open; must stay frosted mid-spring
        mapsNode.performTouchInput {
            down(center)
            up()
        }
        flushPausedFrame()
        ui.mainClock.advanceTimeBy(32L)
        flushPausedFrame()
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })

        // Once spring settles -> popover registers GL card cleanly
        ui.mainClock.advanceTimeBy(1200L)
        repeat(2) { flushPausedFrame() }
        assertEquals(1, glass.registered.count { it.kind == GlassKind.CARD })

        // Tap Maps to close -> immediately drops GL before closing fade finishes
        mapsNode.performTouchInput {
            down(center)
            up()
        }
        flushPausedFrame()
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })
        ui.mainClock.advanceTimeBy(600L)
        repeat(2) { flushPausedFrame() }
        ui.onNodeWithText("Map layers").assertDoesNotExist()

        // Pulling up on Maps keeps popover frosted during pull and opening spring, then claims GL at rest
        mapsNode.performTouchInput {
            down(center)
            moveTo(center - Offset(0f, 52f))
        }
        flushPausedFrame()
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })

        mapsNode.performTouchInput { up() }
        flushPausedFrame()
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })
        ui.mainClock.advanceTimeBy(1200L)
        repeat(2) { flushPausedFrame() }
        assertEquals(1, glass.registered.count { it.kind == GlassKind.CARD })
    }

    @Test
    fun barRubberBandOffsetKeepsRegisteredGlBoundsAlignedWithSurface() {
        var registry: GlassRegistry? = null
        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                                MapBottomBar(model = model, overSheet = false)
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val glass = registry!!
        val barEntry = glass.registered.single { it.kind == GlassKind.BAR }
        val barNode = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true)
        val restLeft = barNode.fetchSemanticsNode().boundsInRoot.left
        assertEquals(restLeft, barEntry.left, 1f)

        ui.mainClock.autoAdvance = false
        val mapsNode = ui.onNodeWithContentDescription("Maps")
        mapsNode.performTouchInput {
            down(center)
            moveTo(Offset(-180f, center.y))
        }
        repeat(2) { flushPausedFrame() }

        val pulledLeft = barNode.fetchSemanticsNode().boundsInRoot.left
        assertTrue("Expected rubber-band drag to shift bar left ($restLeft -> $pulledLeft)", pulledLeft < restLeft - 3f)
        assertEquals("GL registered left must stay aligned with rubber-band offset", pulledLeft, barEntry.left, 1f)

        mapsNode.performTouchInput { up() }
        ui.mainClock.advanceTimeBy(1700L)
        repeat(2) { flushPausedFrame() }
        val settledLeft = barNode.fetchSemanticsNode().boundsInRoot.left
        assertEquals(restLeft, settledLeft, 1f)
        assertEquals(settledLeft, barEntry.left, 1f)
    }

    @Test
    fun barKeepsItsGlassUnderSettingsAndGivesItUpOnlyOverASheetOfUnknownPlaceOrWhenDisabled() {
        var registry: GlassRegistry? = null
        val peek = SettingsPeekState()
        var overSheet by mutableStateOf(false)
        var settingsOpen by mutableStateOf(false)
        var glassEnabled by mutableStateOf(true)

        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides glassEnabled,
                            LocalReducedMotion provides true,
                        ) {
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                                MapBottomBar(
                                    model = model,
                                    overSheet = overSheet,
                                    settingsOpen = settingsOpen,
                                    peekState = peek,
                                )
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val glass = registry!!
        val bar = glass.registered.single { it.kind == GlassKind.BAR }.id

        // Settings only ever veils the part it reaches: the surface and its glass stay the same all the way.
        for (reveal in listOf(0.05f, 0.14f, 0.7f, 1f, 0.4f)) {
            ui.runOnIdle { peek.preview(reveal, settingsOpen = false) }
            ui.waitForIdle()
            assertEquals("reveal=$reveal", bar, glass.registered.single().id)
        }
        ui.runOnIdle {
            peek.snap(true)
            settingsOpen = true
        }
        ui.waitForIdle()
        assertEquals("Fully open, so that closing starts with glass", bar, glass.registered.single().id)
        ui.runOnIdle {
            peek.snap(false)
            settingsOpen = false
        }
        ui.waitForIdle()
        assertEquals(bar, glass.registered.single().id)

        // A sheet whose place the host does not tell may be anywhere behind the bar.
        ui.runOnIdle { overSheet = true }
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())

        // Half-way to Settings the host takes the sheet back, though it is still there.
        ui.runOnIdle {
            peek.preview(0.6f, settingsOpen = false)
            overSheet = false
        }
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())
        ui.runOnIdle { peek.snap(false) }
        ui.waitForIdle()
        assertEquals(1, glass.registered.count { it.kind == GlassKind.BAR })

        // Disabling Liquid Glass never registers any surface even over open map
        ui.runOnIdle {
            overSheet = false
            glassEnabled = false
        }
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())
    }

    @Test
    fun plannerBarStaysFrostedAfterPinReleaseUntilCardAlphaAnimatesBack() {
        var registry: GlassRegistry? = null
        lateinit var controller: PinDragController

        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            controller = rememberPinDragController()
                            Box(Modifier.fillMaxSize()) {
                                PlannerBar(
                                    model = model,
                                    modifier =
                                        Modifier.align(Alignment.TopCenter)
                                            .padding(start = 12.dp, end = 68.dp, top = 12.dp)
                                            .fillMaxWidth(),
                                    pinDrag = controller,
                                )
                                PinDragOverlay(controller)
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val glass = registry!!
        assertEquals(1, glass.registered.count { it.kind == GlassKind.PILL })
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })

        ui.mainClock.autoAdvance = false
        val pinNode = ui.onNodeWithContentDescription(destPinDesc)

        // Start dragging pin -> card drops live GL immediately and fades to PIN_DRAG_CARD_ALPHA
        pinNode.performTouchInput {
            down(center)
            moveTo(Offset(180f, 320f))
        }
        flushPausedFrame()
        assertTrue(controller.isDragging)
        assertTrue(glass.registered.isEmpty())
        ui.mainClock.advanceTimeBy(180L)
        flushPausedFrame()

        // Release pin -> cardAlpha is still animating back (150ms), so GL must stay off mid-fade
        pinNode.performTouchInput { up() }
        flushPausedFrame()
        assertFalse(controller.isDragging)
        ui.mainClock.advanceTimeBy(32L)
        flushPausedFrame()
        assertTrue("PlannerBar must remain frosted while cardAlpha animates back", glass.registered.isEmpty())

        // Once cardAlpha completes its fade back to 1f -> collapsed capsule re-registers as PILL
        ui.mainClock.advanceTimeBy(200L)
        repeat(2) { flushPausedFrame() }
        assertEquals(1, glass.registered.count { it.kind == GlassKind.PILL })
        assertEquals(0, glass.registered.count { it.kind == GlassKind.CARD })
    }

    @Test
    fun plannerBarSwitchesKindBetweenPillAndCardAndDropsGlDuringExpandCollapse() {
        var registry: GlassRegistry? = null
        var rootView: Any? = null
        var expanded by mutableStateOf(false)

        host.get().setContent {
            GlassHost {
                registry = LocalGlassRegistry.current
                rootView = LocalView.current
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = false) {
                        CompositionLocalProvider(
                            LocalLiquidGlassEnabled provides true,
                            LocalReducedMotion provides false,
                        ) {
                            Box(Modifier.fillMaxSize()) {
                                PlannerBar(
                                    model = model,
                                    planExpanded = expanded,
                                    onPlanExpandedChange = { expanded = it },
                                    modifier =
                                        Modifier.align(Alignment.TopCenter)
                                            .padding(start = 12.dp, end = 68.dp, top = 12.dp)
                                            .fillMaxWidth(),
                                )
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val glass = registry!!
        val mapGlass = MapGlass(glass, rootView!!)
        assertEquals(GlassKind.PILL, glass.registered.single().kind)
        assertEquals(GlassKind.PILL, mapGlass.specs().single().kind)

        ui.mainClock.autoAdvance = false

        // Expanding immediately drops live GL during unsafe animated geometry, then registers CARD.
        ui.onNodeWithContentDescription("Choose where the trip starts").performTouchInput {
            down(center)
            up()
        }
        flushPausedFrame()
        assertTrue("PlannerBar must drop live GL immediately on expand start", glass.registered.isEmpty())
        ui.mainClock.advanceTimeBy(48L)
        flushPausedFrame()
        assertTrue("PlannerBar must stay off live GL while expanding", glass.registered.isEmpty())

        ui.mainClock.advanceTimeBy(400L)
        repeat(2) { flushPausedFrame() }
        assertEquals(GlassKind.CARD, glass.registered.single().kind)
        assertEquals(GlassKind.CARD, mapGlass.specs().single().kind)

        // Collapsing immediately drops live GL while shrinking, then re-registers as PILL.
        ui.onNodeWithText("Close").performTouchInput {
            down(center)
            up()
        }
        flushPausedFrame()
        assertTrue("PlannerBar must drop live GL immediately on collapse start", glass.registered.isEmpty())
        ui.mainClock.advanceTimeBy(48L)
        flushPausedFrame()
        assertTrue("PlannerBar must stay off live GL while collapsing", glass.registered.isEmpty())

        ui.mainClock.advanceTimeBy(400L)
        repeat(2) { flushPausedFrame() }
        assertEquals(GlassKind.PILL, glass.registered.single().kind)
        assertEquals(GlassKind.PILL, mapGlass.specs().single().kind)

        // Mid-flight reversal (expand -> collapse before settling) never leaks live GL until settled.
        expanded = true
        flushPausedFrame()
        ui.mainClock.advanceTimeBy(64L)
        flushPausedFrame()
        assertTrue("PlannerBar must stay frosted mid-expand before reversal", glass.registered.isEmpty())

        expanded = false
        flushPausedFrame()
        ui.mainClock.advanceTimeBy(48L)
        flushPausedFrame()
        assertTrue("PlannerBar must stay frosted while reversing mid-flight", glass.registered.isEmpty())

        ui.mainClock.advanceTimeBy(400L)
        repeat(2) { flushPausedFrame() }
        assertEquals(GlassKind.PILL, glass.registered.single().kind)
    }

    @Test
    fun mapAttributionPlacementAvoidsLayerPopoverAndStatusBarWhilePreservingCredit() {
        assertTrue(
            mapAttributionHeightDp(hiking = true, fontScale = 1f) >
                mapAttributionHeightDp(hiking = false, fontScale = 1f),
        )

        // Open home map: bottom-start when popover closed, top-start while popover visible (never stripped).
        assertEquals(
            MapAttributionPlacement.BottomStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 64.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
        assertEquals(
            MapAttributionPlacement.TopStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 742.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 64.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Portrait sheet at mid keeps credit visible; opening layers relocates credit cleanly above sheet/popover.
        assertEquals(
            MapAttributionPlacement.BottomStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 371.dp,
                topChromeHeight = 160.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
        assertEquals(
            MapAttributionPlacement.TopStart,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = true,
                usableHeight = 742.dp,
                sheetHeight = 371.dp,
                topChromeHeight = 160.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Full-height portrait sheet (only 12dp sliver below status bar) hides attribution instead of colliding with
        // status bar.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 730.dp,
                topChromeHeight = 0.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Full-height FollowRide sheet behind JourneyProgressPill leaves no room and avoids pill collision.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = false,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 668.dp,
                topChromeHeight = 72.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )

        // Opaque full-screen page (Settings) hides attribution; transparent Search dropdown keeps BottomStart.
        assertEquals(
            MapAttributionPlacement.Hidden,
            resolveMapAttributionPlacement(
                opaqueCovered = true,
                topicsOverlayVisible = false,
                usableHeight = 742.dp,
                sheetHeight = 0.dp,
                topChromeHeight = 0.dp,
                hiking = false,
                fontScale = 1f,
            ),
        )
    }

    @Test
    fun santiagoOptInGlassRelocatesAttributionAboveLayersAndScrimsSettingsWithoutBreakingDefault() {
        host.get().getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.setLiquidGlass(true)
        var registry: GlassRegistry? = null
        try {
            host.get().setContent {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme("en", dark = true) {
                        registry = LocalGlassRegistry.current
                        CompositionLocalProvider(LocalReducedMotion provides true) {
                            Santiago(model, dark = true)
                        }
                    }
                }
            }
            ui.waitForIdle()

            // 1. Opening Map layers relocates map credit cleanly above the popover without stripping it.
            ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true).assertDoesNotExist()
            val searchBounds = ui.onNodeWithText("Search places").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            ui.onNodeWithContentDescription("Maps").performClick()
            ui.waitForIdle()

            ui.onNodeWithText("Map layers").assertIsDisplayed()
            val attrBounds =
                ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true)
                    .assertIsDisplayed()
                    .fetchSemanticsNode()
                    .boundsInRoot
            val popoverBounds =
                ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true)
                    .assertIsDisplayed()
                    .fetchSemanticsNode()
                    .boundsInRoot
            ui.onNodeWithText("© swisstopo · © OpenStreetMap").assertIsDisplayed()
            assertTrue(
                "Relocated attribution (${attrBounds.top}) must sit below top search chrome (${searchBounds.bottom})",
                attrBounds.top >= searchBounds.bottom - 1f,
            )
            assertTrue(
                "Relocated attribution (${attrBounds.bottom}) must stay strictly above Map layers popover (${popoverBounds.top})",
                attrBounds.bottom <= popoverBounds.top + 1f,
            )

            // Closing Map layers returns attribution to SantiagoMap's bottom-start slot.
            ui.onNodeWithContentDescription("Maps").performClick()
            ui.waitForIdle()
            ui.onNodeWithTag(RELOCATED_ATTRIBUTION_TAG, useUnmergedTree = true).assertDoesNotExist()

            // 2. Opt-in Liquid Glass over Settings adds the subtle bottom scrim, leaves the bar its glass for the
            //    way back, and keeps the last Settings row scrollable cleanly above the bar.
            ui.onNodeWithContentDescription("Settings").performClick()
            ui.waitForIdle()
            assertEquals(Panel.Settings, model.panel)
            ui.onNodeWithTag(BAR_BOTTOM_SCRIM_TAG, useUnmergedTree = true).assertIsDisplayed()
            ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).assertIsDisplayed()
            assertEquals(
                "Bar over Settings must stay registered, so closing never starts without glass",
                1,
                registry!!.registered.count { it.kind == GlassKind.BAR },
            )

            val list = ui.onNodeWithTag("settings-list")
            list.performScrollToNode(hasText("Liquid Glass"))
            list.performTouchInput { swipeUp() }
            ui.waitForIdle()
            val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val lastRowBounds = ui.onNodeWithText("Liquid Glass").fetchSemanticsNode().boundsInRoot
            assertTrue(
                "Last Settings row (${lastRowBounds.bottom}) must stay scrollable cleanly above bar (${barBounds.top})",
                lastRowBounds.bottom <= barBounds.top - 24f,
            )

            // 3. Disabling Liquid Glass removes the opt-in bottom scrim (default behavior untouched).
            ui.runOnIdle { model.settings.setLiquidGlass(false) }
            ui.waitForIdle()
            ui.onNodeWithTag(BAR_BOTTOM_SCRIM_TAG, useUnmergedTree = true).assertDoesNotExist()
        } finally {
            model.settings.setLiquidGlass(false)
        }
    }
}
