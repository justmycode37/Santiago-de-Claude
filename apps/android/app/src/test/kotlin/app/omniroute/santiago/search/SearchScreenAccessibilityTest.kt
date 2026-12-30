package app.omniroute.santiago.search

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isHeading
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import java.time.LocalDateTime
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w411dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SearchScreenAccessibilityTest {
    @get:Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val palette = searchPalette(dark = false)
    private val noon = LocalDateTime.of(2026, 12, 16, 12, 30)

    private fun show(content: @Composable () -> Unit) {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                MaterialTheme { Column(Modifier.fillMaxWidth()) { content() } }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun nodeSummary(node: SemanticsNode): String {
        val text = node.config.getOrNull(SemanticsProperties.Text)?.joinToString(" | ") { it.text }.orEmpty()
        val desc = node.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" | ").orEmpty()
        return listOf(text, desc).filter { it.isNotEmpty() }.joinToString(" / ")
    }

    private fun assertNoNestedClickables() {
        val clickableNodes =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        assertTrue("Expected at least one clickable node", clickableNodes.isNotEmpty())
        val clickableIds = clickableNodes.map { it.id }.toSet()
        for (node in clickableNodes) {
            var ancestor = node.parent
            while (ancestor != null) {
                assertFalse(
                    "Clickable node ${node.id} (${nodeSummary(node)}) is nested inside clickable ancestor ${ancestor.id} (${nodeSummary(ancestor)})",
                    ancestor.id in clickableIds,
                )
                ancestor = ancestor.parent
            }
        }
    }

    private fun textLayoutOf(text: String): TextLayoutResult {
        val node = ui.onNodeWithText(text, useUnmergedTree = true).fetchSemanticsNode()
        val layouts = mutableListOf<TextLayoutResult>()
        val ok = node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(layouts) == true
        assertTrue("Expected TextLayoutResult for <$text>", ok && layouts.isNotEmpty())
        return layouts.first()
    }

    @OptIn(ExperimentalLayoutApi::class)
    @Test
    fun longFrenchCategoryChipWrapsWithoutClippingAndActivates() {
        val longLabel = "Administrations communales et services de la migration"
        var tapped = 0
        show {
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                CategoryCapsuleChip(
                    label = longLabel,
                    badge = categoryBadge("Town halls & migration offices", palette),
                    palette = palette,
                    reducedMotion = true,
                    onClick = { tapped++ },
                )
            }
        }

        val layout = textLayoutOf(longLabel)
        assertFalse("Long French category chip must not clip visually", layout.hasVisualOverflow)
        assertTrue("Long French category chip should wrap across lines on 411dp", layout.lineCount >= 2)
        assertNoNestedClickables()

        ui.onNodeWithText(longLabel).assertIsDisplayed().performClick()
        assertEquals(1, tapped)
    }

    @Test
    fun unnamedFrenchToiletRowRendersLocalizedFallbackWithoutEnglishOrDuplication() {
        val unnamedWc =
            Place.newBuilder()
                .setId("poi:wc1")
                .setName("Toilets")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setDetail("Toilets · Rue de la Gare 4")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(80)
                .setPos(coord(46.517, 6.629))
                .build()
        val namedWc =
            Place.newBuilder()
                .setId("poi:wc2")
                .setName("WC Bürkliplatz")
                .setCategory("Toilets")
                .setIcon("toilets")
                .setDetail("Toilets · Bürkliplatz")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setDistM(190)
                .setPos(coord(47.366, 8.541))
                .build()
        val rows = preparePlaceRows("res", listOf(unnamedWc, namedWc), emptyList(), "fr", palette, noon)
        var selected: String? = null

        show {
            TypedPlaceResultRow(
                row = rows[0],
                palette = palette,
                reducedMotion = true,
                showStar = true,
                showTopHairline = false,
                onSelect = { selected = rows[0].titleText },
                onDepartures = {},
                onToggleStar = {},
                onFill = {},
            )
            CategoryPlaceRow(
                row = rows[1],
                palette = palette,
                showTopHairline = true,
                pickingRole = false,
                onClick = { selected = rows[1].titleText },
            )
        }

        // Neither visible UI nor merged accessibility text may expose raw English "Toilets".
        ui.onAllNodesWithText("Toilets", substring = true).assertCountEquals(0)
        // The named WC also has a localized "Toilettes" subtitle.
        val unnamed = ui.onNode(hasText("Toilettes") and hasText("80 m · Rue de la Gare 4"))
        val unnamedNode = unnamed.fetchSemanticsNode()
        val unnamedTexts = unnamedNode.config.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        assertEquals(listOf("Toilettes", "80 m · Rue de la Gare 4"), unnamedTexts)

        // Named venue keeps its exact proper name plus localized kind.
        ui.onNodeWithText("WC Bürkliplatz").assertIsDisplayed()
        assertNoNestedClickables()

        unnamed.performClick()
        assertEquals("Toilettes", selected)
    }

    @Test
    fun resultAndHistoryRowsKeepPrimaryAndActionSemanticsFlatAndIndependentlyActivatable() {
        val station =
            Place.newBuilder()
                .setId("st:8507000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .addModes(Mode.MODE_RAIL)
                .addModes(Mode.MODE_TRAM)
                .setDistM(240)
                .setPos(coord(46.9488, 7.4391))
                .build()
        val row = preparePlaceRows("res", listOf(station), emptyList(), "en", palette, noon).single()
        val recent = Recent("r1", station, null, null, "", 1_000L, 1.0)

        var selected = 0
        var departures = 0
        var starred = 0
        var filled = 0
        var historyOpened = 0
        var historyRemoved = 0
        var historyFilled = 0
        var actionOpened = 0
        var actionTrailing = 0

        show {
            TypedPlaceResultRow(
                row = row,
                palette = palette,
                reducedMotion = true,
                showStar = true,
                showTopHairline = false,
                onSelect = { selected++ },
                onDepartures = { departures++ },
                onToggleStar = { starred++ },
                onFill = { filled++ },
            )
            TypedHistoryRow(
                rec = recent,
                language = "en",
                palette = palette,
                reducedMotion = true,
                showTopHairline = true,
                onOpen = { historyOpened++ },
                onRemove = { historyRemoved++ },
                onFill = { historyFilled++ },
            )
            SearchActionRow(
                badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOKMARK),
                title = "Bern → Zürich HB",
                subtitle = "Mon 16 Dec · 12:00 – 12:56",
                palette = palette,
                reducedMotion = true,
                showTopHairline = true,
                onClick = { actionOpened++ },
                trailing = {
                    Box(
                        modifier =
                            Modifier.size(44.dp)
                                .clickable(role = Role.Button, onClick = { actionTrailing++ })
                                .semantics { contentDescription = "Remove from saved journeys" },
                    )
                },
            )
        }

        assertNoNestedClickables()

        // Station primary row merges only station text (not Departures, Save or Fill).
        val stationPrimary = ui.onAllNodesWithText("Bern")[0].fetchSemanticsNode()
        val stationTexts = stationPrimary.config.getOrNull(SemanticsProperties.Text)?.map { it.text }.orEmpty()
        assertEquals(listOf("Bern", "Train, Tram · 240 m"), stationTexts)

        // Independent activation of every sibling action.
        ui.onAllNodesWithText("Bern")[0].performClick()
        assertEquals(1, selected)
        assertEquals(0, departures)

        ui.onNodeWithText("Departures").performClick()
        assertEquals(1, departures)
        assertEquals(1, selected)

        ui.onNodeWithContentDescription("Save this place").performClick()
        assertEquals(1, starred)
        assertEquals(1, selected)

        ui.onAllNodesWithText("Bern")[1].performClick()
        assertEquals(1, historyOpened)

        ui.onNodeWithContentDescription("Remove from history").performClick()
        assertEquals(1, historyRemoved)
        assertEquals(1, historyOpened)

        val fillNodes = ui.onAllNodesWithContentDescription("Fill in the search box")
        fillNodes.assertCountEquals(2)
        fillNodes[0].performClick()
        fillNodes[1].performClick()
        assertEquals(1, filled)
        assertEquals(1, historyFilled)
        assertEquals(1, selected)
        assertEquals(1, historyOpened)

        ui.onAllNodesWithText("Bern → Zürich HB")[0].performClick()
        assertEquals(1, actionOpened)
        assertEquals(0, actionTrailing)

        ui.onNodeWithContentDescription("Remove from saved journeys").performClick()
        assertEquals(1, actionTrailing)
        assertEquals(1, actionOpened)
    }

    @Test
    fun categorySheetAreaActionAndSavedAndQueryActionsRemainResponsiveAt411dp() {
        val longTitle = "Administrations communales et services de la migration"
        val longFav =
            SavedPlace(
                "fav1",
                Place.newBuilder().setId("poi:f1").setName("Office").setPos(coord(46.52, 6.63)).build(),
                "fav",
                longTitle,
                1_000L,
            )
        var areaTapped = 0
        var closed = 0
        var savedTapped = 0
        var clearTapped = 0
        var backTapped = 0
        var pinTapped = 0
        var tripTapped = 0

        show {
            val focus = remember { FocusRequester() }
            val list = rememberLazyListState()
            SearchHeaderBar(
                text = TextFieldValue("wc", TextRange(2)),
                onTextChange = {},
                placeholder = "Search places",
                search = Panel.Search(start = false, role = null),
                hasOrigin = false,
                hasDestination = false,
                busy = false,
                palette = palette,
                reducedMotion = true,
                focusRequester = focus,
                onBack = { backTapped++ },
                onPinTap = { pinTapped++ },
                onClear = { clearTapped++ },
                onTripAction = { tripTapped++ },
                onEnter = {},
            )
            SavedChipsStrip(
                start = false,
                places = listOf(longFav),
                palette = palette,
                reducedMotion = true,
                onLocateStart = {},
                onOnboard = {},
                onRoleTap = { _, _ -> },
                onFavoriteTap = { savedTapped++ },
                onOpenSaved = {},
            )
            CategoryPlaceSheet(
                category = Category(longTitle, emptyList(), emptyList()),
                results = SearchResults(emptyList()),
                rows = emptyList(),
                busy = false,
                list = list,
                palette = palette,
                reducedMotion = true,
                pickingRole = false,
                announcement = "",
                onSearchArea = { areaTapped++ },
                onRetry = {},
                onClose = { closed++ },
                onSelectPlace = {},
            )
        }

        assertNoNestedClickables()
        // Category sheet heading gets full width beside Close so long French label does not clip.
        val headingNode = ui.onNode(hasText(longTitle) and isHeading(), useUnmergedTree = true).fetchSemanticsNode()
        val layouts = mutableListOf<TextLayoutResult>()
        assertTrue(headingNode.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(layouts) == true)
        assertFalse("CategoryPlaceSheet heading must not clip on 411dp", layouts.first().hasVisualOverflow)

        ui.onNodeWithText("Search this area").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Close").performClick()
        ui.onNodeWithContentDescription("Clear").performClick()
        ui.onNodeWithContentDescription("Back").performClick()
        ui.onNodeWithContentDescription("Choose on map").performClick()
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        ui.onNode(hasText(longTitle) and hasClickAction()).performClick()

        assertEquals(1, areaTapped)
        assertEquals(1, closed)
        assertEquals(1, clearTapped)
        assertEquals(1, backTapped)
        assertEquals(1, pinTapped)
        assertEquals(1, tripTapped)
        assertEquals(1, savedTapped)
    }
}
