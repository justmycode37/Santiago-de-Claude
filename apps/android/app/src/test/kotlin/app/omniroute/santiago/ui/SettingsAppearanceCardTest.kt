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
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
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
class SettingsAppearanceCardTest {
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
            .setId("st:appearance:$index")
            .setPos(coord(46.94 + index * 0.001, 7.43 + index * 0.001))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    /** The card says one title, one label and one action, and leaves the details to the spoken state. */
    private fun assertCard(look: String, spoken: String? = null) {
        val config = ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertIsDisplayed().fetchSemanticsNode().config
        assertEquals(
            listOf("Appearance", "Liquid Glass · $look", "Customize"),
            config.getOrNull(SemanticsProperties.Text)?.map { it.text },
        )
        assertEquals(spoken, config.getOrNull(SemanticsProperties.StateDescription))
    }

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
    fun appearanceStateSummaryCoversOffPausedNamedLooksAndCustom() {
        val defaults = GlassAppearance()
        val tuned = defaults.copy(depth = 0.85f, tone = GlassTone.Light, calm = true)

        // Tone and calm motion do nothing while no glass shows, so they are not announced then.
        assertEquals(
            AppearanceCardState(AppearanceStatus.Off, GlassPreset.Balanced),
            resolveAppearanceCardState(false, false, defaults),
        )
        assertEquals(
            AppearanceCardState(AppearanceStatus.Off, null),
            resolveAppearanceCardState(false, true, tuned),
        )
        assertEquals(
            AppearanceCardState(AppearanceStatus.Paused, null, listOf("Paused by high contrast")),
            resolveAppearanceCardState(true, true, tuned),
        )

        for (preset in GlassPreset.entries) {
            assertEquals(
                AppearanceCardState(AppearanceStatus.On, preset),
                resolveAppearanceCardState(true, false, preset.applyTo(defaults)),
            )
        }
        // A forced tone or calm motion keeps the look's name.
        assertEquals(
            AppearanceCardState(AppearanceStatus.On, GlassPreset.Balanced, listOf("Dark glass", "Calm motion")),
            resolveAppearanceCardState(true, false, defaults.copy(tone = GlassTone.Dark, calm = true)),
        )
        assertEquals(
            AppearanceCardState(AppearanceStatus.On, null, listOf("Light glass", "Calm motion")),
            resolveAppearanceCardState(true, false, tuned),
        )
        assertEquals(
            AppearanceCardState(AppearanceStatus.On, GlassPreset.Balanced),
            resolveAppearanceCardState(true, false, defaults.copy(frost = Float.NaN)),
        )
    }

    @Test
    fun artworkUsesSpareWidthOnWideScreensAndLeavesRoomForTextOnPhones() {
        assertEquals(132.dp, appearanceArtworkWidth(288.dp))
        val phone = 352.dp
        assertTrue("Phone text column", phone - appearanceArtworkWidth(phone) >= 190.dp)
        assertTrue("Wide artwork", appearanceArtworkWidth(572.dp) >= 230.dp)
        assertEquals(260.dp, appearanceArtworkWidth(900.dp))
    }

