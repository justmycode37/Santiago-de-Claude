package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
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
class PinDragTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val destPinDesc = "Destination pin: drag it onto the map, or tap it and then tap the map"
    private val startPinDesc = "Start pin: drag it onto the map, or tap it and then tap the map"

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        model = Planner(host.get().application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun purePinDragGeometryMatchesWebRules() {
        val viewport = Rect(0f, 0f, 400f, 800f)
        val card = Rect(12f, 12f, 330f, 58f)
        val sheet = Rect(0f, 620f, 400f, 800f)
        val lift = pinDragLiftPx(PointerType.Touch, density = 1f)
        assertEquals(52f, lift, 0.001f)
        assertEquals(0f, pinDragLiftPx(PointerType.Mouse, density = 2f), 0.001f)
        assertEquals(104f, pinDragLiftPx(PointerType.Touch, density = 2f), 0.001f)

        // Touch slop uses Euclidean distance >= 8dp
        assertFalse(exceedsPinDragSlop(Offset(10f, 10f), Offset(15f, 15f), 8f)) // ~7.07
        assertTrue(exceedsPinDragSlop(Offset(10f, 10f), Offset(18f, 10f), 8f)) // 8.0
        assertTrue(exceedsPinDragSlop(Offset(10f, 10f), Offset(16f, 16f), 8f)) // ~8.49

        // Valid drop applies vertical tip offset
        val drop =
            computePinDropPoint(
                pointerInRoot = Offset(200f, 300f),
                liftPx = lift,
                viewportBounds = viewport,
                cardBounds = card,
                sheetBounds = sheet,
                cardMarginPx = 6f,
            )
        assertEquals(Offset(200f, 248f), drop)

        // Over card (including 6dp margin) or above card returns null
        assertNull(
            computePinDropPoint(Offset(100f, 116f), lift, viewport, card, null, 6f),
        ) // tipY = 64 == card.bottom + 6
        assertNotNull(computePinDropPoint(Offset(100f, 117f), lift, viewport, card, null, 6f)) // tipY = 65 > 64
        assertNull(
            computePinDropPoint(Offset(336f, 90f), lift, viewport, card, null, 6f),
        ) // x == card.right + 6, tipY = 38 <= 64
        assertNotNull(computePinDropPoint(Offset(337f, 90f), lift, viewport, card, null, 6f)) // x > card.right + 6

        // Over/below sheet returns null; above sheet top is valid
        assertNull(computePinDropPoint(Offset(200f, 672f), lift, viewport, card, sheet, 6f)) // tipY = 620 == sheet.top
        assertNotNull(computePinDropPoint(Offset(200f, 671f), lift, viewport, card, sheet, 6f)) // tipY = 619 < 620

        // Outside viewport returns null
        assertNull(computePinDropPoint(Offset(200f, 40f), lift, viewport, card, null, 6f)) // tipY = -12 < 0
        assertNull(computePinDropPoint(Offset(-1f, 300f), lift, viewport, card, null, 6f))
        assertNull(computePinDropPoint(Offset(401f, 300f), lift, viewport, card, null, 6f))

        // Edge pan: center is zero; invalid drop is zero
        assertEquals(Offset.Zero, computePinEdgePan(Offset(200f, 400f), lift, viewport, card, sheet, 6f, 56f, 9f))
        assertEquals(Offset.Zero, computePinEdgePan(Offset(100f, 100f), lift, viewport, card, sheet, 6f, 56f, 9f))

        // Right & left edge pan linearly up to 9px per 60Hz frame
        val rightHalf = computePinEdgePan(Offset(372f, 400f), lift, viewport, card, null, 6f, 56f, 9f)
        assertEquals(4.5f, rightHalf.x, 0.01f)
        assertEquals(0f, rightHalf.y, 0.01f)

        val leftFull = computePinEdgePan(Offset(0f, 400f), lift, viewport, card, null, 6f, 56f, 9f)
        assertEquals(-9f, leftFull.x, 0.01f)
        assertEquals(0f, leftFull.y, 0.01f)

        // Bottom edge uses raw finger Y against sheet top; top edge uses lifted tip Y
        val nearSheet = computePinEdgePan(Offset(200f, 592f), lift, viewport, card, sheet, 6f, 56f, 9f)
        assertEquals(0f, nearSheet.x, 0.01f)
        assertEquals(4.5f, nearSheet.y, 0.01f)

        val nearTopRightOfCard = computePinEdgePan(Offset(360f, 80f), lift, viewport, card, null, 6f, 56f, 9f)
        // tipY = 28 -> (56 - 28) / 56 * 9 = -4.5f
        assertEquals(-4.5f, nearTopRightOfCard.y, 0.01f)

        // Landscape map offset translates root drop point to map-local coordinates
        val landscapeMap = Rect(300f, 0f, 900f, 500f)
        assertEquals(Offset(120f, 240f), toMapLocalOffset(Offset(420f, 240f), landscapeMap))
    }

    @Test
    fun controllerCancellationAndReactiveBoundsWork() {
        val drops = mutableListOf<Pair<Boolean, Offset>>()
        val ends = mutableListOf<Pair<Boolean, Boolean>>()
        val pans = mutableListOf<Offset>()
        val controller =
            PinDragController(
                onEdgePan = { pans += it },
                onDrop = { start, offset -> drops += start to offset },
                onDragEnd = { start, dropped -> ends += start to dropped },
            )
        controller.updateDensity(1f)
        controller.updateMapBounds(Rect(50f, 0f, 450f, 800f))
        controller.updateCardBounds(Rect(62f, 12f, 380f, 58f))
        controller.updateSheetBounds(Rect(50f, 400f, 450f, 800f))

        // Drag over sheet -> cannot drop; collapsing sheet makes same tip valid
        val s1 = controller.begin(start = false, pointerInRoot = Offset(250f, 500f), liftPx = 52f)
        assertFalse(controller.active!!.canDrop) // tipY = 448 >= 400
        controller.updateSheetBounds(Rect(50f, 700f, 450f, 800f))
        assertTrue(controller.active!!.canDrop) // tipY = 448 < 700

        // Cancel clears state and ignores later move/finish
        controller.cancel()
        assertFalse(controller.isDragging)
        assertTrue(drops.isEmpty())
        assertEquals(listOf(false to false), ends)
        controller.move(s1, Offset(250f, 300f))
        assertFalse(controller.finish(s1, cancelled = false))
        assertTrue(drops.isEmpty())

        // Valid drop translates into map-local coordinates (subtracts mapBounds.left = 50)
        val s2 = controller.begin(start = true, pointerInRoot = Offset(422f, 300f), liftPx = 52f)
        controller.stepEdgePan(frameScale = 0.5f)
        assertEquals(1, pans.size)
        assertEquals(2.25f, pans.single().x, 0.01f)
        assertTrue(controller.finish(s2, cancelled = false))
        assertEquals(listOf(true to Offset(372f, 248f)), drops)
        assertEquals(true to true, ends.last())
    }

    @Test
    fun draggingDestinationPinShowsGhostAndDropsAtLiftedTip() {
        val drops = mutableListOf<Pair<Boolean, Offset>>()
        val starts = mutableListOf<Boolean>()
        lateinit var controller: PinDragController

        host.get().setContent {
            SantiagoTheme("en", false) {
                controller =
                    rememberPinDragController(
                        onDragStart = { starts += it },
                        onDrop = { start, offset -> drops += start to offset },
                    )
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
        ui.waitForIdle()

        val pinNode = ui.onNodeWithContentDescription(destPinDesc)
        val tokenOrigin = pinNode.fetchSemanticsNode().positionInRoot
        val targetLocal = Offset(180f, 320f)
        val expectedTip = Offset(tokenOrigin.x + targetLocal.x, tokenOrigin.y + targetLocal.y - PIN_DRAG_TOUCH_LIFT_DP)

        pinNode.performTouchInput {
            down(center)
            // Stay under 8dp slop first -> no ghost yet
            moveTo(center + Offset(3f, 3f))
        }
        ui.waitForIdle()
        ui.onNodeWithTag("pin-drag-ghost").assertDoesNotExist()
        assertFalse(controller.isDragging)

        pinNode.performTouchInput {
            moveTo(targetLocal)
        }
        ui.waitForIdle()
        assertTrue(controller.isDragging)
        assertEquals(listOf(false), starts)
        ui.onNodeWithTag("pin-drag-ghost").assertIsDisplayed()
        ui.onNodeWithTag("pin-drag-shadow").assertIsDisplayed()
        ui.onNodeWithText("Go here").assertIsDisplayed()

        pinNode.performTouchInput { up() }
        ui.waitForIdle()

        assertFalse(controller.isDragging)
        ui.onNodeWithTag("pin-drag-ghost").assertDoesNotExist()
        assertNull(model.pinTarget) // drag must not arm pin
        assertEquals(1, drops.size)
        assertFalse(drops.single().first)
        assertEquals(expectedTip.x, drops.single().second.x, 1.5f)
        assertEquals(expectedTip.y, drops.single().second.y, 1.5f)
    }

    @Test
    fun draggingOverCardOrSheetHidesLabelAndCancelsDrop() {
        val drops = mutableListOf<Pair<Boolean, Offset>>()
        lateinit var controller: PinDragController

        host.get().setContent {
            SantiagoTheme("en", false) {
                controller =
                    rememberPinDragController(
                        onDrop = { start, offset -> drops += start to offset },
                    )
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
        ui.waitForIdle()
        ui.runOnIdle { controller.updateSheetBounds(Rect(0f, 550f, 412f, 892f)) }

        val pinNode = ui.onNodeWithContentDescription(destPinDesc)

        // Move past slop onto map, then back onto card -> off-zone hides label & shadow
        pinNode.performTouchInput {
            down(center)
            moveTo(Offset(150f, 300f))
        }
        ui.waitForIdle()
        ui.onNodeWithText("Go here").assertIsDisplayed()

        pinNode.performTouchInput { moveTo(Offset(60f, 40f)) }
        ui.waitForIdle()
        ui.onNodeWithTag("pin-drag-pin").assertIsDisplayed()
        ui.onNodeWithText("Go here").assertDoesNotExist()
        ui.onNodeWithTag("pin-drag-shadow").assertDoesNotExist()

        pinNode.performTouchInput { up() }
        ui.waitForIdle()
        assertTrue(drops.isEmpty())

        // Drag onto sheet -> off-zone hides label & releasing does not drop
        pinNode.performTouchInput {
            down(center)
            moveTo(Offset(150f, 700f))
        }
        ui.waitForIdle()
        ui.onNodeWithTag("pin-drag-pin").assertIsDisplayed()
        ui.onNodeWithText("Go here").assertDoesNotExist()
        pinNode.performTouchInput { up() }
        ui.waitForIdle()
        assertTrue(drops.isEmpty())
    }

    @Test
    fun cancellingDragAndStartPinJourneyCollapseWork() {
        val drops = mutableListOf<Pair<Boolean, Offset>>()
        val ends = mutableListOf<Pair<Boolean, Boolean>>()
        lateinit var controller: PinDragController

        model.push(Panel.Results)
        model.sheetFraction = 0.5f

        host.get().setContent {
            SantiagoTheme("en", false) {
                controller =
                    rememberPinDragController(
                        onDrop = { start, offset -> drops += start to offset },
                        onDragEnd = { start, dropped -> ends += start to dropped },
                    )
                Box(Modifier.fillMaxSize()) {
                    PlannerBar(
                        model = model,
                        modifier =
                            Modifier.align(Alignment.TopCenter)
                                .padding(start = 12.dp, end = 68.dp, top = 12.dp)
                                .fillMaxWidth(),
                        planExpanded = true,
                        pinDrag = controller,
                    )
                    PinDragOverlay(controller)
                }
            }
        }
        ui.waitForIdle()

        val startPin = ui.onNodeWithContentDescription(startPinDesc)
        startPin.performTouchInput {
            down(center)
            moveTo(Offset(160f, 320f))
        }
        ui.waitForIdle()

        // Dragging start pin shows "Start here" and collapses open journey sheet
        ui.onNodeWithText("Start here").assertIsDisplayed()
        assertTrue(model.sheetFraction <= 0.18f)

        // System touch cancel aborts drag cleanly without dropping
        startPin.performTouchInput { cancel() }
        ui.waitForIdle()
        assertFalse(controller.isDragging)
        ui.onNodeWithTag("pin-drag-ghost").assertDoesNotExist()
        assertTrue(drops.isEmpty())
        assertEquals(listOf(true to false), ends)
    }

    @Test
    fun talkBackTapStillArmsAndDisarmsPinsAndReducedMotionWorks() {
        val drops = mutableListOf<Pair<Boolean, Offset>>()
        val pans = mutableListOf<Offset>()
        lateinit var controller: PinDragController

        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalReducedMotion provides true) {
                    controller =
                        rememberPinDragController(
                            onEdgePan = { pans += it },
                            onDrop = { start, offset -> drops += start to offset },
                        )
                    Box(Modifier.fillMaxSize()) {
                        PlannerBar(
                            model = model,
                            modifier =
                                Modifier.align(Alignment.TopCenter)
                                    .padding(start = 12.dp, end = 68.dp, top = 12.dp)
                                    .fillMaxWidth(),
                            planExpanded = true,
                            pinDrag = controller,
                        )
                        PinDragOverlay(controller)
                    }
                }
            }
        }
        ui.waitForIdle()

        // TalkBack / accessibility OnClick semantics action still arms and disarms both pins
        ui.onNodeWithContentDescription(destPinDesc).performSemanticsAction(SemanticsActions.OnClick)
        ui.runOnIdle { assertEquals(false, model.pinTarget) }
        ui.onNodeWithContentDescription(destPinDesc).performSemanticsAction(SemanticsActions.OnClick)
        ui.runOnIdle { assertNull(model.pinTarget) }

        ui.onNodeWithContentDescription(startPinDesc).performSemanticsAction(SemanticsActions.OnClick)
        ui.runOnIdle { assertEquals(true, model.pinTarget) }

        // Dragging under reduced motion disarms pin, pans near right edge, and drops cleanly
        val destPin = ui.onNodeWithContentDescription(destPinDesc)
        ui.mainClock.autoAdvance = false
        try {
            destPin.performTouchInput {
                down(center)
                moveTo(Offset(380f, 340f))
            }
            // Flush the gesture's state writes before stepping the paused Robolectric clock.
            androidx.compose.runtime.snapshots.Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeBy(120L)
            assertNull(model.pinTarget)
            assertTrue(controller.needsEdgePan)
            ui.onNodeWithText("Go here").assertIsDisplayed()
            assertTrue("Expected edge pan near right screen edge", pans.any { it.x > 0f })

            destPin.performTouchInput { up() }
        } finally {
            ui.mainClock.autoAdvance = true
        }
        ui.waitForIdle()
        assertEquals(1, drops.size)
        assertFalse(drops.single().first)
    }
}
