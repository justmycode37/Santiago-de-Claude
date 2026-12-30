package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.KeyInjectionScope
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.requestFocus
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.NATIVE_GLASS_APPEARANCE_KEY
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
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
 * A hardware keyboard on [AppearanceTuningSlider]: one key gesture saves once, and an interrupted one saves nothing.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AppearanceTuningSliderKeyTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var settings: Settings

    /** Every callback of the two bare sliders, in order. */
    private val calls = mutableListOf<String>()
    private var one by mutableStateOf(0.5f)
    private var two by mutableStateOf(0.3f)
    private var showOne by mutableStateOf(true)
    private var open by mutableStateOf(true)

    private val raw
        get() = host.get().getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)

    private val saved
        get() = GlassAppearance.decode(raw.getString(NATIVE_GLASS_APPEARANCE_KEY, null))

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        raw.edit().clear().commit()
        settings = Settings(NativeStorage(host.get())).apply { load() }
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        host.pause().stop().destroy()
    }

    private fun showPair() {
        host.get().setContent {
            SantiagoTheme("en", false) {
                Column {
                    if (showOne)
                        AppearanceTuningSlider(
                            label = "One",
                            line = TuningLine.Frost,
                            value = one,
                            onPreview = {
                                calls += "preview one ${tuningPercent(it)}"
                                one = it
                            },
                            onCommit = {
                                calls += "commit one ${tuningPercent(it)}"
                                one = it
                            },
                            onCancel = { calls += "cancel one" },
                        )
                    AppearanceTuningSlider(
                        label = "Two",
                        line = TuningLine.Tint,
                        value = two,
                        onPreview = {
                            calls += "preview two ${tuningPercent(it)}"
                            two = it
                        },
                        onCommit = {
                            calls += "commit two ${tuningPercent(it)}"
                            two = it
                        },
                        onCancel = { calls += "cancel two" },
                    )
                }
            }
        }
        ui.waitForIdle()
    }

    private fun savedLook() {
        settings.setLiquidGlass(true)
        settings.setGlassAppearance(GlassAppearance(frost = 0.3f))
    }

    private fun slider(name: String) =
        ui.onNode(
            hasContentDescription(name) and SemanticsMatcher.keyIsDefined(SemanticsProperties.ProgressBarRangeInfo),
        )

    private fun keys(block: KeyInjectionScope.() -> Unit) {
        ui.onRoot().performKeyInput(block)
        ui.waitForIdle()
    }

    private fun focus(name: String) {
        slider(name).requestFocus().assertIsFocused()
        ui.waitForIdle()
    }

    private val ends
        get() = calls.filterNot { it.startsWith("preview") }

    @Test
    fun aHeldKeyPreviewsEveryRepeatAndSavesOnceOnRelease() {
        showPair()
        focus("One")
        keys { keyDown(Key.DirectionRight) }
        keys { advanceEventTime(1_000) }
        assertTrue("The held key should repeat: $calls", calls.size > 2)
        assertEquals("Nothing is saved while the key is down", emptyList<String>(), ends)

        keys { keyUp(Key.DirectionRight) }
        assertEquals(listOf("commit one ${tuningPercent(one)}"), ends)
        assertEquals(
            "What was shown last is what gets saved",
            calls[calls.lastIndex - 1].substringAfterLast(' '),
            calls.last().substringAfterLast(' '),
        )
    }

    @Test
    fun aPressReleasedBeforeTheNextFrameStillSavesWhatItShowed() {
        showPair()
        focus("One")
        keys {
            keyDown(Key.DirectionRight)
            keyUp(Key.DirectionRight)
        }
        assertEquals(listOf("preview one 51", "commit one 51"), calls)
        assertEquals(0.51f, one, 0.0001f)
    }

    @Test
    fun overlappingKeysAreOneGestureWithOneSave() {
        showPair()
        focus("One")
        keys { keyDown(Key.DirectionRight) }
        keys { keyDown(Key.PageUp) }
        keys { keyUp(Key.DirectionRight) }
        assertEquals("The later key is still down", emptyList<String>(), ends)
        keys { keyUp(Key.PageUp) }
        assertEquals(listOf("commit one ${tuningPercent(one)}"), ends)
    }

    @Test
    fun tabbingAwayWithAKeyHeldCancelsOnceAndTheReleaseDoesNothing() {
        showPair()
        focus("One")
        keys { keyDown(Key.DirectionRight) }
        keys {
            keyDown(Key.Tab)
            keyUp(Key.Tab)
        }
        slider("Two").assertIsFocused()
        assertEquals(listOf("cancel one"), ends)

        calls.clear()
        keys { keyUp(Key.DirectionRight) }
        assertEquals("The second slider never saw this key go down", emptyList<String>(), calls)

        keys { keyDown(Key.DirectionRight) }
        keys { keyUp(Key.DirectionRight) }
        assertEquals(listOf("preview two 31", "commit two 31"), calls)
    }

    @Test
    fun repeatsOfAKeyHeldOnAnotherSliderDoNotStartAGestureHere() {
        showPair()
        focus("One")
        keys { keyDown(Key.DirectionRight) }
        focus("Two")
        assertEquals(listOf("cancel one"), ends)

        calls.clear()
        keys { advanceEventTime(1_000) }
        keys { keyUp(Key.DirectionRight) }
        assertEquals(emptyList<String>(), calls)
    }

    @Test
    fun aSliderThatLeavesTheScreenWithAKeyHeldCancelsOnce() {
        showPair()
        focus("One")
        keys { keyDown(Key.DirectionRight) }
        showOne = false
        ui.waitForIdle()
        keys { keyUp(Key.DirectionRight) }
        assertEquals(listOf("cancel one"), ends)
    }

    @Test
    fun switchingTheGlassOffWithAKeyHeldSavesNothing() {
        savedLook()
        host.get().setContent {
            SantiagoTheme("en", false) {
                ProvideLiquidGlassPreference(settings, LiquidGlassPolicy(highContrastActive = false)) {
                    GlassAppearanceEditor(settings, onClose = {})
                }
            }
        }
        ui.waitForIdle()
        focus("Frost")
        keys { keyDown(Key.DirectionRight) }
        assertEquals(0.31f, settings.glassAppearance.frost, 0.0001f)

        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()
        keys { advanceEventTime(1_000) }
        assertEquals("A slider that is switched off takes no repeats", 0.3f, settings.glassAppearance.frost, 0f)
        keys { keyUp(Key.DirectionRight) }
        assertEquals(0.3f, saved.frost, 0f)
        assertEquals(0.3f, settings.glassAppearance.frost, 0f)
    }

    @Test
    fun backWithAKeyHeldSavesNothingWhileTheEditorLeaves() {
        savedLook()
        host.get().setContent {
            SantiagoTheme("en", false) {
                ProvideLiquidGlassPreference(settings, LiquidGlassPolicy(highContrastActive = false)) {
                    val overlay = rememberAppearanceOverlay(open, reducedMotion = false)
                    AppearanceEditorHost(
                        overlay,
                        settings,
                        onClose = {
                            settings.previewGlassAppearance(null)
                            open = false
                        },
                    )
                }
            }
        }
        ui.waitForIdle()
        focus("Frost")
        keys { keyDown(Key.DirectionRight) }
        keys { advanceEventTime(1_000) }
        assertTrue(settings.glassAppearance.frost > 0.3f)
        assertEquals("Repeats must not write", 0.3f, saved.frost, 0f)

        ui.mainClock.autoAdvance = false
        ui.runOnUiThread { host.get().onBackPressedDispatcher.onBackPressed() }
        repeat(2) {
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeByFrame()
        }
        assertTrue("Back should have closed it", !open)
        // Still on its way out: the key keeps repeating and is then let go.
        ui.onRoot().performKeyInput { advanceEventTime(60) }
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        ui.onRoot().performKeyInput { keyUp(Key.DirectionRight) }
        ui.mainClock.autoAdvance = true
        ui.waitForIdle()

        assertEquals(0.3f, saved.frost, 0f)
        assertEquals("No preview may outlive the editor", 0.3f, settings.glassAppearance.frost, 0f)
    }
}