    @Test
    fun alternativeBarDetailAndResetPlacementAndTonalContrastMatchRedesignContract() {
        assertTrue(SETTINGS_ALTERNATIVE_BAR_DETAIL.contains("slide to Maps"))
        assertTrue(SETTINGS_ALTERNATIVE_BAR_DETAIL.contains("swipe up"))
        assertFalse(SETTINGS_ALTERNATIVE_BAR_DETAIL.contains("hold and slide up"))

        val keys = settingsListItemKeys()
        assertEquals("top-nav", keys.first())
        assertEquals("reset-group", keys.last())
        assertTrue(keys.indexOf("reset-group") > keys.indexOf("dev-group"))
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
            for (card in listOf(palette.settingsCard, appearancePressedCard(palette))) {
                for (background in listOf(card, appearanceCardWash(palette).compositeOver(card))) {
                    for (ink in listOf(palette.barText, palette.barSecondary, palette.accentInk)) {
                        val ratio = contrastRatio(ink, background)
                        assertTrue("Card text $ink on $background (dark=${palette.isDark}), got $ratio", ratio >= 4.5)
                    }
                }
            }
        }
    }

    @Test
    fun appearanceCardThenThemeThenLanguageLeadSettingsWithOneActionPerControl() {
        var clicks = 0
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    ProvideLiquidGlassPreference(
                        settings = model.settings,
                        policyOverride = LiquidGlassPolicy(highContrastActive = false),
                    ) {
                        SettingsScreen(model = model, onAppearance = { clicks++ })
                    }
                }
            }
        }
        ui.waitForIdle()

        val card = ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertIsDisplayed()
        val language = ui.onNodeWithText("Language").assertIsDisplayed()
        val addons = ui.onNodeWithText("Add-ons").assertIsDisplayed()
        ui.onNodeWithText("Personal preferences").assertIsDisplayed()

        val cardBounds = card.fetchSemanticsNode().boundsInRoot
        val languageBounds = language.fetchSemanticsNode().boundsInRoot
        val addonsBounds = addons.fetchSemanticsNode().boundsInRoot
        val themeBounds = ui.onNodeWithText("App theme").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Expected Appearance card above App theme", cardBounds.bottom <= themeBounds.top)
        assertTrue("Expected App theme above Language", themeBounds.bottom <= languageBounds.top)
        assertTrue("Expected Language above Add-ons", languageBounds.bottom <= addonsBounds.top)
        assertTrue("Expected card height >= 48f, got ${cardBounds.height}", cardBounds.height >= 48f)

        val cardSemantics = card.fetchSemanticsNode()
        assertEquals(Role.Button, cardSemantics.config.getOrNull(SemanticsProperties.Role))
        assertTrue(SemanticsActions.OnClick in cardSemantics.config)
        val unmergedCard = ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG, useUnmergedTree = true).fetchSemanticsNode()
        fun hasNestedClick(node: androidx.compose.ui.semantics.SemanticsNode): Boolean =
            node.children.any { SemanticsActions.OnClick in it.config || hasNestedClick(it) }
        assertFalse("Appearance card must not contain nested clickable actions", hasNestedClick(unmergedCard))

        card.performClick()
        ui.waitForIdle()
        assertEquals(1, clicks)

        for ((label, stored) in listOf("Light" to "light", "Dark" to "dark", "System" to "system")) {
            ui.onAllNodesWithText(label).assertCountEquals(1)
            val choice = ui.onNodeWithText(label).assertIsDisplayed()
            val node = choice.fetchSemanticsNode()
            assertEquals(Role.RadioButton, node.config.getOrNull(SemanticsProperties.Role))
            assertTrue("$label height ${node.boundsInRoot.height}", node.boundsInRoot.height >= 48f)
            assertTrue("$label must sit between the card and Language", node.boundsInRoot.top >= cardBounds.bottom)
            assertTrue("$label must sit between the card and Language", node.boundsInRoot.bottom <= languageBounds.top)
            choice.performClick()
            ui.waitForIdle()
            assertEquals(stored, model.settings.theme)
            choice.assertIsSelected()
        }
        assertEquals("Choosing a theme must not open the editor", 1, clicks)
    }

    @Test
    fun appearanceCardUpdatesLiveAcrossGlassStatesAndHighContrastAndDefaultCallbackWorks() {
        var policy by mutableStateOf(LiquidGlassPolicy(highContrastActive = false))
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    ProvideLiquidGlassPreference(
                        settings = model.settings,
                        policyOverride = policy,
                    ) {
                        SettingsScreen(model = model)
                    }
                }
            }
        }
        ui.waitForIdle()

        // Default no-op callback remains safe to invoke.
        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).performClick()
        assertCard("Off")

        ui.runOnIdle { model.settings.setLiquidGlass(true) }
        ui.waitForIdle()
        assertCard("Balanced")

        for (preset in listOf(GlassPreset.Clear, GlassPreset.Soft)) {
            ui.runOnIdle { model.settings.setGlassAppearance(preset.applyTo(GlassAppearance())) }
            ui.waitForIdle()
            assertCard(preset.name)
        }

        ui.runOnIdle {
            model.settings.setGlassAppearance(
                GlassAppearance(frost = 0.8f, tint = 0.5f, depth = 0.5f, tone = GlassTone.Light, calm = true),
            )
        }
        ui.waitForIdle()
        assertCard("Custom", spoken = "Light glass, Calm motion")

        ui.runOnIdle { policy = LiquidGlassPolicy(highContrastActive = true) }
        ui.waitForIdle()
        assertCard("Paused", spoken = "Paused by high contrast")
    }

    @Test
    fun appearanceCardSupportsHugeTextCompactWidthAndRtlWithoutTruncation() {
        host.get().setContent {
            CompositionLocalProvider(
                LocalDensity provides Density(1f, fontScale = 1.6f),
                LocalLayoutDirection provides LayoutDirection.Rtl,
            ) {
                SantiagoTheme("en", true) {
                    Column(Modifier.width(320.dp)) {
                        SettingsAppearanceCard(
                            liquidGlassEnabled = true,
                            highContrastActive = false,
                            appearance =
                                GlassAppearance(
                                    frost = 0.85f,
                                    tint = 0.65f,
                                    depth = 0.4f,
                                    tone = GlassTone.Light,
                                    calm = true,
                                ),
                            onClick = {},
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        val cardBounds = ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).fetchSemanticsNode().boundsInRoot
        assertTrue("Expected compact RTL card height >= 48f", cardBounds.height >= 48f)

        for (text in listOf("Appearance", "Liquid Glass · Custom", "Customize")) assertWholeText(text)
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
    fun compactCardAndThemeShowWholeTranslations() {
        var language by mutableStateOf("de")
        var textScale by mutableStateOf(1f)
        host.get().setContent {
            SantiagoTheme(language, false) {
                val scaled = Configuration(LocalConfiguration.current).apply { fontScale = textScale }
                CompositionLocalProvider(
                    LocalDensity provides Density(1f, fontScale = textScale),
                    LocalConfiguration provides scaled,
                ) {
                    Column {
                        SettingsAppearanceCard(
                            liquidGlassEnabled = true,
                            highContrastActive = false,
                            appearance = GlassAppearance(frost = 0.8f),
                            onClick = {},
                        )
                        Group { AppThemeControl(selected = "system", onSelect = {}) }
                    }
                }
            }
        }
        // These words ship in the app and are there as soon as the language is set, before any dictionary file loads.
        val translations =
            mapOf(
                "de" to listOf("Angepasst", "Darstellung", "Anpassen", "App-Design", "System", "Hell", "Dunkel"),
                "fr" to
                    listOf(
                        "Personnalisé",
                        "Apparence",
                        "Personnaliser",
                        "Thème de l’app",
                        "Système",
                        "Clair",
                        "Sombre",
                    ),
                "it" to
                    listOf("Personalizzato", "Aspetto", "Personalizza", "Tema dell’app", "Sistema", "Chiaro", "Scuro"),
            )
        for ((next, words) in translations) {
            ui.runOnIdle { language = next }
            ui.waitForIdle()
            assertEquals(next, AppLocalization.engine(host.get()).state.value.language)
            for (scale in listOf(1f, 1.2f, 1.6f)) {
                ui.runOnIdle { textScale = scale }
                ui.waitForIdle()
                assertWholeText("Liquid Glass · ${words.first()}")
                words.drop(1).forEach { assertWholeText(it) }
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
    fun darkModeNormalMotionJumpAndBottomBarClearanceKeepDevAndResetAccessible() {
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

        ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertIsDisplayed()

        ui.onNodeWithContentDescription("Jump to section", useUnmergedTree = true).performClick()
        ui.onNodeWithTag("settings-nav-dev-head").performClick()
        ui.waitForIdle()

        val barBounds = ui.onNodeWithTag(BAR_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val toggle = ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsDisplayed().assertIsOff()
        val toggleBounds = toggle.fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Expected Liquid Glass toggle bottom (${toggleBounds.bottom}) to clear bar top (${barBounds.top})",
            toggleBounds.bottom <= barBounds.top - 24f,
        )

        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Reset all settings"))
        val toggleAfterScrollBounds = ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).fetchSemanticsNode().boundsInRoot
        val resetBounds = ui.onNodeWithText("Reset all settings").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Expected Reset all settings below Dev toggle", resetBounds.top > toggleAfterScrollBounds.bottom)
        assertTrue(
            "Expected Reset all settings bottom (${resetBounds.bottom}) to clear bar top (${barBounds.top})",
            resetBounds.bottom <= barBounds.top - 24f,
        )
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = [35], qualifiers = "w840dp-h900dp-mdpi")
    fun wideStackedAppearanceCardDrawsPreviewSafelyAcrossTones() {
        var darkTheme by mutableStateOf(true)
        var tone by mutableStateOf(GlassTone.Light)
        var glassOn by mutableStateOf(true)
        host.get().setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, fontScale = 1.4f)) {
                SantiagoTheme("en", darkTheme) {
                    SettingsAppearanceCard(
                        liquidGlassEnabled = glassOn,
                        highContrastActive = false,
                        appearance = GlassAppearance(frost = 0f, tint = 0f, depth = 1f, tone = tone),
                        onClick = {},
                    )
                }
            }
        }
        val previews = mutableListOf<List<Int>>()
        for ((dark, glassTone, enabled) in
            listOf(
                Triple(true, GlassTone.Light, true),
                Triple(false, GlassTone.Dark, true),
                Triple(false, GlassTone.Auto, false),
            )) {
            ui.runOnIdle {
                darkTheme = dark
                tone = glassTone
                glassOn = enabled
            }
            ui.waitForIdle()
            val card = ui.onNodeWithTag(SETTINGS_APPEARANCE_CARD_TAG).assertIsDisplayed()
            val cardBounds = card.fetchSemanticsNode().boundsInRoot
            assertTrue("Expected wide stacked card width >= 600f, got ${cardBounds.width}", cardBounds.width >= 600f)
            assertTrue("Expected wide stacked card height >= 48f, got ${cardBounds.height}", cardBounds.height >= 48f)
            // The stacked preview fills the card's width, 14dp in and 88dp high; sample inside its rounded frame.
            val bitmap = card.captureToImage().asAndroidBitmap()
            val preview =
                (20 until 96 step 4).flatMap { y ->
                    (30 until bitmap.width - 30 step 4).map { x -> bitmap.getPixel(x, y) }
                }
            assertTrue(
                "Expected map artwork for dark=$dark tone=$glassTone glass=$enabled, got ${preview.toSet().size} colors",
                preview.toSet().size >= 8,
            )
            previews.add(preview)
        }
        assertEquals("Each theme, tone and glass state must draw its own preview", 3, previews.toSet().size)
    }
}
