package app.omniroute.santiago.search

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.glass.GlassHost
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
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
class SearchPhonePolishTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val lightPalette = searchPalette(dark = false)
    private val darkPalette = searchPalette(dark = true)

    private fun show(
        layoutDirection: LayoutDirection = LayoutDirection.Ltr,
        fontScale: Float = 1f,
        dark: Boolean = false,
        glass: Boolean = false,
        withGlassHost: Boolean = false,
        content: @Composable () -> Unit,
    ) {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            val baseDensity = LocalDensity.current
            val inner: @Composable () -> Unit = {
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalLayoutDirection provides layoutDirection,
                    LocalDensity provides Density(baseDensity.density, fontScale = fontScale),
                    LocalReducedMotion provides true,
                    LocalLiquidGlassEnabled provides glass,
                ) {
                    MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme()) {
                        Column(Modifier.fillMaxWidth()) { content() }
                    }
                }
            }
            if (withGlassHost) GlassHost(inner) else inner()
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun place(id: String, name: String, lat: Double = 46.9488, lon: Double = 7.4391): Place =
        Place.newBuilder().setId(id).setName(name).setKind(PlaceKind.PLACE_KIND_STATION).setPos(coord(lat, lon)).build()

    private fun favorites(count: Int, singleLabel: String? = null): List<SavedPlace> =
        (1..count).map { i ->
            val label = if (count == 1 && singleLabel != null) singleLabel else "Favorite $i"
            SavedPlace(
                id = "fav$i",
                place =
                    Place.newBuilder()
                        .setId("poi:f$i")
                        .setName(label)
                        .setKind(PlaceKind.PLACE_KIND_POI)
                        .setPos(coord(46.94 + i * 0.001, 7.44 + i * 0.001))
                        .build(),
                role = "fav",
                name = label,
                time = 1_000L + i,
            )
        }

    private fun nodeLabel(node: SemanticsNode): String {
        val text = node.config.getOrNull(SemanticsProperties.Text)?.joinToString(" | ") { it.text }.orEmpty()
        val desc = node.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" | ").orEmpty()
        return listOf(text, desc).filter { it.isNotEmpty() }.joinToString(" / ")
    }

    private fun assertNoNestedClickables() {
        val clickableNodes =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        val ids = clickableNodes.map { it.id }.toSet()
        for (node in clickableNodes) {
            var parent = node.parent
            while (parent != null) {
                assertFalse(
                    "Nested clickable ${nodeLabel(node)} inside ${nodeLabel(parent)}",
                    parent.id in ids,
                )
                parent = parent.parent
            }
        }
    }

    private fun assertAllClickablesAtLeast48dp() {
        val density = host.get().resources.displayMetrics.density
        val minPx = 47.5f * density
        val clickables =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        assertTrue(clickables.isNotEmpty())
        for (node in clickables) {
            assertTrue(
                "Target ${nodeLabel(node)} height ${node.size.height / density}dp < 48dp",
                node.size.height >= minPx,
            )
            assertTrue(
                "Target ${nodeLabel(node)} width ${node.size.width / density}dp < 48dp",
                node.size.width >= minPx,
            )
        }
    }

    @Test
    fun normal411dpEmptySearchWithOneFavoritePacksSavedAndBernIntoTwoRows() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        val model = Planner(activity.application)
        val bern = place("st:8507000", "Bern")
        val zurich = place("st:8503000", "Zürich HB", 47.3779, 8.5402)
        model.library.savePlace(bern, "fav", "Bern")
        model.library.remember(zurich)
        model.search(start = false)
        val search = model.panel as Panel.Search

        activity.setContent {
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides true,
                LocalLiquidGlassEnabled provides false,
            ) {
                MaterialTheme(colorScheme = darkColorScheme()) {
                    Box(Modifier.fillMaxSize()) {
                        SearchScreen(model = model, search = search, modifier = Modifier.fillMaxSize())
                    }
                }
            }
        }
        ui.waitForIdle()

        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        val density = activity.resources.displayMetrics.density
        val departuresBounds = ui.onNodeWithText("Departures").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val setHomeBounds = ui.onNodeWithText("Set home").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val setWorkBounds = ui.onNodeWithText("Set work").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val savedBounds = ui.onNodeWithText("Saved").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val bernBounds = ui.onNodeWithText("Bern").assertIsDisplayed().fetchSemanticsNode().boundsInRoot

        // Row 1 holds Departures, Set home, Set work on one line.
        assertTrue(
            "Departures and Set home should share row 1 ($departuresBounds vs $setHomeBounds)",
            abs(departuresBounds.center.y - setHomeBounds.center.y) <= 4f * density,
        )
        assertTrue(
            "Departures and Set work should share row 1 ($departuresBounds vs $setWorkBounds)",
            abs(departuresBounds.center.y - setWorkBounds.center.y) <= 4f * density,
        )

        // Row 2 packs Saved 1 and starred Bern onto the same line instead of two isolated rows.
        assertTrue(
            "Saved and Bern should share row 2 ($savedBounds vs $bernBounds)",
            abs(savedBounds.center.y - bernBounds.center.y) <= 4f * density,
        )
        assertTrue(
            "Saved + Bern row should sit directly below row 1",
            savedBounds.top >= departuresBounds.bottom - 2f * density,
        )
        assertTrue(
            "Saved should sit to the start side of Bern in LTR",
            savedBounds.right <= bernBounds.left + 2f * density,
        )
        val twoRowSpanDp = (max(savedBounds.bottom, bernBounds.bottom) - departuresBounds.top) / density
        assertTrue("2-row shortcut strip should stay <= 104dp, was ${twoRowSpanDp}dp", twoRowSpanDp <= 104f)

        // Only the header pin offers Choose on map (no duplicate chip in the strip).
        ui.onAllNodesWithText("Choose on map").assertCountEquals(0)
        ui.onAllNodesWithContentDescription("Choose on map").assertCountEquals(1)
        ui.onNodeWithText("1").assertIsDisplayed()

        // Recent row stays visible and immediate-delete + Undo remain intact.
        ui.onNodeWithText("Zürich HB").assertIsDisplayed()
        ui.onNodeWithContentDescription("Remove from history").performClick()
        ui.waitForIdle()
        ui.onAllNodesWithText("Zürich HB").assertCountEquals(0)
        ui.onNodeWithText("Undo").assertIsDisplayed().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Zürich HB").assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun compact360dpWithManyFavoritesKeepsSavedPinnedAndReachableInDestinationAndOriginModes() {
        var savedTaps = 0
        var lastFavorite = ""
        var departuresTaps = 0
        var locateTaps = 0
        var onboardTaps = 0
        var startMode by mutableStateOf(false)

        show {
            Box(Modifier.width(336.dp).testTag("strip")) {
                SavedChipsStrip(
                    start = startMode,
                    places = favorites(15),
                    palette = lightPalette,
                    reducedMotion = true,
                    onLocateStart = { locateTaps++ },
                    onOnboard = { onboardTaps++ },
                    onRoleTap = { _, _ -> },
                    onFavoriteTap = { lastFavorite = it.id },
                    onOpenSaved = { savedTaps++ },
                    onDepartures = if (!startMode) ({ departuresTaps++ }) else null,
                    tripsCount = 2,
                )
            }
        }

        val density = host.get().resources.displayMetrics.density
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        // Destination mode at 360dp inner width: Saved and Favorite 1 share the same row.
        val destHeightDp = ui.onNodeWithTag("strip").fetchSemanticsNode().boundsInRoot.height / density
        assertTrue("Destination strip at 360dp is ${destHeightDp}dp (> 160dp)", destHeightDp <= 160f)
        val savedBounds = ui.onNodeWithText("Saved").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val fav1Bounds = ui.onNodeWithText("Favorite 1").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Saved and Favorite 1 should share one row at 360dp ($savedBounds vs $fav1Bounds)",
            abs(savedBounds.center.y - fav1Bounds.center.y) <= 4f * density,
        )

        ui.onNodeWithText("Departures").assertIsDisplayed().performClick()
        // Scroll all the way to the 15th favorite; Saved stays pinned and one tap without scrolling back.
        ui.onNodeWithText("Favorite 15").performScrollTo().assertIsDisplayed().performClick()
        ui.onNodeWithText("Saved").assertIsDisplayed().performClick()
        assertEquals(1, departuresTaps)
        assertEquals("fav15", lastFavorite)
        assertEquals(1, savedTaps)

        // Switch to origin mode: Your location & Already on board stay prominent, strip stays <= 200dp.
        ui.runOnIdle { startMode = true }
        ui.waitForIdle()
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        val originHeightDp = ui.onNodeWithTag("strip").fetchSemanticsNode().boundsInRoot.height / density
        assertTrue("Origin strip at 360dp is ${originHeightDp}dp (> 200dp)", originHeightDp <= 200f)
        ui.onNodeWithText("Your location").assertIsDisplayed().performClick()
        ui.onNodeWithText("Already on board?").assertIsDisplayed().performClick()
        ui.onNodeWithText("Favorite 15").performScrollTo().assertIsDisplayed().performClick()
        ui.onNodeWithText("Saved").assertIsDisplayed().performClick()

        assertEquals(1, locateTaps)
        assertEquals(1, onboardTaps)
        assertEquals(2, savedTaps)
    }

    @Test
    fun rtl411dpPinsSavedAtStartEdgeBesideFavoritesAndReachesLastFavorite() {
        var savedTaps = 0
        var picked = ""

        show(layoutDirection = LayoutDirection.Rtl) {
            Box(Modifier.width(387.dp)) {
                SavedChipsStrip(
                    start = false,
                    places = favorites(10),
                    palette = darkPalette,
                    reducedMotion = true,
                    onLocateStart = {},
                    onOnboard = {},
                    onRoleTap = { _, _ -> },
                    onFavoriteTap = { picked = it.id },
                    onOpenSaved = { savedTaps++ },
                    onDepartures = {},
                )
            }
        }

        val density = host.get().resources.displayMetrics.density
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        val savedBounds = ui.onNodeWithText("Saved").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val fav1Bounds = ui.onNodeWithText("Favorite 1").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "RTL Saved and Favorite 1 should share one row ($savedBounds vs $fav1Bounds)",
            abs(savedBounds.center.y - fav1Bounds.center.y) <= 4f * density,
        )
        assertTrue(
            "RTL Saved (${savedBounds.left}) should sit on the right/start side of Favorite 1 (${fav1Bounds.right})",
            savedBounds.left >= fav1Bounds.right - 2f * density,
        )

        ui.onNodeWithText("Favorite 10").performScrollTo().assertIsDisplayed().performClick()
        ui.onNodeWithText("Saved").assertIsDisplayed().performClick()
        assertEquals("fav10", picked)
        assertEquals(1, savedTaps)
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun largeFontAt360dpFallsBackToFullWidthRowsWithoutSqueezing48dpTargets() {
        assertFalse(shouldPairSavedWithFavorites(hasFavorites = true, availableWidthDp = 336f, fontScale = 1.6f))
        assertFalse(shouldPairSavedWithFavorites(hasFavorites = false, availableWidthDp = 411f, fontScale = 1f))
        assertTrue(shouldPairSavedWithFavorites(hasFavorites = true, availableWidthDp = 387f, fontScale = 1f))
        assertTrue(shouldPairSavedWithFavorites(hasFavorites = true, availableWidthDp = 336f, fontScale = 1f))

        var savedTaps = 0
        var picked = ""

        show(fontScale = 1.6f) {
            Box(Modifier.width(336.dp)) {
                SavedChipsStrip(
                    start = false,
                    places = favorites(8),
                    palette = lightPalette,
                    reducedMotion = true,
                    onLocateStart = {},
                    onOnboard = {},
                    onRoleTap = { _, _ -> },
                    onFavoriteTap = { picked = it.id },
                    onOpenSaved = { savedTaps++ },
                    onDepartures = {},
                )
            }
        }

        val density = host.get().resources.displayMetrics.density
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        val savedBounds = ui.onNodeWithText("Saved").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val fav1Bounds = ui.onNodeWithText("Favorite 1").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Large font at 360dp should place favorites on a full-width row below Saved ($savedBounds vs $fav1Bounds)",
            fav1Bounds.top >= savedBounds.bottom - 2f * density,
        )

        ui.onNodeWithText("Favorite 8").performScrollTo().assertIsDisplayed().performClick()
        ui.onNodeWithText("Saved").assertIsDisplayed().performClick()
        assertEquals("fav8", picked)
        assertEquals(1, savedTaps)
    }

    @Test
    fun liquidGlassHeaderKeepsOneGlassAndItsHeightWhileResultsOnlyGetGlassAsASmallRestingCard() {
        // Pure live-GL gating contract.
        assertFalse(
            searchHeaderLiveBackdrop(
                glassEnabled = false,
                activeSearchPanel = true,
                terrainOpen = false,
                settled = true,
            ),
        )
        assertFalse(
            searchHeaderLiveBackdrop(
                glassEnabled = true,
                activeSearchPanel = false,
                terrainOpen = false,
                settled = true,
            ),
        )
        assertFalse(
            searchHeaderLiveBackdrop(glassEnabled = true, activeSearchPanel = true, terrainOpen = true, settled = true),
        )
        assertFalse(
            searchHeaderLiveBackdrop(
                glassEnabled = true,
                activeSearchPanel = true,
                terrainOpen = false,
                settled = false,
            ),
        )
        assertTrue(
            searchHeaderLiveBackdrop(
                glassEnabled = true,
                activeSearchPanel = true,
                terrainOpen = false,
                settled = true,
            ),
        )
        assertTrue(searchPaneLiveBackdrop(headerLive = true, resting = true, compact = true))
        assertFalse(searchPaneLiveBackdrop(headerLive = false, resting = true, compact = true))
        assertFalse(
            "Results that change with every key stay frosted",
            searchPaneLiveBackdrop(headerLive = true, resting = false, compact = true),
        )
        assertFalse(
            "A tall pane must not blur most of the screen",
            searchPaneLiveBackdrop(headerLive = true, resting = true, compact = false),
        )
        assertTrue(searchPaneCompact(before = false, paneArea = 44f, windowArea = 100f))
        assertFalse(searchPaneCompact(before = false, paneArea = 48f, windowArea = 100f))
        assertTrue(
            "A pane near the limit keeps what it has",
            searchPaneCompact(before = true, paneArea = 48f, windowArea = 100f),
        )
        assertFalse(searchPaneCompact(before = true, paneArea = 55f, windowArea = 100f))
        assertFalse(searchPaneCompact(before = true, paneArea = 0f, windowArea = 0f))

        // Consistent ink contrast over worst-case dark glass (#555555) and Pill/Card fallbacks on white.
        val glassPalette = liquidGlassSearchPalette(lightPalette)
        assertTrue(glassPalette.dark)
        val worstGlass = Color(0xFF555555)
        assertTrue(contrastRatio(glassPalette.barText, worstGlass) >= 7.0)
        assertTrue(contrastRatio(composite(glassPalette.barSecondary, 1f, worstGlass), worstGlass) >= 4.75)
        assertTrue(contrastRatio(glassPalette.accentInk, worstGlass) >= 4.5)
        val pillSpec = LiquidGlassTokens.specFor(GlassKind.PILL)
        val pillTop =
            composite(
                pillSpec.tintColor,
                pillSpec.tintTopAlpha,
                composite(pillSpec.baseColor, pillSpec.fallbackAlpha, Color.White),
            )
        assertTrue(contrastRatio(glassPalette.barText, pillTop) >= 9.0)
        val cardSpec = LiquidGlassTokens.specFor(GlassKind.CARD)
        val cardTop =
            composite(
                cardSpec.tintColor,
                cardSpec.tintTopAlpha,
                composite(cardSpec.baseColor, cardSpec.fallbackAlpha, Color.White),
            )
        assertTrue(contrastRatio(glassPalette.barText, cardTop) >= 9.0)

        // Live GlassRegistry test with real SearchScreen.
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        val model = Planner(activity.application)
        model.library.savePlace(place("st:8507000", "Bern"), "fav", "Bern")
        model.search(start = false)
        val search = model.panel as Panel.Search
        var glassEnabled by mutableStateOf(true)
        var capturedRegistry: GlassRegistry? = null

        activity.setContent {
            GlassHost {
                capturedRegistry = LocalGlassRegistry.current
                CompositionLocalProvider(
                    LocalInspectionMode provides true,
                    LocalReducedMotion provides true,
                    LocalLiquidGlassEnabled provides glassEnabled,
                ) {
                    MaterialTheme(colorScheme = darkColorScheme()) {
                        Box(Modifier.fillMaxSize()) {
                            SearchScreen(model = model, search = search, modifier = Modifier.fillMaxSize())
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val registry = requireNotNull(capturedRegistry)
        val density = activity.resources.displayMetrics.density
        fun headers() = registry.registered.filter { it.kind == GlassKind.PILL }
        fun panes() = registry.registered.filter { it.kind == GlassKind.CARD }
        fun headerBounds() =
            ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        fun paneShare(): Float {
            val pane =
                ui.onNodeWithTag(SEARCH_RESULTS_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
            val root = ui.onRoot().fetchSemanticsNode().boundsInRoot
            return pane.width * pane.height / (root.width * root.height)
        }

        // The header is one piece of glass. The empty search's card has some, too, as long as it is small.
        val header = headers().single()
        assertEquals("Pane covers ${paneShare()} of the window", if (paneShare() <= 0.45f) 1 else 0, panes().size)
        val emptyBounds = headerBounds()
        assertTrue(
            "A single row keeps capsule height, was ${emptyBounds.height / density}dp",
            emptyBounds.height / density <= 56f,
        )
        ui.onNodeWithTag(SEARCH_RESULTS_SURFACE_TAG, useUnmergedTree = true).assertIsDisplayed()
        ui.onNode(hasSetTextAction()).assertIsDisplayed()
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        // Typing changes neither the header's rows nor its glass, and the changing results have none.
        ui.onNode(hasSetTextAction()).performTextInput("Bern")
        ui.waitForIdle()
        assertSame(header, headers().single())
        assertEquals("The first letter must not move the header", emptyBounds, headerBounds())
        assertEquals(0, panes().size)
        ui.onNode(hasSetTextAction()).assertIsFocused()
        ui.onAllNodesWithContentDescription("Choose on map").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Choose where the trip starts").assertCountEquals(1)
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()

        ui.onNodeWithContentDescription("Clear").performClick()
        ui.waitForIdle()
        assertSame(header, headers().single())
        assertEquals("Clearing must not move the header", emptyBounds, headerBounds())
        ui.onNode(hasSetTextAction()).assertIsFocused()

        // Exiting Search immediately unregisters live GL so restored map controls underneath never bleed through.
        ui.runOnIdle { model.back() }
        ui.waitForIdle()
        assertEquals(0, registry.registered.size)

        // Re-entering Search takes its glass again; opening 3D terrain drops it immediately.
        ui.runOnIdle { model.search(start = false) }
        ui.waitForIdle()
        assertEquals(1, headers().size)
        ui.runOnIdle { model.terrainOpen = true }
        ui.waitForIdle()
        assertEquals(0, registry.registered.size)
        ui.runOnIdle { model.terrainOpen = false }
        ui.waitForIdle()
        assertEquals(1, headers().size)

        // Turning Liquid Glass off unregisters completely (ordinary theme has zero GL cost).
        ui.runOnIdle { glassEnabled = false }
        ui.waitForIdle()
        assertEquals(0, registry.registered.size)
    }

    @Test
    fun searchHeaderRowsDependOnWidthAndTextSizeOnly() {
        // One row on ordinary phones (header = screen less 24dp), also with somewhat larger text on a wide one.
        assertFalse(searchHeaderStacked(availableWidthDp = 336f, fontScale = 1f, role = null))
        assertFalse(searchHeaderStacked(availableWidthDp = 336f, fontScale = 0.85f, role = null))
        assertFalse(searchHeaderStacked(availableWidthDp = 387f, fontScale = 1f, role = null))
        assertFalse(searchHeaderStacked(availableWidthDp = 387f, fontScale = 1.3f, role = null))
        assertFalse(searchHeaderStacked(availableWidthDp = 560f, fontScale = 2f, role = null))
        // Two where the field would get too short for a place name.
        assertTrue(searchHeaderStacked(availableWidthDp = 296f, fontScale = 1f, role = null))
        assertTrue(searchHeaderStacked(availableWidthDp = 336f, fontScale = 1.35f, role = null))
        assertTrue(searchHeaderStacked(availableWidthDp = 387f, fontScale = 2f, role = null))
        // Picking a home or workplace has no pin and no trip action to make room for.
        assertFalse(searchHeaderStacked(availableWidthDp = 296f, fontScale = 2f, role = "home"))
    }

    @Test
    @Config(qualifiers = "w500dp-h892dp-mdpi")
    fun searchHeaderBarKeepsFocusGlassAndHeightWhateverIsTypedAcrossWidthsAndRoles() {
        var text by mutableStateOf(TextFieldValue("", TextRange(0)))
        var headerWidth by mutableStateOf(387.dp)
        var role by mutableStateOf<String?>(null)
        var glassEnabled by mutableStateOf(true)
        var light by mutableStateOf(false)
        var capturedRegistry: GlassRegistry? = null

        show(dark = true, glass = true, withGlassHost = true) {
            capturedRegistry = LocalGlassRegistry.current
            CompositionLocalProvider(LocalLiquidGlassEnabled provides glassEnabled, LocalGlassLight provides light) {
                val focus = remember { FocusRequester() }
                Box(Modifier.width(headerWidth)) {
                    SearchHeaderBar(
                        text = text,
                        onTextChange = { text = it },
                        placeholder = "Search places",
                        search = Panel.Search(start = false, role = role),
                        hasOrigin = false,
                        hasDestination = false,
                        busy = false,
                        palette = darkPalette,
                        reducedMotion = true,
                        focusRequester = focus,
                        onBack = {},
                        onPinTap = {},
                        onClear = { text = TextFieldValue("", TextRange(0)) },
                        onTripAction = {},
                        onEnter = {},
                    )
                }
            }
        }

        val registry = requireNotNull(capturedRegistry)
        val entry = registry.registered.single()
        assertEquals(GlassKind.PILL, entry.kind)
        fun height(): Float =
            ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true)
                .fetchSemanticsNode()
                .boundsInRoot
                .height / host.get().resources.displayMetrics.density
        fun check(expected: Float, where: String) {
            ui.waitForIdle()
            assertSame("$where: the header must keep its glass", entry, registry.registered.single())
            assertEquals("$where: the kind must not change, it would blink", GlassKind.PILL, entry.kind)
            assertEquals(where, expected, height(), 0.5f)
            assertNoNestedClickables()
            assertAllClickablesAtLeast48dp()
        }

        val single = height()
        assertTrue("One row, was ${single}dp", single <= 56f)
        ui.onNode(hasSetTextAction()).performTextInput("Bern")
        check(single, "typed at 387dp")
        ui.onNode(hasSetTextAction()).assertIsFocused()

        // A narrow header has two rows, with and without text.
        ui.runOnIdle { headerWidth = 296.dp }
        ui.waitForIdle()
        val stacked = height()
        assertTrue("A second row for the pin and the trip, was ${stacked}dp", stacked > single + 40f)
        check(stacked, "typed at 296dp")
        ui.onNodeWithContentDescription("Clear").performClick()
        check(stacked, "cleared at 296dp")
        ui.onNodeWithContentDescription("Choose on map").assertIsDisplayed()
        ui.onNodeWithContentDescription("Choose where the trip starts").assertIsDisplayed()
        ui.onNode(hasSetTextAction()).assertIsFocused()

        // Neither the tone of the glass nor a role costs the field its focus.
        ui.runOnIdle { light = true }
        check(stacked, "light glass")
        ui.runOnIdle { role = "home" }
        check(single, "picking a home at 296dp")
        ui.onNode(hasSetTextAction()).assertIsFocused()

        // Off-mode unregisters completely.
        ui.runOnIdle { glassEnabled = false }
        ui.waitForIdle()
        assertTrue(registry.registered.isEmpty())
        assertEquals("Without glass", single, height(), 0.5f)
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun largeTextHasBothRowsBeforeAndAfterTheFirstLetter() {
        var text by mutableStateOf(TextFieldValue("", TextRange(0)))
        show(fontScale = 1.35f) {
            val focus = remember { FocusRequester() }
            Box(Modifier.width(336.dp)) {
                SearchHeaderBar(
                    text = text,
                    onTextChange = { text = it },
                    placeholder = "Search places",
                    search = Panel.Search(start = false, role = null),
                    hasOrigin = false,
                    hasDestination = false,
                    busy = false,
                    palette = lightPalette,
                    reducedMotion = true,
                    focusRequester = focus,
                    onBack = {},
                    onPinTap = {},
                    onClear = {},
                    onTripAction = {},
                    onEnter = {},
                )
            }
        }
        fun bounds() =
            ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val before = bounds()
        assertTrue("Large text needs the second row from the start, was ${before.height}", before.height > 90f)
        ui.onNode(hasSetTextAction()).performTextInput("B")
        ui.waitForIdle()
        assertEquals(before, bounds())
        assertAllClickablesAtLeast48dp()
    }

    @Test
    fun liquidGlassHeaderWorksInUnsafeNoHostFallbackAcrossLightAndDarkThemes() {
        var darkTheme by mutableStateOf(false)
        var backTaps = 0
        var pinTaps = 0
        var clearTaps = 0
        var tripTaps = 0

        show(dark = false, glass = true, withGlassHost = false) {
            MaterialTheme(colorScheme = if (darkTheme) darkColorScheme() else lightColorScheme()) {
                val focus = remember { FocusRequester() }
                SearchHeaderBar(
                    text = TextFieldValue("Bern", TextRange(4)),
                    onTextChange = {},
                    placeholder = "Search places",
                    search = Panel.Search(start = false, role = null),
                    hasOrigin = false,
                    hasDestination = false,
                    busy = false,
                    palette = if (darkTheme) darkPalette else lightPalette,
                    reducedMotion = true,
                    focusRequester = focus,
                    onBack = { backTaps++ },
                    onPinTap = { pinTaps++ },
                    onClear = { clearTaps++ },
                    onTripAction = { tripTaps++ },
                    onEnter = {},
                    liveBackdrop = false,
                    opaqueBackdrop = true,
                )
            }
        }

        assertNotNull(ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode())
        assertNoNestedClickables()
        assertAllClickablesAtLeast48dp()
        ui.onNode(hasSetTextAction()).assertIsDisplayed()
        ui.onNodeWithContentDescription("Back").performClick()
        ui.onNodeWithContentDescription("Choose on map").performClick()
        ui.onNodeWithContentDescription("Clear").performClick()
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        assertEquals(1, backTaps)
        assertEquals(1, pinTaps)
        assertEquals(1, clearTaps)
        assertEquals(1, tripTaps)

        // Switching to dark theme keeps the same consistent fallback header interactive.
        ui.runOnIdle { darkTheme = true }
        ui.waitForIdle()
        ui.onNodeWithTag(SEARCH_HEADER_SURFACE_TAG, useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithContentDescription("Back").performClick()
        assertEquals(2, backTaps)
    }

    private fun composite(fg: Color, alphaScale: Float, bg: Color): Color {
        val a = (fg.alpha * alphaScale).coerceIn(0f, 1f)
        val inv = 1f - a
        return Color(
            red = fg.red * a + bg.red * inv,
            green = fg.green * a + bg.green * inv,
            blue = fg.blue * a + bg.blue * inv,
            alpha = 1f,
        )
    }

    private fun relativeLuminance(c: Color): Double {
        fun lin(ch: Float): Double {
            val v = ch.toDouble()
            return if (v <= 0.03928) v / 12.92 else ((v + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * lin(c.red) + 0.7152 * lin(c.green) + 0.0722 * lin(c.blue)
    }

    private fun contrastRatio(a: Color, b: Color): Double {
        val l1 = relativeLuminance(a)
        val l2 = relativeLuminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
