package app.omniroute.santiago.search

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import java.io.File
import kotlin.math.max
import kotlin.math.min
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The pin and the trip action in Search's one-row header: each says what it does, and neither moves the field. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w411dp-h892dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchHeaderActionsTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private var text by mutableStateOf(TextFieldValue("", TextRange(0)))
    private var language by mutableStateOf("en")
    private var start by mutableStateOf(false)
    private var ends by mutableStateOf(false)
    private var dark by mutableStateOf(true)
    private var glass by mutableStateOf(true)
    private var rtl by mutableStateOf(false)
    private var fontScale by mutableStateOf(1f)
    private var barWidth by mutableStateOf(387.dp)
    private var pinTaps = 0
    private var tripTaps = 0

    private fun show() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            SantiagoTheme(language = language, dark = dark) {
                val density = LocalDensity.current.density
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalDensity provides Density(density, fontScale),
                    LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                    LocalReducedMotion provides true,
                    LocalLiquidGlassEnabled provides glass,
                    LocalGlassLight provides !dark,
                ) {
                    val focus = remember { FocusRequester() }
                    Box(
                        Modifier.testTag(SCENE)
                            .background(if (dark) Color(0xFF15181D) else Color(0xFFE4E7EC))
                            .width(barWidth + 24.dp)
                            .padding(horizontal = 12.dp),
                    ) {
                        SearchHeaderBar(
                            text = text,
                            onTextChange = { text = it },
                            placeholder = "Search places",
                            search = Panel.Search(start = start, role = null),
                            hasOrigin = ends,
                            hasDestination = ends,
                            busy = false,
                            palette = searchPalette(dark),
                            reducedMotion = true,
                            focusRequester = focus,
                            onBack = {},
                            onPinTap = { pinTaps++ },
                            onClear = { text = TextFieldValue("", TextRange(0)) },
                            onTripAction = { tripTaps++ },
                            onEnter = {},
                            liveBackdrop = false,
                        )
                    }
                }
            }
        }
        settle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun settle() {
        ui.waitForIdle()
        val engine = AppLocalization.engine(host.get())
        ui.waitUntil(5_000) { engine.state.value.let { it.language == language && !it.loading } }
        ui.waitForIdle()
    }

    private fun change(block: () -> Unit) {
        ui.runOnIdle(block)
        settle()
    }

    private val px: Float
        get() = host.get().resources.displayMetrics.density

    private fun words(): List<SemanticsNode> =
        ui.onAllNodesWithTag(SEARCH_HEADER_WORD_TAG, useUnmergedTree = true).fetchSemanticsNodes()

    private fun action(description: String): Rect =
        ui.onNodeWithContentDescription(description).fetchSemanticsNode().boundsInRoot

    private fun header(): Rect =
        ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot

    /** Each word stands whole inside its own 48 dp target. */
    private fun assertWordsWhole(where: String, vararg descriptions: String) {
        val words = words()
        assertEquals("$where: a word for each action", descriptions.size, words.size)
        for (description in descriptions) {
            val target = action(description)
            assertEquals("$where: $description", 48f, target.width / px, 0.5f)
            assertEquals("$where: $description", 48f, target.height / px, 0.5f)
            val word = words.single { target.contains(it.boundsInRoot.center) }
            val seen = word.boundsInRoot
            assertEquals("$where: $description is cut", word.size.width.toFloat(), seen.width, 1f)
            assertEquals("$where: $description is cut", word.size.height.toFloat(), seen.height, 1f)
            assertTrue("$where: ${seen.width / px} dp", seen.width / px <= COMPACT_WORD_ROOM_DP + 0.5f)
            assertTrue(
                "$where: $seen in $target",
                seen.top >= target.top + 4f * px && seen.bottom <= target.bottom - 4f * px,
            )
        }
    }

    @Test
    fun aWordGrowsUntilTheChipIsFullAndIsLeftOutRatherThanTooSmall() {
        assertEquals(11f, compactWordSize(11f, 21.8f)!!, 0f)
        assertEquals(14f, compactWordSize(14f, COMPACT_WORD_ROOM_DP)!!, 0f)
        assertEquals(12f, compactWordSize(14f, 42f)!!, 0.001f)
        assertNull("\"Tauschen\"", compactWordSize(11f, 48.3f))
    }

    @Test
    fun theWordsFollowTheLanguageAtOnceAndFit() {
        show()
        val names =
            mapOf(
                "en" to listOf("Choose on map", "Choose where the trip starts", "Where to?"),
                "de" to listOf("Auf der Karte wählen", "Startort wählen", "Wohin?"),
                "fr" to listOf("Choisir sur la carte", "Choisir le point de départ", "Où aller?"),
                "it" to listOf("Scegli sulla mappa", "Scegli dove inizia il viaggio", "Verso dove?"),
            )
        val short =
            mapOf(
                "de" to listOf("Karte", "Von", "Nach"),
                "fr" to listOf("Carte", "De", "À"),
                "it" to listOf("Mappa", "Da", "A"),
            )
        val mapWidths = mutableListOf<Int>()
        var place: Rect? = null
        for ((code, said) in names) {
            change {
                language = code
                start = false
            }
            val (map, from, to) = said
            assertEquals(
                short[code] ?: listOf("Map", "From", "To"),
                listOf("Map", "From", "To").map { AppLocalization.translate(it) },
            )
            assertWordsWhole("$code, from", map, from)
            mapWidths += words().single { action(map).contains(it.boundsInRoot.center) }.size.width
            assertEquals("$code moves the pin", place ?: action(map), action(map))
            place = action(map)
            change { start = true }
            assertWordsWhole("$code, to", map, to)
        }
        assertNotEquals("The word on the chip did not change", mapWidths[0], mapWidths[1])
    }

    @Test
    fun typingMovesNothing() {
        show()
        for (width in listOf(336.dp, 387.dp)) {
            change {
                barWidth = width
                text = TextFieldValue("", TextRange(0))
            }
            fun places() =
                listOf(header(), action("Choose on map"), action("Choose where the trip starts")) +
                    words().map { it.boundsInRoot }
            fun fieldStart() = ui.onNode(hasSetTextAction()).fetchSemanticsNode().boundsInRoot.left
            val before = places()
            val field = fieldStart()
            assertEquals("$width: one row", 48f, before[0].height / px, 0.6f)
            assertEquals("$width: the field follows Back and the pin", 98f, (field - before[0].left) / px, 0.6f)
            ui.onNode(hasSetTextAction()).performTextInput("B")
            settle()
            assertEquals("$width", before, places())
            assertEquals("$width", field, fieldStart(), 0f)
            ui.onNode(hasSetTextAction()).assertIsFocused()
        }
    }

    @Test
    fun eachActionIsReadOnceAndSwappingKeepsItsArrows() {
        show()
        assertWordsWhole("from", "Choose on map", "Choose where the trip starts")
        for (word in listOf("Map", "From", "To")) for (unmerged in listOf(false, true)) {
            ui.onAllNodesWithText(word, useUnmergedTree = unmerged).assertCountEquals(0)
        }
        ui.onNodeWithContentDescription("Choose on map").performClick()
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        // With both ends known the same button swaps, from either end. No word can say that in every language.
        for (from in listOf(false, true)) {
            change {
                ends = true
                start = from
            }
            assertWordsWhole("swap", "Choose on map")
            ui.onAllNodesWithContentDescription("Swap start and destination").assertCountEquals(1)
            ui.onNodeWithContentDescription("Swap start and destination").performClick()
        }
        assertEquals(1, pinTaps)
        assertEquals(3, tripTaps)
    }

    @Test
    fun largerTextGrowsTheWordInsideTheSameChip() {
        show()
        val map = "Choose on map"
        val from = "Choose where the trip starts"
        fun width() = words().single { action(map).contains(it.boundsInRoot.center) }.size.width
        val usual = width()
        change { fontScale = 0.85f }
        assertEquals("Small text does not make the word smaller than 11 dp", usual.toFloat(), width().toFloat(), 1f)
        change { fontScale = 1.3f }
        assertFalse(searchHeaderStacked(387f, 1.3f, null))
        assertWordsWhole("1.3", map, from)
        assertTrue("$usual, then ${width()}", width() > usual * 1.15f)
        assertEquals(48f, header().height / px, 0.6f)
    }

    @Test
    @Config(qualifiers = "w640dp-h892dp-mdpi")
    fun hugeTextOnAWideScreenStaysInTheRow() {
        barWidth = 560.dp
        fontScale = 2f
        show()
        assertWordsWhole("2.0", "Choose on map", "Choose where the trip starts")
        assertEquals(48f, header().height / px, 1f)
    }

    @Test
    fun rightToLeftSwapsTheSides() {
        rtl = true
        show()
        assertWordsWhole("rtl", "Choose on map", "Choose where the trip starts")
        assertTrue(action("Choose on map").left > action("Choose where the trip starts").right)
    }

    private fun contrast(a: Color, b: Color): Float =
        (max(a.luminance(), b.luminance()) + 0.05f) / (min(a.luminance(), b.luminance()) + 0.05f)

    @Test
    fun wordAndGlyphStandOutOnTheChip() {
        val night = liquidGlassSearchPalette(searchPalette(dark = false), light = false)
        // The brightest and the reddest glass measured at night, and the darkest map.
        for (surface in listOf(Color(0xFF585856), Color(0xFFB10404), Color(0xFF101114))) {
            val chip = LiquidGlassTokens.Selected.compositeOver(surface)
            assertTrue("word on $surface: ${contrast(night.barText, chip)}", contrast(night.barText, chip) >= 4.5f)
            assertTrue("glyph on $surface: ${contrast(night.accentInk, chip)}", contrast(night.accentInk, chip) >= 3f)
            assertTrue("chip on $surface", chip.luminance() > surface.luminance())
        }
        for (off in listOf(searchPalette(dark = false), searchPalette(dark = true))) {
            for (ink in listOf(off.barText, off.accentInk)) assertTrue(contrast(ink, off.pressed) >= 4.5f)
        }
    }

    /** With `-PsantiagoScreens` every state is also written to `build/reports/screens`. */
    @Test
    fun theWordsAreSeenInEveryPalette() {
        show()
        for (night in listOf(true, false)) for (liquid in listOf(true, false)) {
            val look = (if (night) "dark" else "light") + if (liquid) "-glass" else "-plain"
            for ((state, set) in states) {
                change {
                    dark = night
                    glass = liquid
                    set()
                }
                val scene = ui.onNodeWithTag(SCENE).captureToImage().asAndroidBitmap()
                save("search-header-$look-$state", scene)
                for (word in words()) {
                    val box = word.boundsInRoot
                    // The chip beside the glyph, clear of both glyph and word.
                    val chip = scene.color(box.center.x - 16f * px, box.top - 8f * px)
                    var inked = 0
                    for (y in box.top.toInt() until box.bottom.toInt()) for (x in
                        box.left.toInt() until box.right.toInt()) {
                        if (contrast(scene.color(x.toFloat(), y.toFloat()), chip) >= 4.5f) inked++
                    }
                    assertTrue("$look, $state: $inked px of ink in $box", inked > 40)
                    if (night) {
                        // Between the end of the field's text and the Clear button.
                        val bar = scene.color(header().left + header().width * 0.65f, box.top - 8f * px)
                        assertTrue(
                            "$look, $state: the chip is lighter than the bar",
                            chip.luminance() > bar.luminance(),
                        )
                    }
                }
            }
        }
    }

    private val states: List<Pair<String, () -> Unit>> =
        listOf(
            "from-en" to
                {
                    language = "en"
                    start = false
                    ends = false
                    text = TextFieldValue("", TextRange(0))
                },
            "typed-en" to { text = TextFieldValue("Oer", TextRange(3)) },
            "to-de" to
                {
                    language = "de"
                    start = true
                },
            "to-it" to { language = "it" },
            "swap-fr" to
                {
                    language = "fr"
                    start = false
                    ends = true
                },
        )

    private fun Bitmap.color(x: Float, y: Float) =
        Color(getPixel(x.toInt().coerceIn(0, width - 1), y.toInt().coerceIn(0, height - 1)))

    private fun save(name: String, image: Bitmap) {
        val dir = System.getProperty("santiago.uiDir")?.let(::File) ?: return
        dir.mkdirs()
        File(dir, "$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private companion object {
        const val SCENE = "header-scene"
    }
}
