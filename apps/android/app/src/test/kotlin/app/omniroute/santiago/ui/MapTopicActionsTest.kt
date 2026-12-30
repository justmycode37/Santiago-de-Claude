package app.omniroute.santiago.ui

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.requestFocus
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.kante.SharedRules
import kotlin.math.abs
import kotlin.math.roundToInt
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
 * Verifies the Map layers popover header actions ("3D terrain" and "Add-ons"): button chrome, unique non-toggle
 * semantics, >= 48dp hit targets, large text + RTL legibility, scroll clearance, keyboard focus/activation, and
 * hold-to-scrub targeting.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class MapTopicActionsTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private var mounts by mutableIntStateOf(0)

    private object KeyboardMode : InputModeManager {
        override val inputMode
            get() = InputMode.Keyboard

        override fun requestInputMode(inputMode: InputMode) = inputMode == InputMode.Keyboard
    }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences("santiago.shared", 0).edit().clear().commit()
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

    private fun mountBar(
        glass: Boolean,
        dark: Boolean = false,
        reducedMotion: Boolean = true,
        fontScale: Float = 1f,
        direction: LayoutDirection = LayoutDirection.Ltr,
        keyboard: Boolean = false,
    ) {
        ui.mainClock.autoAdvance = true
        model.home()
        model.terrainOpen = false
        mounts++
        host.get().setContent {
            val input = if (keyboard) KeyboardMode else LocalInputModeManager.current
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = dark) {
                    CompositionLocalProvider(
                        LocalLiquidGlassEnabled provides glass,
                        LocalGlassLight provides !dark,
                        LocalReducedMotion provides reducedMotion,
                        LocalDensity provides Density(density = 1f, fontScale = fontScale),
                        LocalLayoutDirection provides direction,
                        LocalInputModeManager provides input,
                    ) {
                        key(mounts) {
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                                MapBottomBar(model = model)
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
    }

    private fun openLayers() {
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertIsDisplayed()
    }

    private fun Bitmap.luma(x: Int, y: Int): Int {
        val px = getPixel(x.coerceIn(0, width - 1), y.coerceIn(0, height - 1))
        return (AndroidColor.red(px) + AndroidColor.green(px) + AndroidColor.blue(px)) / 3
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    @Test
    fun headerActionsAreUniqueNonToggleButtonsWith48dpTargetsAndVisibleButtonChrome() {
        for (glass in listOf(true, false)) {
            for (dark in listOf(false, true)) {
                mountBar(glass = glass, dark = dark)
                openLayers()

                // Unique semantics: "3D terrain" and "Add-ons" exist once each, without duplicate "3D" text node.
                ui.onAllNodesWithContentDescription("3D terrain").assertCountEquals(1)
                ui.onAllNodesWithContentDescription("Add-ons").assertCountEquals(1)
                ui.onAllNodesWithText("3D").assertCountEquals(0)

                val terrain =
                    ui.onNodeWithContentDescription("3D terrain")
                        .assertIsDisplayed()
                        .assert(hasClickAction())
                        .assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Button))
                        .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.ToggleableState))
                        .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.StateDescription))
                val addons =
                    ui.onNodeWithContentDescription("Add-ons")
                        .assertIsDisplayed()
                        .assert(hasClickAction())
                        .assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Button))
                        .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.ToggleableState))
                        .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.StateDescription))

                val popover =
                    ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
                val title = ui.onNodeWithText("Map layers").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
                val terrainBounds = terrain.fetchSemanticsNode().boundsInRoot
                val addonsBounds = addons.fetchSemanticsNode().boundsInRoot
                val firstRow = ui.onNodeWithText("Live vehicles").fetchSemanticsNode().boundsInRoot

                // >= 48dp accessible hit targets, non-overlapping header order, clean separation above list rows.
                assertTrue("glass=$glass dark=$dark terrain width ${terrainBounds.width}", terrainBounds.width >= 47.5f)
                assertTrue(
                    "glass=$glass dark=$dark terrain height ${terrainBounds.height}",
                    terrainBounds.height >= 47.5f,
                )
                assertTrue("glass=$glass dark=$dark addons width ${addonsBounds.width}", addonsBounds.width >= 47.5f)
                assertTrue("glass=$glass dark=$dark addons height ${addonsBounds.height}", addonsBounds.height >= 47.5f)
                assertTrue("title stays clear of terrain", title.right <= terrainBounds.left + 1f)
                assertTrue("terrain stays clear of addons", terrainBounds.right <= addonsBounds.left + 1f)
                assertTrue("addons stays inside popover", addonsBounds.right <= popover.right + 1f)
                assertTrue("header actions stay above rows", terrainBounds.bottom <= firstRow.top + 1f)

                // Both header controls render outlined/translucent button chrome rather than bare text/icon.
                val bmp =
                    ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).captureToImage().asAndroidBitmap()
                for ((name, bounds) in listOf("terrain" to terrainBounds, "addons" to addonsBounds)) {
                    val cx = (bounds.center.x - popover.left).roundToInt()
                    val localTop = (bounds.top - popover.top).roundToInt()
                    val outside = bmp.luma(cx, localTop + 4)
                    val borderPeakDelta = (localTop + 6..localTop + 8).maxOf { y -> abs(bmp.luma(cx, y) - outside) }
                    assertTrue(
                        "glass=$glass dark=$dark $name must show outlined button edge (delta=$borderPeakDelta)",
                        borderPeakDelta >= 15,
                    )
                }

                // Tapping Terrain opens 3D terrain and dismisses popover.
                terrain.performClick()
                ui.waitForIdle()
                assertTrue("glass=$glass dark=$dark terrain opened", model.terrainOpen)
                ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(0)

                // Reopen and verify Add-ons pushes Panel.Addons and dismisses popover.
                ui.runOnIdle { model.terrainOpen = false }
                openLayers()
                ui.onNodeWithContentDescription("Add-ons").performClick()
                ui.waitForIdle()
                assertEquals("glass=$glass dark=$dark addons panel", Panel.Addons, model.panel)
                ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(0)
            }
        }
    }

    @Test
    fun largeTextAndRtlKeepHeaderActionsCompactLegibleAndPreserveScrollClearance() {
        model.settings.addon("events", true)
        model.settings.addon("places", true)
        model.settings.addon("station-3d", true)
        model.settings.toggleOverlays(true)
        model.settings.applyCommunitySettings(host.get())

        for (direction in listOf(LayoutDirection.Ltr, LayoutDirection.Rtl)) {
            mountBar(glass = true, dark = false, fontScale = 2.0f, direction = direction)
            openLayers()

            val popover = ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val title = ui.onNodeWithText("Map layers").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            val terrain =
                ui.onNodeWithContentDescription("3D terrain").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            val addons =
                ui.onNodeWithContentDescription("Add-ons").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            val list = ui.onNodeWithTag(TOPICS_LIST_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val cue =
                ui.onNodeWithTag(TOPICS_SCROLL_CUE_TAG, useUnmergedTree = true)
                    .assertIsDisplayed()
                    .fetchSemanticsNode()
                    .boundsInRoot

            for ((name, b) in listOf("title" to title, "terrain" to terrain, "addons" to addons)) {
                assertTrue(
                    "dir=$direction $name stays within popover ($b in $popover)",
                    b.left >= popover.left - 1f && b.right <= popover.right + 1f,
                )
            }
            assertTrue("dir=$direction terrain >= 48dp", terrain.width >= 47.5f && terrain.height >= 47.5f)
            assertTrue("dir=$direction addons >= 48dp", addons.width >= 47.5f && addons.height >= 47.5f)
            if (direction == LayoutDirection.Ltr) {
                assertTrue(
                    "LTR order: title < terrain < addons",
                    title.right <= terrain.left + 1f && terrain.right <= addons.left + 1f,
                )
            } else {
                assertTrue(
                    "RTL order: addons < terrain < title",
                    addons.right <= terrain.left + 1f && terrain.right <= title.left + 1f,
                )
            }

            // Header never crowds the scrollable list or clips the scroll cue out of the popover.
            assertTrue(
                "list starts below header actions",
                list.top >= terrain.bottom - 1f && list.top >= addons.bottom - 1f,
            )
            assertTrue(
                "scroll cue stays inside popover",
                cue.top >= list.bottom - 1f && cue.bottom <= popover.bottom + 1f,
            )
            ui.onNodeWithText("Health & emergency").performScrollTo().assertIsDisplayed()
        }
    }

    @Test
    fun holdToScrubAndKeyboardActivateTerrainAndAddonsHeaderActions() {
        // 1. Keyboard focus and Enter activation for both header actions.
        mountBar(glass = true, dark = true, keyboard = true)
        openLayers()

        ui.onNodeWithContentDescription("3D terrain").requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { pressKey(Key.Enter) }
        ui.waitForIdle()
        assertTrue("Enter on focused 3D terrain opens terrain", model.terrainOpen)
        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(0)

        ui.runOnIdle { model.terrainOpen = false }
        openLayers()
        ui.onNodeWithContentDescription("Add-ons").requestFocus().assertIsFocused()
        ui.onRoot().performKeyInput { pressKey(Key.Enter) }
        ui.waitForIdle()
        assertEquals("Enter on focused Add-ons opens Add-ons", Panel.Addons, model.panel)
        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(0)

        // 2. Hold-to-scrub gesture from Maps tab aims and triggers both header actions on release.
        for (targetDesc in listOf("3D terrain", "Add-ons")) {
            mountBar(glass = true, dark = false, reducedMotion = false)
            val mapsCenter = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center
            ui.mainClock.autoAdvance = false

            var finger = mapsCenter
            ui.onRoot().performTouchInput { down(finger) }
            frame()
            ui.mainClock.advanceTimeBy(320L)
            repeat(30) { frame() }

            val targetCenter = ui.onNodeWithContentDescription(targetDesc).fetchSemanticsNode().boundsInRoot.center
            val steps = 14
            val start = finger
            for (i in 1..steps) {
                val at = start + (targetCenter - start) * (i / steps.toFloat())
                ui.onRoot().performTouchInput { moveTo(at) }
                finger = at
                frame()
            }
            ui.onRoot().performTouchInput { up() }
            frame()
            ui.mainClock.advanceTimeBy(900L)
            repeat(4) { frame() }

            if (targetDesc == "3D terrain") {
                assertTrue("Hold-to-scrub on 3D terrain must open terrain", model.terrainOpen)
            } else {
                assertEquals("Hold-to-scrub on Add-ons must open Add-ons", Panel.Addons, model.panel)
            }
            ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(0)
        }
    }
}
