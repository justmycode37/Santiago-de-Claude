package app.omniroute.santiago.ui

import android.content.Context
import android.content.res.Configuration
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.max
import kotlin.math.min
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
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class SettingsThemeTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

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
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
        }
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun contrastRatio(foreground: Color, background: Color): Double {
        val l1 = max(foreground.luminance(), background.luminance()) + 0.05
        val l2 = min(foreground.luminance(), background.luminance()) + 0.05
        return l1 / l2
    }

    private fun place(index: Int): Place =
        Place.newBuilder()
            .setName("Station $index")
            .setId("st:theme:$index")
            .setPos(coord(46.94 + index * 0.001, 7.43 + index * 0.001))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    private fun assertWholeText(text: String) {
        val results = mutableListOf<TextLayoutResult>()
        val node = ui.onNodeWithText(text, useUnmergedTree = true).assertIsDisplayed()
        node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
        val layout = results.single()
        assertFalse(text, layout.didOverflowHeight)
        assertEquals(text, text.length, layout.getLineEnd(layout.lineCount - 1, visibleEnd = true))
        repeat(layout.lineCount) { line -> assertFalse(text, layout.isLineEllipsized(line)) }
    }

    @Test
    fun alternativeBarDetailAndResetPlacementAndTonalContrastMatchRedesignContract() {
        assertTrue(SETTINGS_ALTERNATIVE_BAR_DETAIL.contains("slide to Maps"))
        assertTrue(SETTINGS_ALTERNATIVE_BAR_DETAIL.contains("swipe up"))
        assertFalse(SETTINGS_ALTERNATIVE_BAR_DETAIL.contains("hold and slide up"))

        val keys = settingsListItemKeys()
        assertEquals("top-nav", keys.first())
        assertEquals("reset-group", keys.last())
        assertTrue(keys.indexOf("reset-group") > keys.indexOf("about-group"))
        assertFalse(settingsListItemKeys(listOf(SettingsSectionTarget("about-head", "About"))).contains("reset-group"))

        for (palette in listOf(LightSantiagoColors, DarkSantiagoColors)) {
            val choiceFill = palette.settingsFill.compositeOver(palette.settingsCard)
            assertTrue(contrastRatio(segmentInactiveInk(palette), choiceFill) >= 4.5)
            // The shared secondary ink falls short on the light fill, hence the separate one.
            if (!palette.isDark) assertTrue(contrastRatio(palette.barSecondary, choiceFill) < 4.5)

            val accents =
                listOf(palette.navy, palette.rose, palette.tang, palette.sun, palette.you, palette.barSecondary)
            for (accent in accents) {
                val tone = settingsGlyphColorFor(accent, palette)
                val effectiveBg = tone.bg.compositeOver(palette.settingsCard)
                val ratio = contrastRatio(tone.fg, effectiveBg)
                assertTrue("Expected AA contrast >= 4.5 for $accent (dark=${palette.isDark}), got $ratio", ratio >= 4.5)
            }
            for (ink in listOf(palette.barText, palette.barSecondary, palette.accentInk)) {
                val ratio = contrastRatio(ink, palette.settingsCard)
                assertTrue("Card text $ink (dark=${palette.isDark}), got $ratio", ratio >= 4.5)
            }
        }
    }

    @Test
    fun themeThenLanguageLeadSettings() {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    SettingsScreen(model = model)
                }
            }
        }
        ui.waitForIdle()

        val language = ui.onNodeWithText("Language").assertIsDisplayed()
        val addons = ui.onNodeWithText("Add-ons").assertIsDisplayed()
        ui.onNodeWithText("Personal preferences").assertIsDisplayed()

        val languageBounds = language.fetchSemanticsNode().boundsInRoot
        val addonsBounds = addons.fetchSemanticsNode().boundsInRoot
        val themeBounds = ui.onNodeWithText("App theme").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Expected App theme above Language", themeBounds.bottom <= languageBounds.top)
        assertTrue("Expected Language above Add-ons", languageBounds.bottom <= addonsBounds.top)

        for ((label, stored) in listOf("Light" to "light", "Dark" to "dark", "System" to "system")) {
            ui.onAllNodesWithText(label).assertCountEquals(1)
            val choice = ui.onNodeWithText(label).assertIsDisplayed()
            val node = choice.fetchSemanticsNode()
            assertEquals(Role.RadioButton, node.config.getOrNull(SemanticsProperties.Role))
            assertTrue("$label height ${node.boundsInRoot.height}", node.boundsInRoot.height >= 48f)
            assertTrue("$label must sit above Language", node.boundsInRoot.bottom <= languageBounds.top)
            choice.performClick()
            ui.waitForIdle()
            assertEquals(stored, model.settings.theme)
            choice.assertIsSelected()
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
    fun compactThemeShowsWholeTranslations() {
        var language by mutableStateOf("de")
        var textScale by mutableStateOf(1f)
        host.get().setContent {
            SantiagoTheme(language, false) {
                val scaled = Configuration(LocalConfiguration.current).apply { fontScale = textScale }
                CompositionLocalProvider(
                    LocalDensity provides Density(1f, fontScale = textScale),
                    LocalConfiguration provides scaled,
                ) {
                    Group { AppThemeControl(selected = "system", onSelect = {}) }
                }
            }
        }
        // These words ship in the app and are there as soon as the language is set, before any dictionary file loads.
        val translations =
            mapOf(
                "de" to listOf("App-Design", "System", "Hell", "Dunkel"),
                "fr" to listOf("Thème de l’app", "Système", "Clair", "Sombre"),
                "it" to listOf("Tema dell’app", "Sistema", "Chiaro", "Scuro"),
            )
        for ((next, words) in translations) {
            ui.runOnIdle { language = next }
            ui.waitForIdle()
            assertEquals(next, AppLocalization.engine(host.get()).state.value.language)
            for (scale in listOf(1f, 1.2f, 1.6f)) {
                ui.runOnIdle { textScale = scale }
                ui.waitForIdle()
                words.forEach { assertWholeText(it) }
            }
        }
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
    fun themeChoicesStayEqualThirdsWhileLabelsFitAndStackWhenTheyCannot() {
        var textScale by mutableStateOf(1.4f)
        var direction by mutableStateOf(LayoutDirection.Ltr)
        host.get().setContent {
            SantiagoTheme("de", false) {
                val scaled = Configuration(LocalConfiguration.current).apply { fontScale = textScale }
                CompositionLocalProvider(
                    LocalDensity provides Density(1f, fontScale = textScale),
                    LocalConfiguration provides scaled,
                    LocalLayoutDirection provides direction,
                ) {
                    Group { AppThemeControl(selected = "light", onSelect = {}) }
                }
            }
        }
        ui.waitForIdle()
        assertEquals("de", AppLocalization.engine(host.get()).state.value.language)
        val labels = listOf("System", "Hell", "Dunkel")
        fun choices() = labels.map { ui.onNodeWithText(it).fetchSemanticsNode().boundsInRoot }

        for (next in listOf(LayoutDirection.Ltr, LayoutDirection.Rtl)) {
            ui.runOnIdle { direction = next }
            ui.waitForIdle()
            val bounds = choices()
            val (system, light, dark) = bounds
            for ((index, choice) in bounds.withIndex()) {
                assertEquals("$next equal widths", system.width, choice.width, 1f)
                assertEquals("$next one row", system.top, choice.top, 0.5f)
                assertTrue(choice.height >= 48f)
                val text = ui.onNodeWithText(labels[index], useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
                assertEquals("$next centered ${labels[index]}", choice.center.x, text.center.x, 1.5f)
                assertWholeText(labels[index])
            }
            // Both ends sit equally far in from the card, so no gap trails the last choice.
            assertEquals(minOf(system.left, dark.left), 360f - maxOf(system.right, dark.right), 1f)
            if (next == LayoutDirection.Ltr) {
                assertTrue(system.left < light.left && light.left < dark.left)
            } else {
                assertTrue(system.left > light.left && light.left > dark.left)
            }
        }

        ui.runOnIdle { textScale = 2.4f }
        ui.waitForIdle()
        val (system, light, dark) = choices()
        for (choice in listOf(system, light, dark)) {
            assertEquals(system.left, choice.left, 0.5f)
            assertEquals(system.width, choice.width, 0.5f)
            assertTrue("Stacked choices fill the control, got ${choice.width}", choice.width >= 280f)
            assertTrue(choice.height >= 48f)
        }
        assertTrue(system.bottom <= light.top && light.bottom <= dark.top)
        labels.forEach { assertWholeText(it) }
    }

    @Test
    fun darkModeBottomBarClearanceKeepsResetAccessible() {
        repeat(15) { i ->
            model.library.savePlace(place(i), "fav", "Starred $i")
        }
        model.settings.chooseTheme("dark")
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        WindowCompat.setDecorFitsSystemWindows(host.get().window, false)
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", true) {
                    CompositionLocalProvider(LocalReducedMotion provides false) {
                        Santiago(model, true)
                    }
                }
            }
        }
        val decor = host.get().window.decorView
        val insets =
            WindowInsetsCompat.Builder()
                .setInsets(WindowInsetsCompat.Type.statusBars(), Insets.of(0, 24, 0, 0))
                .setInsets(WindowInsetsCompat.Type.navigationBars(), Insets.of(0, 0, 0, 48))
                .build()
        ViewCompat.dispatchApplyWindowInsets(decor, insets)
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.waitForIdle()

        val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Reset all settings"))
        val resetBounds = ui.onNodeWithText("Reset all settings").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected Reset all settings bottom (${resetBounds.bottom}) to clear bar top (${barBounds.top})",
            resetBounds.bottom <= barBounds.top - 24f,
        )
    }
}
