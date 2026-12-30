package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.toSize
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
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

/**
 * End-to-end Compose acceptance tests for bottom-bar slide-to-layers gestures, edge reversals from partially revealed
 * Settings, and outside-tap dismissal inside the real [Santiago] app with normal motion and a paused test clock.
 *
 * Run during the shared verification wave with `:app:testDebugUnitTest --tests "*.FluidNavigationTest"`. Add
 * `-PsantiagoScreens` to emit PNGs.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FluidNavigationTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private var finger = Offset.Zero

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun mountSantiago(
        glass: Boolean,
        dark: Boolean = false,
        rtl: Boolean = false,
    ) {
        ui.mainClock.autoAdvance = true
        model.settings.chooseTheme(if (dark) "dark" else "light")
        model.settings.setLiquidGlass(glass)
        assertFalse("Default glass appearance must keep normal motion", model.settings.glassAppearance.calm)
        if (glass) {
            assertFalse(
                "Robolectric test environment must not suppress Liquid Glass via high contrast",
                readSystemHighContrast(host.get()),
            )
            assertTrue(
                "Liquid Glass policy must effectively enable glass",
                LiquidGlassPolicy(highContrastActive = false).effectiveEnabled(model.settings.liquidGlass),
            )
        }

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark) {
                    CompositionLocalProvider(
                        LocalReducedMotion provides false,
                        LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    ) {
                        Santiago(model, dark)
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun settle(ms: Long = 900L) {
        ui.mainClock.advanceTimeBy(ms)
        repeat(3) { frame() }
    }

    private fun tabBounds(label: String): Rect =
        ui.onNodeWithContentDescription(label).fetchSemanticsNode().boundsInRoot

    private fun press(at: Offset) {
        finger = at
        ui.onRoot().performTouchInput { down(at) }
        frame()
    }

    private fun glide(to: Offset, steps: Int, stepDelayMs: Long = 16L) {
        val from = finger
        for (i in 1..steps) {
            val at = from + (to - from) * (i / steps.toFloat())
            ui.onRoot().performTouchInput { moveTo(at, delayMillis = stepDelayMs) }
            finger = at
            frame()
        }
    }

    private fun lift() {
        ui.onRoot().performTouchInput { up() }
        frame()
    }

    private fun tapOutsideLayers() {
        val root = rootViewport(ui)
        val popoverBounds =
            ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val searchBounds = ui.onNodeWithText("Search places").fetchSemanticsNode().boundsInRoot
        val safeY = ((searchBounds.bottom + popoverBounds.top) / 2f).coerceIn(root.top + 8f, popoverBounds.top - 12f)
        val outside = Offset(root.center.x, safeY)
        ui.onRoot().performTouchInput {
            down(outside)
            up()
        }
        // With the clock paused the tap's state write is not published by itself. Deliver it as
        // lift() does, or the whole settle window passes before the panel starts to close.
        frame()
        settle()
    }

    private fun assertCommittedBarTabsUnique(
        mapsSelected: Boolean,
        satelliteSelected: Boolean = false,
        settingsSelected: Boolean = false,
        mapsStateDesc: String? = null,
    ) {
        ui.onAllNodesWithContentDescription("Satellite").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Maps").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Settings").assertCountEquals(1)

        ui.onNodeWithContentDescription("Satellite")
            .assert(hasClickAction())
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.Selected, satelliteSelected))
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "Off"))

        val mapsNode =
            ui.onNodeWithContentDescription("Maps")
                .assert(hasClickAction())
                .assert(SemanticsMatcher.expectValue(SemanticsProperties.Selected, mapsSelected))
        if (mapsStateDesc != null) {
            mapsNode.assert(SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, mapsStateDesc))
        } else {
            mapsNode.assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.StateDescription))
        }

        ui.onNodeWithContentDescription("Settings")
            .assert(hasClickAction())
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.Selected, settingsSelected))
    }

    private fun assertLayersOpenAndDismissesCleanly(screenshotName: String) {
        // Hold past animations to confirm no delayed controls.dismiss or revert.
        settle(900L)
        assertNull("Expected no navigation away from map home", model.panel)
        assertFalse("Satellite must not be persisted by a slide-to-layers gesture", model.satellite)

        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(1)
        ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithText("Live vehicles").assertIsDisplayed().assert(hasClickAction())
        ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).assertCountEquals(0)
        ui.onAllNodesWithContentDescription("Close").assertCountEquals(0)
        assertCommittedBarTabsUnique(mapsSelected = true, mapsStateDesc = "Map layers")

        saveExperienceScreenshot(ui, screenshotName)

        // Additional idle window confirms the popover remains stably open.
        settle(500L)
        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(1)
        assertNull(model.panel)
        assertFalse(model.satellite)

        // Outside tap dismisses cleanly and restores home map controls.
        tapOutsideLayers()
        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(0)
        assertNull(model.panel)
        assertFalse(model.satellite)
        assertCommittedBarTabsUnique(mapsSelected = true, mapsStateDesc = null)
        ui.onNodeWithText("Search places").assertIsDisplayed().assert(hasClickAction())
    }

    @Test
    fun satelliteIconSlideIntoMapsThenUpOpensLayersAndOutsideTapDismisses() {
        mountSantiago(glass = true)

        assertNull(model.panel)
        assertFalse(model.satellite)
        assertCommittedBarTabsUnique(mapsSelected = true)

        val satTab = tabBounds("Satellite")
        val satIconCenter =
            ui.onNodeWithTag(BAR_SATELLITE_ICON_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center
        assertTrue(
            "Satellite icon center ($satIconCenter) must lie inside Satellite tab ($satTab)",
            satTab.contains(satIconCenter),
        )
        val mapsCenter = tabBounds("Maps").center

        press(satIconCenter)
        glide(mapsCenter, steps = 10)
        glide(mapsCenter + Offset(0f, -76f), steps = 12)
        lift()

        assertNull("Lifting after slide-to-layers must not navigate", model.panel)
        assertFalse("Lifting after slide-to-layers must not flip satellite state", model.satellite)
        ui.onAllNodesWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertCountEquals(1)

        assertLayersOpenAndDismissesCleanly("fluid_nav_sat_to_layers_glass_on")
    }

    @Test
    fun partiallyRevealedSettingsReversedThroughMapsAndLiftedToLayersStaysOpen() {
        mountSantiago(glass = true)

        val root = rootViewport(ui)
        val initialSettingsCenter = tabBounds("Settings").center
        ui.onRoot().performTouchInput {
            down(initialSettingsCenter)
            up()
        }
        // Advance only until Settings is committed and partially revealed mid-slide.
        var peekLeft = Float.NaN
        for (i in 0 until 12) {
            frame()
            val nodes = ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNodes()
            if (nodes.isNotEmpty()) {
                val left = nodes.single().boundsInRoot.left
                if (left in 16f..(root.width - 16f)) {
                    peekLeft = left
                    break
                }
            }
        }
        assertEquals(Panel.Settings, model.panel)
        assertTrue(
            "Expected Settings partially revealed in LTR, got left=$peekLeft",
            peekLeft in 16f..(root.width - 16f),
        )
        ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).assertCountEquals(1)
        val committedPeek = ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNode()
        assertFalse(
            "Committed Settings must stay exposed to accessibility",
            SemanticsProperties.HideFromAccessibility in committedPeek.config,
        )
        ui.onAllNodesWithContentDescription("Close").assertCountEquals(1)
        ui.onNodeWithContentDescription("Close").assert(hasClickAction())

        // Slide back from Settings through Maps, confirm Settings moved outward, then lift into layers.
        val settingsCenter = tabBounds("Settings").center
        val mapsCenter = tabBounds("Maps").center
        press(settingsCenter)
        glide(mapsCenter, steps = 12)
        val afterSlide = ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNodes()
        if (afterSlide.isNotEmpty()) {
            assertTrue(
                "Sliding back through Maps must move Settings off-screen ($peekLeft -> ${afterSlide.single().boundsInRoot.left})",
                afterSlide.single().boundsInRoot.left > peekLeft + 24f,
            )
        }
        glide(mapsCenter + Offset(0f, -76f), steps = 12)
        lift()

        assertLayersOpenAndDismissesCleanly("fluid_nav_settings_reversal_to_layers")
    }

    @Test
    fun satelliteIconSlideToLayersWorksWithGlassOff() {
        mountSantiago(glass = false)

        val satIconCenter =
            ui.onNodeWithTag(BAR_SATELLITE_ICON_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center
        val mapsCenter = tabBounds("Maps").center

        press(satIconCenter)
        glide(mapsCenter, steps = 10)
        glide(mapsCenter + Offset(0f, -76f), steps = 12)
        lift()

        assertLayersOpenAndDismissesCleanly("fluid_nav_sat_to_layers_glass_off")
    }

    @Test
    fun rtlEdgeReversalFromPartiallyRevealedSettingsOpensLayersAndHidesSettingsSemantics() {
        mountSantiago(glass = true, rtl = true)

        val satCenter = tabBounds("Satellite").center
        val mapsCenter = tabBounds("Maps").center
        val settingsCenter = tabBounds("Settings").center
        assertTrue(
            "RTL bar must mirror: Settings(${settingsCenter.x}) < Maps(${mapsCenter.x}) < Satellite(${satCenter.x})",
            settingsCenter.x < mapsCenter.x && mapsCenter.x < satCenter.x,
        )

        // Start from Maps and partially reveal uncommitted Settings from the left edge.
        val towardSettings = mapsCenter + (settingsCenter - mapsCenter) * 0.45f
        press(mapsCenter)
        glide(towardSettings, steps = 8)

        assertNull("Partial peek must not commit Settings", model.panel)
        ui.onAllNodesWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).assertCountEquals(1)
        val peekNode = ui.onNodeWithTag(SETTINGS_PEEK_TAG, useUnmergedTree = true).fetchSemanticsNode()
        // boundsInRoot is clipped to the root, so it can never show how far the page is still out.
        val peekBounds = Rect(peekNode.positionInRoot, peekNode.size.toSize())
        assertTrue(
            "RTL peek must slide in from the left edge: $peekBounds",
            peekBounds.left < -16f && peekBounds.right > 16f,
        )
        assertTrue(
            "Uncommitted Settings peek must stay hidden from accessibility",
            SemanticsProperties.HideFromAccessibility in peekNode.config,
        )
        ui.onAllNodesWithContentDescription("Close").assertCountEquals(0)

        // Reverse back through Maps and lift to layers without releasing in between.
        glide(mapsCenter, steps = 8)
        glide(mapsCenter + Offset(0f, -76f), steps = 12)
        lift()

        assertLayersOpenAndDismissesCleanly("fluid_nav_rtl_reversal_to_layers")
    }
}
