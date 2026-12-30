package app.omniroute.santiago.ui

import android.content.Context
import android.os.Build
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.LayoutDirection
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
 * Android 8.0 (API 26) Robolectric compatibility test exercising the real [Santiago] Search/Planner transition
 * (`SearchShell` `rememberGraphicsLayer` record/replay/forget) with opt-in Liquid Glass and motion enabled.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [26], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchGlassApi26Test {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.chooseTheme("light")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.setLiquidGlass(true)
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::host.isInitialized) {
            runCatching {
                SystemSettings.Secure.putInt(host.get().contentResolver, "high_text_contrast_enabled", 0)
            }
        }
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun mountSantiago(rtl: Boolean = false) {
        assertEquals(Build.VERSION_CODES.O, Build.VERSION.SDK_INT)
        assertFalse("Default glass appearance must keep motion enabled", model.settings.glassAppearance.calm)
        assertFalse("High contrast must be off so Liquid Glass stays active", readSystemHighContrast(host.get()))
        assertTrue(
            "Liquid Glass policy must effectively enable glass",
            LiquidGlassPolicy(highContrastActive = false).effectiveEnabled(model.settings.liquidGlass),
        )
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) {
                    CompositionLocalProvider(
                        LocalReducedMotion provides false,
                        LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    ) {
                        Santiago(model, dark = false)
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
        frame()
        ui.mainClock.advanceTimeBy(ms)
        repeat(3) { frame() }
    }

    private val plannerTriggerMatcher
        get() = hasText("Search places") and hasClickAction()

    private fun assertHomeRest() {
        assertNull(model.panel)
        ui.onAllNodes(hasSetTextAction()).assertCountEquals(0)
        ui.onAllNodes(plannerTriggerMatcher).assertCountEquals(1)
        ui.onNode(plannerTriggerMatcher).assertIsDisplayed()
        ui.onAllNodesWithContentDescription("Show my location").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Settings").assertCountEquals(1)
    }

    private fun assertSingleActiveSearch(expectedText: String) {
        assertTrue("Expected Search panel active", model.panel is Panel.Search)
        assertEquals(expectedText, model.query)
        ui.onAllNodes(hasSetTextAction()).assertCountEquals(1)
        ui.onNode(hasSetTextAction()).assert(hasText(expectedText))
        ui.onAllNodes(plannerTriggerMatcher).assertCountEquals(0)
        ui.onAllNodesWithContentDescription("Show my location").assertCountEquals(0)
        ui.onAllNodesWithContentDescription("Settings").assertCountEquals(0)
    }

    private fun assertRtlBarMirrored() {
        val settingsX = ui.onNodeWithContentDescription("Settings").fetchSemanticsNode().boundsInRoot.center.x
        val mapsX = ui.onNodeWithContentDescription("Maps").fetchSemanticsNode().boundsInRoot.center.x
        val satelliteX = ui.onNodeWithContentDescription("Satellite").fetchSemanticsNode().boundsInRoot.center.x
        assertTrue(
            "RTL bar tabs must stay mirrored: Settings($settingsX) < Maps($mapsX) < Satellite($satelliteX)",
            settingsX < mapsX && mapsX < satelliteX,
        )
    }

    @Test
    fun openTypeCloseMidTransitionAndReopenRestoresInteractiveSearchAndHome() {
        mountSantiago()
        assertHomeRest()

        // Open Search and type mid-transition while the shared plate is in flight.
        ui.onNode(plannerTriggerMatcher).performClick()
        repeat(7) { frame() }
        ui.onAllNodes(hasSetTextAction()).assertCountEquals(1)
        ui.onNode(hasSetTextAction()).performTextInput("Ber")
        repeat(2) { frame() }
        assertSingleActiveSearch("Ber")

        // Leave mid-transition so the outgoing ghost replays the recorded layers without semantics.
        ui.onNodeWithContentDescription("Back").performClick()
        repeat(4) { frame() }
        assertNull(model.panel)
        ui.onAllNodes(hasSetTextAction()).assertCountEquals(0)
        ui.onAllNodes(plannerTriggerMatcher).assertCountEquals(1)

        // Reopen while still closing, settle open, and confirm the fresh field accepts input.
        ui.onNode(plannerTriggerMatcher).performClick()
        repeat(2) { frame() }
        settle()
        ui.onNode(hasSetTextAction()).assertIsDisplayed().performTextInput("Z")
        repeat(2) { frame() }
        assertSingleActiveSearch("Z")

        // Close and settle fully to rest (exercises layer release/forget on API 26).
        ui.onNodeWithContentDescription("Back").performClick()
        settle()
        assertHomeRest()
    }

    @Test
    @Config(sdk = [26], qualifiers = "w360dp-h780dp-mdpi")
    fun rtlCompactOpenTypeLeaveMidTransitionAndReturnToRest() {
        mountSantiago(rtl = true)
        assertHomeRest()
        assertRtlBarMirrored()

        ui.onNode(plannerTriggerMatcher).performClick()
        repeat(6) { frame() }
        ui.onAllNodes(hasSetTextAction()).assertCountEquals(1)
        ui.onNode(hasSetTextAction()).performTextInput("Ber")
        repeat(2) { frame() }
        assertSingleActiveSearch("Ber")

        ui.onNodeWithContentDescription("Back").performClick()
        repeat(3) { frame() }
        assertNull(model.panel)
        ui.onAllNodes(hasSetTextAction()).assertCountEquals(0)
        ui.onAllNodes(plannerTriggerMatcher).assertCountEquals(1)

        settle()
        assertHomeRest()
        assertRtlBarMirrored()
    }
}
