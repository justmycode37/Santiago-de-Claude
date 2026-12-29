package app.omniroute.santiago.map

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.ResolvedTextDirection
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.ui.SantiagoTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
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
class MapAttributionRtlTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private val bidiControlChars = Regex("[\u200E\u200F\u202A-\u202E\u2066-\u2069]")

    private data class MeasuredText(val node: SemanticsNode, val layout: TextLayoutResult)

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun measureText(text: String): MeasuredText {
        assertFalse(
            "Attribution text must not embed BiDi control characters: $text",
            bidiControlChars.containsMatchIn(text),
        )
        val interaction = ui.onNodeWithText(text, useUnmergedTree = true).assertIsDisplayed()
        val results = mutableListOf<TextLayoutResult>()
        interaction.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
        assertTrue("Expected TextLayoutResult for '$text'", results.isNotEmpty())
        return MeasuredText(interaction.fetchSemanticsNode(), results.first())
    }

    private fun assertNoTextClipping(text: String, measured: MeasuredText) {
        val (node, layout) = measured
        val bounds = node.boundsInRoot
        assertTrue(
            "Credit text must have positive bounds for '$text': $bounds",
            bounds.width > 0f && bounds.height > 0f,
        )
        assertTrue(
            "Credit text must have positive layout size for '$text': ${layout.size}",
            layout.size.width > 0 && layout.size.height > 0,
        )
        // TextStringSimpleNode.GetTextLayoutResult builds a MultiParagraph with loose maxWidth
        // while keeping layout.size at the tight wrap-content width, causing false-positive
        // didOverflowWidth / hasVisualOverflow on unclipped String Text. Check laid-out lines
        // directly against layout.size and rendered node bounds instead.
        assertFalse("Credit text must not overflow vertically for '$text'", layout.didOverflowHeight)
        assertEquals(
            "All characters must remain visible for '$text'",
            text.length,
            layout.getLineEnd(layout.lineCount - 1, visibleEnd = true),
        )
        for (line in 0 until layout.lineCount) {
            assertFalse("Line $line must not ellipsize for '$text'", layout.isLineEllipsized(line))
            val lineWidth = layout.getLineRight(line) - layout.getLineLeft(line)
            assertTrue(
                "Line $line width ($lineWidth px) must fit measured width (${layout.size.width} px) for '$text'",
                lineWidth <= layout.size.width + 1f,
            )
            assertTrue(
                "Line $line width ($lineWidth px) must fit node bounds ($bounds) for '$text'",
                lineWidth <= bounds.width + 1f,
            )
            assertTrue(
                "Line $line bottom (${layout.getLineBottom(line)} px) must fit measured height (${layout.size.height} px) for '$text'",
                layout.getLineBottom(line) <= layout.size.height + 1f,
            )
            assertTrue(
                "Line $line bottom (${layout.getLineBottom(line)} px) must fit node bounds ($bounds) for '$text'",
                layout.getLineBottom(line) <= bounds.height + 1f,
            )
        }
    }

    private fun assertLtrSequence(text: String, measured: MeasuredText, vararg tokens: String) {
        val layout = measured.layout
        assertEquals(
            "Credit textDirection must be Ltr for '$text'",
            TextDirection.Ltr,
            layout.layoutInput.style.textDirection,
        )
        assertNoTextClipping(text, measured)
        for (line in 0 until layout.lineCount) {
            assertEquals(
                "Line $line paragraph direction must be Ltr for '$text'",
                ResolvedTextDirection.Ltr,
                layout.getParagraphDirection(layout.getLineStart(line)),
            )
        }
        var searchFrom = 0
        var prevLine = -1
        var prevX = Float.NEGATIVE_INFINITY
        var prevToken = ""
        for (token in tokens) {
            val index = text.indexOf(token, startIndex = searchFrom)
            assertTrue("Token '$token' missing after index $searchFrom in '$text'", index >= 0)
            val line = layout.getLineForOffset(index)
            val x = layout.getHorizontalPosition(index, usePrimaryDirection = true)
            if (prevLine >= 0) {
                assertTrue(
                    "Expected '$token' (line=$line) on or after '$prevToken' (line=$prevLine) in '$text'",
                    line >= prevLine,
                )
                if (line == prevLine) {
                    assertTrue(
                        "Expected '$token' (x=$x) to render after '$prevToken' (x=$prevX) on line $line in '$text'",
                        x > prevX,
                    )
                }
            }
            if (token.length > 1) {
                val lastCharIndex = index + token.length - 1
                if (layout.getLineForOffset(lastCharIndex) == line) {
                    val endX = layout.getHorizontalPosition(lastCharIndex, usePrimaryDirection = true)
                    assertTrue(
                        "Expected '$token' to progress left-to-right (start=$x, end=$endX) on line $line in '$text'",
                        endX > x,
                    )
                }
            }
            prevLine = line
            prevX = x
            prevToken = token
            searchFrom = index + token.length
        }
    }

    @Test
    fun rtlBadgeAndDialogCreditsKeepLatinAndCopyrightInLtrOrderWithoutMovingOuterAlignment() {
        var observedDirection: LayoutDirection? = null
        val stationCredits = listOf("© SBB CFF FFS · Bern 3D", "© Stadt Bern")
        host.get().setContent {
            SantiagoTheme("ar", dark = false) {
                observedDirection = LocalLayoutDirection.current
                Box(Modifier.fillMaxSize()) {
                    MapAttribution(
                        modifier = Modifier.align(Alignment.BottomStart).testTag("rtl-attr"),
                        dark = false,
                        hiking = true,
                        relief = true,
                        stationCredits = stationCredits,
                    )
                }
            }
        }
        ui.waitForIdle()

        assertEquals(LayoutDirection.Rtl, observedDirection)
        val root = ui.onRoot().fetchSemanticsNode().boundsInRoot
        val badgeBounds = ui.onNodeWithTag("rtl-attr").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "In RTL, BottomStart MapAttribution ($badgeBounds) must stay on the right half of $root",
            badgeBounds.center.x > root.center.x,
        )
        assertTrue(
            "In RTL, BottomStart MapAttribution ($badgeBounds) must stay within root ($root)",
            badgeBounds.left >= root.left - 1f && badgeBounds.right <= root.right + 1f,
        )

        val badgeText = mapAttributionLabel(hiking = true)
        assertEquals("© swisstopo · © OpenStreetMap\n$HIKING_CREDIT · Wanderland", badgeText)
        val badgeMeasured = measureText(badgeText)
        val badgeLayout = badgeMeasured.layout
        assertEquals(2, badgeLayout.lineCount)
        assertLtrSequence(badgeText, badgeMeasured, "©", "swisstopo", "·", "©", "OpenStreetMap")
        val line2Start = badgeText.indexOf('\n') + 1
        var line2PrevX = Float.NEGATIVE_INFINITY
        var line2From = line2Start
        for (token in listOf("©", "FEDRO", "+", "canton", "·", "Wanderland")) {
            val idx = badgeText.indexOf(token, startIndex = line2From)
            assertTrue("Token '$token' missing on line 2 of '$badgeText'", idx >= 0)
            assertEquals("Token '$token' must stay on line 1 of '$badgeText'", 1, badgeLayout.getLineForOffset(idx))
            val x = badgeLayout.getHorizontalPosition(idx, usePrimaryDirection = true)
            assertTrue("Expected line-2 '$token' (x=$x) after previous (x=$line2PrevX)", x > line2PrevX)
            line2PrevX = x
            line2From = idx + token.length
        }

        // Open dialog and verify every credit row renders LTR while localized chrome keeps host direction.
        ui.onNodeWithTag("rtl-attr").performClick()
        ui.waitForIdle()

        val swisstopoDialog = measureText("© swisstopo")
        assertEquals(
            "Dialog credit button must preserve TextButton labelLarge weight",
            FontWeight.SemiBold,
            swisstopoDialog.layout.layoutInput.style.fontWeight,
        )
        assertLtrSequence("© swisstopo", swisstopoDialog, "©", "swisstopo")
        assertLtrSequence(
            "© OpenStreetMap contributors",
            measureText("© OpenStreetMap contributors"),
            "©",
            "OpenStreetMap",
            "contributors",
        )
        assertLtrSequence("opentransportdata.swiss", measureText("opentransportdata.swiss"), "opentransportdata.swiss")
        assertLtrSequence("MapLibre Native", measureText("MapLibre Native"), "MapLibre", "Native")
        val hikingDialog = "$HIKING_CREDIT · Wanderland"
        assertLtrSequence(hikingDialog, measureText(hikingDialog), "©", "FEDRO", "+", "canton", "·", "Wanderland")
        assertLtrSequence(
            RELIEF_CREDIT,
            measureText(RELIEF_CREDIT),
            "©",
            "Mapterhorn",
            "·",
            "swissALTI3D",
            "©",
            "swisstopo",
        )
        assertLtrSequence(stationCredits[0], measureText(stationCredits[0]), "©", "SBB", "·", "Bern 3D")
        assertLtrSequence(stationCredits[1], measureText(stationCredits[1]), "©", "Stadt Bern")

        val engine = AppLocalization.engine(host.get())
        val mapTitle = engine.translate("Map")
        val closeLabel = engine.translate("Close")
        assertNotEquals(
            "Dialog title must not be forced to LTR",
            TextDirection.Ltr,
            measureText(mapTitle).layout.layoutInput.style.textDirection,
        )
        assertNotEquals(
            "Dialog Close button must not be forced to LTR",
            TextDirection.Ltr,
            measureText(closeLabel).layout.layoutInput.style.textDirection,
        )
    }

    @Test
    fun rtlBaseBadgeHidesOptionalCreditsAndLtrAlignmentRemainsOnLeft() {
        host.get().setContent {
            SantiagoTheme("ar", dark = true) {
                Box(Modifier.fillMaxSize()) {
                    MapAttribution(
                        modifier = Modifier.align(Alignment.TopStart).testTag("rtl-base"),
                        dark = true,
                        hiking = false,
                        relief = false,
                        stationCredits = emptyList(),
                        contentAlignment = Alignment.TopStart,
                    )
                }
            }
        }
        ui.waitForIdle()

        val baseText = mapAttributionLabel(hiking = false)
        assertEquals("© swisstopo · © OpenStreetMap", baseText)
        val rootRtl = ui.onRoot().fetchSemanticsNode().boundsInRoot
        val rtlBounds = ui.onNodeWithTag("rtl-base").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("RTL TopStart badge must stay on the right half", rtlBounds.center.x > rootRtl.center.x)
        assertTrue(
            "RTL TopStart badge ($rtlBounds) must stay within root ($rootRtl)",
            rtlBounds.left >= rootRtl.left - 1f && rtlBounds.right <= rootRtl.right + 1f,
        )
        val rtlMeasured = measureText(baseText)
        assertEquals(1, rtlMeasured.layout.lineCount)
        assertLtrSequence(baseText, rtlMeasured, "©", "swisstopo", "·", "©", "OpenStreetMap")

        ui.onNodeWithTag("rtl-base").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("© swisstopo").assertIsDisplayed()
        ui.onNodeWithText("$HIKING_CREDIT · Wanderland").assertDoesNotExist()
        ui.onNodeWithText(RELIEF_CREDIT).assertDoesNotExist()
        val closeLabel = AppLocalization.engine(host.get()).translate("Close")
        ui.onNodeWithText(closeLabel).performClick()
        ui.waitForIdle()

        host.get().setContent {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.fillMaxSize()) {
                    MapAttribution(
                        modifier = Modifier.align(Alignment.BottomStart).testTag("ltr-base"),
                        dark = false,
                        hiking = false,
                        relief = false,
                        stationCredits = emptyList(),
                    )
                }
            }
        }
        ui.waitForIdle()

        val rootLtr = ui.onRoot().fetchSemanticsNode().boundsInRoot
        val ltrBounds = ui.onNodeWithTag("ltr-base").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("LTR BottomStart badge must stay on the left half", ltrBounds.center.x < rootLtr.center.x)
        assertTrue(
            "LTR BottomStart badge ($ltrBounds) must stay within root ($rootLtr)",
            ltrBounds.left >= rootLtr.left - 1f && ltrBounds.right <= rootLtr.right + 1f,
        )
        val ltrMeasured = measureText(baseText)
        assertEquals(1, ltrMeasured.layout.lineCount)
        assertLtrSequence(baseText, ltrMeasured, "©", "swisstopo", "·", "©", "OpenStreetMap")
    }

    @Test
    fun rtlBadgeAndDialogCreditsRemainUnclippedAndLtrAtLargeFontScale() {
        val stationCredit = "© SBB CFF FFS · Bern 3D"
        host.get().setContent {
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(baseDensity.density, fontScale = 1.3f)) {
                SantiagoTheme("ar", dark = false) {
                    Box(Modifier.fillMaxSize()) {
                        MapAttribution(
                            modifier = Modifier.align(Alignment.BottomStart).testTag("rtl-large-font"),
                            dark = false,
                            hiking = true,
                            relief = true,
                            stationCredits = listOf(stationCredit),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        val root = ui.onRoot().fetchSemanticsNode().boundsInRoot
        val badgeBounds = ui.onNodeWithTag("rtl-large-font").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "RTL large-font badge ($badgeBounds) must stay on the right half",
            badgeBounds.center.x > root.center.x,
        )
        assertTrue(
            "RTL large-font badge ($badgeBounds) must stay within root ($root)",
            badgeBounds.left >= root.left - 1f && badgeBounds.right <= root.right + 1f,
        )

        val badgeText = mapAttributionLabel(hiking = true)
        val badgeMeasured = measureText(badgeText)
        assertEquals(2, badgeMeasured.layout.lineCount)
        assertLtrSequence(
            badgeText,
            badgeMeasured,
            "©",
            "swisstopo",
            "·",
            "©",
            "OpenStreetMap",
            "©",
            "FEDRO",
            "+",
            "canton",
            "·",
            "Wanderland",
        )

        ui.onNodeWithTag("rtl-large-font").performClick()
        ui.waitForIdle()

        assertLtrSequence(
            "© OpenStreetMap contributors",
            measureText("© OpenStreetMap contributors"),
            "©",
            "OpenStreetMap",
            "contributors",
        )
        val hikingDialog = "$HIKING_CREDIT · Wanderland"
        assertLtrSequence(hikingDialog, measureText(hikingDialog), "©", "FEDRO", "+", "canton", "·", "Wanderland")
        assertLtrSequence(
            RELIEF_CREDIT,
            measureText(RELIEF_CREDIT),
            "©",
            "Mapterhorn",
            "·",
            "swissALTI3D",
            "©",
            "swisstopo",
        )
        assertLtrSequence(stationCredit, measureText(stationCredit), "©", "SBB", "·", "Bern 3D")
    }
}
