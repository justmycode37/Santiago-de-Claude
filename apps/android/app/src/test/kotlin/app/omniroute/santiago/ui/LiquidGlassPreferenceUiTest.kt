package app.omniroute.santiago.ui

import android.content.Context
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.TranslateRules
import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class LiquidGlassPreferenceUiTest {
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
        SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 0)
        model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            runCatching {
                SystemSettings.Secure.putInt(host.get().contentResolver, "high_text_contrast_enabled", 0)
            }
            if (::model.isInitialized) model.home()
            host.pause().stop().destroy()
        }
    }

    @Test
    fun localDefaultsToFalseAndPolicyMatrixSuppressesUnderHighContrast() {
        var defaultValue = true
        host.get().setContent {
            defaultValue = LocalLiquidGlassEnabled.current
        }
        ui.waitForIdle()
        assertFalse(defaultValue)

        assertFalse(LiquidGlassPolicy(highContrastActive = false).effectiveEnabled(optedIn = false))
        assertTrue(LiquidGlassPolicy(highContrastActive = false).effectiveEnabled(optedIn = true))
        assertFalse(LiquidGlassPolicy(highContrastActive = true).effectiveEnabled(optedIn = false))
        assertFalse(LiquidGlassPolicy(highContrastActive = true).effectiveEnabled(optedIn = true))

        assertFalse(PathParser().parsePathString(WebIcons.LiquidGlass).toNodes().isEmpty())
    }

    @Test
    fun settingsDevToggleIsDiscoverablePersistsAndUpdatesCompositionLocalImmediately() {
        val activity = host.get()
        activity.setContent {
            val dark = model.settings.theme == "dark"
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(model.settings.language, dark) {
                    Santiago(model, dark)
                }
            }
        }
        ui.runOnIdle { model.push(Panel.Settings) }

        val list = ui.onNodeWithTag("settings-list")
        list.performScrollToNode(hasText("Dev"))
        ui.onNodeWithText("Dev").assertIsDisplayed()

        list.performScrollToNode(hasTestTag(LIQUID_GLASS_TOGGLE_TAG))
        val toggle = ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG)
        toggle.assertIsDisplayed()
        toggle.assert(isToggleable()).assertIsOff()
        ui.onNodeWithText("Liquid Glass", useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithText(
                "Experimental translucent glass look for map controls and panels.",
                useUnmergedTree = true,
            )
            .assertIsDisplayed()

        toggle.performClick()
        ui.waitForIdle()
        toggle.assertIsOn()
        assertTrue(model.settings.liquidGlass)
        assertTrue(Settings(NativeStorage(activity)).apply { load() }.liquidGlass)

        toggle.performClick()
        ui.waitForIdle()
        toggle.assertIsOff()
        assertFalse(model.settings.liquidGlass)
        assertFalse(Settings(NativeStorage(activity)).apply { load() }.liquidGlass)
    }

    @Test
    fun highContrastSuppressesEffectiveLocalWithoutLosingSavedPreference() {
        val activity = host.get()
        val settings =
            Settings(NativeStorage(activity)).apply {
                load()
                setLiquidGlass(true)
            }
        SystemSettings.Secure.putInt(activity.contentResolver, "high_text_contrast_enabled", 1)
        assertTrue(readSystemHighContrast(activity))

        var observedEnabled = true
        var policyOverride by mutableStateOf<LiquidGlassPolicy?>(null)
        activity.setContent {
            SantiagoTheme("en", false) {
                ProvideLiquidGlassPreference(settings, policyOverride = policyOverride) {
                    observedEnabled = LocalLiquidGlassEnabled.current
                    LiquidGlassDevRow(
                        checked = settings.liquidGlass,
                        highContrastActive = LocalLiquidGlassPolicy.current.highContrastActive,
                        onCheckedChange = settings::setLiquidGlass,
                    )
                }
            }
        }
        ui.waitForIdle()

        assertFalse(observedEnabled)
        assertTrue(settings.liquidGlass)
        ui.onNodeWithTag(LIQUID_GLASS_TOGGLE_TAG).assertIsOn()
        ui.onNodeWithText("Paused while Android high contrast is on. Your choice stays saved.").assertIsDisplayed()

        // Once high contrast clears, the saved opt-in takes effect again automatically.
        ui.runOnIdle { policyOverride = LiquidGlassPolicy(highContrastActive = false) }
        ui.waitForIdle()
        assertTrue(observedEnabled)
        assertTrue(settings.liquidGlass)
        ui.onNodeWithText("Paused while Android high contrast is on. Your choice stays saved.").assertDoesNotExist()
    }

    @Test
    fun togglingPreferenceMinimizesRecompositionToReadersOnly() {
        val settings = Settings(NativeStorage(host.get())).apply { load() }
        val counters = RecompositionCounters()

        host.get().setContent {
            ProvideLiquidGlassPreference(
                settings = settings,
                policyOverride = LiquidGlassPolicy(highContrastActive = false),
            ) {
                Column {
                    LiquidGlassReaderProbe(counters)
                    UnrelatedSiblingProbe(counters)
                }
            }
        }
        ui.waitForIdle()
        assertEquals(1, counters.reader)
        assertFalse(counters.lastValue)
        assertEquals(1, counters.sibling)

        ui.runOnIdle { settings.setLiquidGlass(true) }
        ui.waitForIdle()
        assertEquals(2, counters.reader)
        assertTrue(counters.lastValue)
        assertEquals(1, counters.sibling)

        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()
        assertEquals(3, counters.reader)
        assertFalse(counters.lastValue)
        assertEquals(1, counters.sibling)
    }

    @Test
    fun largeTextShowsFullLiquidGlassLabelAndDescriptionWithoutTruncation() {
        val title = "Liquid Glass"
        val detail = "Experimental translucent glass look for map controls and panels."
        host.get().setContent {
            CompositionLocalProvider(LocalDensity provides Density(1f, fontScale = 1.6f)) {
                SantiagoTheme("en", false) {
                    Column(Modifier.width(320.dp)) {
                        LiquidGlassDevRow(
                            checked = false,
                            highContrastActive = false,
                            onCheckedChange = {},
                        )
                    }
                }
            }
        }
        for (value in listOf(title, detail)) {
            val results = mutableListOf<TextLayoutResult>()
            val node = ui.onNodeWithText(value, useUnmergedTree = true).assertIsDisplayed()
            node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
            val bounds = node.fetchSemanticsNode().boundsInRoot
            val layout = results.single()
            assertFalse(value, layout.didOverflowHeight)
            assertEquals(value, value.length, layout.getLineEnd(layout.lineCount - 1, visibleEnd = true))
            repeat(layout.lineCount) { line ->
                assertFalse(value, layout.isLineEllipsized(line))
                assertTrue(
                    "$value at $bounds (line $line)",
                    layout.getLineRight(line) - layout.getLineLeft(line) <= bounds.width + 1,
                )
                assertTrue(value, layout.getLineBottom(line) <= bounds.height + 1)
            }
        }
    }

    @Test
    fun localizedStringsExistOfflineInGermanFrenchAndItalian() {
        val keys =
            listOf(
                "Dev",
                "Liquid Glass",
                "Experimental translucent glass look for map controls and panels.",
                "Paused while Android high contrast is on. Your choice stays saved.",
            )
        for (lang in listOf("de", "fr", "it")) {
            val words = TranslationAssets.immediateOfflineDictionary(lang)
            for (key in keys) {
                val resolved = TranslateRules.resolveTranslation(key, words)
                assertTrue("Missing $lang translation for '$key'", !resolved.isNullOrBlank())
                if (lang == "de") {
                    assertFalse("Swiss German must use ss instead of ß: $resolved", resolved!!.contains('ß'))
                }
            }
        }
    }
}

@Stable
private class RecompositionCounters {
    var reader = 0
    var lastValue = false
    var sibling = 0
}

@Composable
private fun LiquidGlassReaderProbe(counters: RecompositionCounters) {
    val enabled = LocalLiquidGlassEnabled.current
    SideEffect {
        counters.reader++
        counters.lastValue = enabled
    }
    Text(if (enabled) "glass-on" else "glass-off")
}

@Composable
private fun UnrelatedSiblingProbe(counters: RecompositionCounters) {
    SideEffect {
        counters.sibling++
    }
    Text("sibling")
}
