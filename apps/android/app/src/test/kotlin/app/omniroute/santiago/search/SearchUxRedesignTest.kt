package app.omniroute.santiago.search

import android.content.Context
import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.R
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.ui.LocalReducedMotion
import java.time.LocalDateTime
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PoiInfo
import kante.v1.ShareEnd
import kante.v1.SharedJourney
import kante.v1.TimeMode
import kotlin.math.abs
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
class SearchUxRedesignTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val lightPalette = searchPalette(dark = false)
    private val darkPalette = searchPalette(dark = true)
    private val noon = LocalDateTime.of(2026, 12, 16, 12, 30)

    private fun show(
        layoutDirection: LayoutDirection = LayoutDirection.Ltr,
        fontScale: Float = 1f,
        content: @Composable () -> Unit,
    ) {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalLayoutDirection provides layoutDirection,
                LocalDensity provides Density(baseDensity.density, fontScale = fontScale),
                LocalReducedMotion provides true,
            ) {
                MaterialTheme {
                    Column(Modifier.fillMaxWidth()) { content() }
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun manyFavorites(count: Int): List<SavedPlace> =
        (1..count).map { i ->
            SavedPlace(
                id = "fav$i",
                place =
                    Place.newBuilder()
                        .setId("poi:f$i")
                        .setName("Place $i")
                        .setKind(PlaceKind.PLACE_KIND_POI)
                        .setPos(coord(46.94 + i * 0.001, 7.44 + i * 0.001))
                        .build(),
                role = "fav",
                name = "Favorite $i",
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

    @Test
    fun manyFavoritesKeepEverydayActionsOneTapAndFavoritesInOneScrollingRow() {
        var departures = 0
        var saved = 0
        var favorite = ""
        val places = manyFavorites(12)

        show {
            SavedChipsStrip(
                start = false,
                places = places,
                palette = lightPalette,
                reducedMotion = true,
                onLocateStart = {},
                onOnboard = {},
                onRoleTap = { _, _ -> },
                onFavoriteTap = { favorite = it.id },
                onOpenSaved = { saved++ },
                onDepartures = { departures++ },
                tripsCount = 4,
            )
        }

        assertNoNestedClickables()
        ui.onNodeWithText("Departures").assertIsDisplayed().performClick()
        ui.onNodeWithText("Set home").assertIsDisplayed()
        ui.onNodeWithText("Set work").assertIsDisplayed()
        ui.onNodeWithText("Saved").assertIsDisplayed().performClick()
        ui.onNodeWithText("16").assertIsDisplayed()
        // The search bar's pin is the one "Choose on map"; the strip does not repeat it.
        ui.onAllNodesWithText("Choose on map").assertCountEquals(0)
        ui.onAllNodesWithText("Show all").assertCountEquals(0)

        // Every favourite is reachable in one sideways-scrolling row.
        ui.onNodeWithText("Favorite 1").assertIsDisplayed()
        ui.onNodeWithText("Favorite 12").performScrollTo().assertIsDisplayed().performClick()

        assertEquals(1, departures)
        assertEquals(1, saved)
        assertEquals("fav12", favorite)
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun stripStaysCompactAt360dpSoARecentFitsAboveTheKeyboard() {
        show {
            Box(Modifier.testTag("strip")) {
                SavedChipsStrip(
                    start = true,
                    places = manyFavorites(30),
                    palette = lightPalette,
                    reducedMotion = true,
                    onLocateStart = {},
                    onOnboard = {},
                    onRoleTap = { _, _ -> },
                    onFavoriteTap = {},
                    onOpenSaved = {},
                    tripsCount = 2,
                )
            }
        }
        val height =
            ui.onNodeWithTag("strip").fetchSemanticsNode().boundsInRoot.height /
                host.get().resources.displayMetrics.density
        // ~350dp above a typical keyboard: the strip leaves room for the Recent header and one row.
        assertTrue("Strip is ${height}dp tall at 360dp", height <= 200f)
        ui.onNodeWithText("Your location").assertIsDisplayed()
        ui.onNodeWithText("Already on board?").assertIsDisplayed()
        ui.onNodeWithText("Set home").assertIsDisplayed()
        ui.onNodeWithText("Set work").assertIsDisplayed()
        ui.onNodeWithText("Saved").assertIsDisplayed()
        ui.onNodeWithText("Favorite 1").assertIsDisplayed()
    }

    @Test
    fun startModeShowsLocationAndOnboardProminentlyWithManyFavorites() {
        var located = 0
        var onboard = 0
        var saved = 0

        show {
            SavedChipsStrip(
                start = true,
                places = manyFavorites(10),
                palette = darkPalette,
                reducedMotion = true,
                onLocateStart = { located++ },
                onOnboard = { onboard++ },
                onRoleTap = { _, _ -> },
                onFavoriteTap = {},
                onOpenSaved = { saved++ },
                onDepartures = null,
            )
        }

        ui.onNodeWithText("Your location").assertIsDisplayed().performClick()
        ui.onNodeWithText("Already on board?").assertIsDisplayed().performClick()
        ui.onNodeWithText("Saved").assertIsDisplayed().performClick()

        assertEquals(1, located)
        assertEquals(1, onboard)
        assertEquals(1, saved)
    }

    @Test
    fun interactiveTargetsMeet48dpMinimumInHeaderAndRows() {
        val station =
            Place.newBuilder()
                .setId("st:8507000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .addModes(Mode.MODE_RAIL)
                .setDistM(180)
                .setPos(coord(46.9488, 7.4391))
                .build()
        val row = preparePlaceRows("res", listOf(station), emptyList(), "en", lightPalette, noon).single()
        val recent = Recent("r1", station, null, null, "", 1_000L, 1.0)

        show {
            val focus = remember { FocusRequester() }
            SearchHeaderBar(
                text = TextFieldValue("Bern", TextRange(4)),
                onTextChange = {},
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
            SavedChipsStrip(
                start = false,
                places = manyFavorites(1),
                palette = lightPalette,
                reducedMotion = true,
                onLocateStart = {},
                onOnboard = {},
                onRoleTap = { _, _ -> },
                onFavoriteTap = {},
                onOpenSaved = {},
                onDepartures = {},
            )
            TypedPlaceResultRow(
                row = row,
                palette = lightPalette,
                reducedMotion = true,
                showStar = true,
                showTopHairline = false,
                onSelect = {},
                onDepartures = {},
                onToggleStar = {},
                onFill = {},
            )
            TypedHistoryRow(
                rec = recent,
                language = "en",
                palette = lightPalette,
                reducedMotion = true,
                showTopHairline = true,
                onOpen = {},
                onRemove = {},
                onFill = {},
            )
        }

        val density = host.get().resources.displayMetrics.density
        val minPx = 47.5f * density
        val clickables =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        assertTrue(clickables.isNotEmpty())
        for (node in clickables) {
            assertTrue(
                "Target ${nodeLabel(node)} height ${node.boundsInRoot.height / density}dp < 48dp",
                node.boundsInRoot.height >= minPx,
            )
            assertTrue(
                "Target ${nodeLabel(node)} width ${node.boundsInRoot.width / density}dp < 48dp",
                node.boundsInRoot.width >= minPx,
            )
        }
    }

    @Test
    fun largeFontCompactStationRowStacksActionsAndStaysIndependentlyClickable() {
        val station =
            Place.newBuilder()
                .setId("st:8503000")
                .setName("Zürich, Bahnhofplatz/HB")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .addModes(Mode.MODE_RAIL)
                .addModes(Mode.MODE_TRAM)
                .setDistM(120)
                .setPos(coord(47.3779, 8.5402))
                .build()
        val row = preparePlaceRows("res", listOf(station), emptyList(), "en", lightPalette, noon).single()
        var selected = 0
        var departures = 0
        var starred = 0
        var filled = 0

        show(layoutDirection = LayoutDirection.Rtl, fontScale = 1.6f) {
            Column(Modifier.width(320.dp)) {
                TypedPlaceResultRow(
                    row = row,
                    palette = lightPalette,
                    reducedMotion = true,
                    showStar = true,
                    showTopHairline = false,
                    onSelect = { selected++ },
                    onDepartures = { departures++ },
                    onToggleStar = { starred++ },
                    onFill = { filled++ },
                )
            }
        }

        assertNoNestedClickables()
        ui.onNodeWithText("Zürich, Bahnhofplatz/HB").assertIsDisplayed().performClick()
        ui.onNodeWithText("Departures").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Save this place").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Fill in the search box").assertIsDisplayed().performClick()

        assertEquals(1, selected)
        assertEquals(1, departures)
        assertEquals(1, starred)
        assertEquals(1, filled)
    }

    @Test
    fun emptyCategorySheetOffersSingleAreaActionAndRetry() {
        var area = 0
        var retried = 0

        show {
            val list = rememberLazyListState()
            CategoryPlaceSheet(
                category = Category("Pharmacies", emptyList(), listOf("amenity:pharmacy")),
                results = SearchResults(emptyList()),
                rows = emptyList(),
                busy = false,
                list = list,
                palette = darkPalette,
                reducedMotion = true,
                pickingRole = false,
                announcement = "",
                onSearchArea = { area++ },
                onRetry = { retried++ },
                onClose = {},
                onSelectPlace = {},
            )
        }

        ui.onNodeWithText("Nothing found here.").assertIsDisplayed()
        ui.onNodeWithText("Search this area").assertIsDisplayed().performClick()
        ui.onNodeWithText("Retry").assertIsDisplayed().performClick()
        assertEquals(1, area)
        assertEquals(1, retried)
    }

    private fun topHalfInkMeanX(bitmap: Bitmap): Float {
        val margin = (bitmap.width / 12).coerceAtLeast(1)
        var sumX = 0f
        var count = 0
        for (y in margin until bitmap.height / 2) {
            for (x in margin until bitmap.width - margin) {
                val px = bitmap.getPixel(x, y)
                val alpha = android.graphics.Color.alpha(px)
                val r = android.graphics.Color.red(px)
                val g = android.graphics.Color.green(px)
                val b = android.graphics.Color.blue(px)
                if (alpha > 128 && r < 215 && g < 215 && b < 215) {
                    sumX += x
                    count++
                }
            }
        }
        assertTrue("Expected drawn icon pixels in top half (width=${bitmap.width}, height=${bitmap.height})", count > 0)
        return sumX / count
    }

    private fun savedTrip(from: String, to: String, dep: Int, rides: String): SharedJourney =
        SharedJourney.newBuilder()
            .setFrom(ShareEnd.newBuilder().setTitle(from).setPos(coord(46.9488, 7.4391)))
            .setTo(ShareEnd.newBuilder().setTitle(to).setPos(coord(47.3779, 8.5402)))
            .setMode(TimeMode.TIME_MODE_DEPART)
            .setAt(dep)
            .setRides(rides)
            .build()

    @Test
    @Config(qualifiers = "w360dp-h460dp-mdpi")
    fun emptySearchScreenShowsSavedJourneysAndARecentAboveKeyboardAt360dp() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        val model = Planner(activity.application)
        val bern =
            Place.newBuilder()
                .setId("st:8507000")
                .setName("Bern")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.9488, 7.4391))
                .build()
        val zurich =
            Place.newBuilder()
                .setId("st:8503000")
                .setName("Zürich HB")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(47.3779, 8.5402))
                .build()
        val olten =
            Place.newBuilder()
                .setId("st:8500218")
                .setName("Olten")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(47.3519, 7.9077))
                .build()
        model.library.savePlace(bern, "home")
        model.library.savePlace(zurich, "work")
        for (fav in manyFavorites(6)) {
            model.library.savePlace(fav.place, "fav", fav.name)
        }
        val now = (EngineClock.nowMs() / 1000L).toInt()
        assertTrue(
            model.library.saveTrip(
                savedTrip("Bern", "Zürich HB", now + 600, "train|20270115|1|4"),
                now + 600,
                now + 3600,
            ),
        )
        assertTrue(
            model.library.saveTrip(
                savedTrip("Bern", "Basel SBB", now + 1200, "train|20270115|2|5"),
                now + 1200,
                now + 4200,
            ),
        )
        assertTrue(
            model.library.saveTrip(
                savedTrip("Bern", "Genève", now + 1800, "train|20270115|3|6"),
                now + 1800,
                now + 5400,
            ),
        )
        model.library.remember(olten)

        activity.setContent {
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides true,
            ) {
                MaterialTheme {
                    Box(Modifier.fillMaxSize()) {
                        SearchScreen(
                            model = model,
                            search = Panel.Search(start = false, role = null),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        // Within a 360x460dp IME-open viewport, quick chips, Saved journeys, and at least one Recent stay visible.
        ui.onNodeWithText("Departures").assertIsDisplayed()
        ui.onNodeWithText("Home").assertIsDisplayed()
        ui.onNodeWithText("Work").assertIsDisplayed()
        ui.onNodeWithText("Saved").assertIsDisplayed()
        ui.onNodeWithText("Favorite 1").assertIsDisplayed()
        ui.onNodeWithText("Bern → Zürich HB").assertIsDisplayed()
        ui.onNodeWithText("Olten").assertIsDisplayed()

        // Immediate-delete and Undo remain intact on recents.
        ui.onNodeWithContentDescription("Remove from history").performClick()
        ui.waitForIdle()
        ui.onAllNodesWithText("Olten").assertCountEquals(0)
        ui.onNodeWithText("Removed from history").assertIsDisplayed()
        ui.onNodeWithText("Undo").assertIsDisplayed().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Olten").assertIsDisplayed()

        // Show all expands the remaining saved journeys (Nearby also exposes a scoped "Show all" above the fold).
        ui.onNode(hasText("Show all") and hasContentDescription("Saved journeys, Show all"))
            .assertIsDisplayed()
            .performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Bern → Basel SBB").assertIsDisplayed()
        ui.onNodeWithText("Show fewer").assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun searchHeaderBarPreventsFourActionSqueezeAt360dpWithoutLosingActions() {
        var back = 0
        var pin = 0
        var cleared = 0
        var trip = 0

        show(fontScale = 1.35f) {
            val focus = remember { FocusRequester() }
            Box(Modifier.width(336.dp)) {
                SearchHeaderBar(
                    text = TextFieldValue("Bern, Zytglogge", TextRange(15)),
                    onTextChange = {},
                    placeholder = "Search places",
                    search = Panel.Search(start = false, role = null),
                    hasOrigin = false,
                    hasDestination = false,
                    busy = false,
                    palette = lightPalette,
                    reducedMotion = true,
                    focusRequester = focus,
                    onBack = { back++ },
                    onPinTap = { pin++ },
                    onClear = { cleared++ },
                    onTripAction = { trip++ },
                    onEnter = {},
                )
            }
        }

        assertNoNestedClickables()
        val density = host.get().resources.displayMetrics.density
        val fieldWidthDp = ui.onNode(hasSetTextAction()).fetchSemanticsNode().boundsInRoot.width / density
        assertTrue("Query text field was squeezed to ${fieldWidthDp}dp at 360dp", fieldWidthDp >= 200f)

        val minPx = 47.5f * density
        val clickables =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        for (node in clickables) {
            assertTrue("${nodeLabel(node)} height < 48dp", node.boundsInRoot.height >= minPx)
            assertTrue("${nodeLabel(node)} width < 48dp", node.boundsInRoot.width >= minPx)
        }

        ui.onNodeWithContentDescription("Back").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Clear").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Choose on map").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("Choose where the trip starts").assertIsDisplayed().performClick()

        assertEquals(1, back)
        assertEquals(1, cleared)
        assertEquals(1, pin)
        assertEquals(1, trip)
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-xxhdpi")
    fun planTurnIconsMirrorInRtlForBothSearchHeaderAndChromeDrawable() {
        var dir by mutableStateOf(LayoutDirection.Ltr)
        show {
            CompositionLocalProvider(LocalLayoutDirection provides dir) {
                val focus = remember { FocusRequester() }
                SearchHeaderBar(
                    text = TextFieldValue("", TextRange(0)),
                    onTextChange = {},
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
                Box(Modifier.size(48.dp).background(Color.White).testTag("chrome-plan-icon")) {
                    Icon(
                        painter = painterResource(R.drawable.chrome_trip_plan),
                        contentDescription = null,
                        modifier = Modifier.size(48.dp),
                        tint = Color.Black,
                    )
                }
            }
        }

        val drawable = requireNotNull(ContextCompat.getDrawable(host.get(), R.drawable.chrome_trip_plan))
        assertTrue("chrome_trip_plan.xml must declare android:autoMirrored=true", drawable.isAutoMirrored)

        val ltrSearch =
            ui.onNodeWithContentDescription("Choose where the trip starts").captureToImage().asAndroidBitmap()
        val ltrChrome = ui.onNodeWithTag("chrome-plan-icon").captureToImage().asAndroidBitmap()

        ui.runOnIdle { dir = LayoutDirection.Rtl }
        ui.waitForIdle()

        val rtlSearch =
            ui.onNodeWithContentDescription("Choose where the trip starts").captureToImage().asAndroidBitmap()
        val rtlChrome = ui.onNodeWithTag("chrome-plan-icon").captureToImage().asAndroidBitmap()

        val ltrSearchMean = topHalfInkMeanX(ltrSearch)
        val rtlSearchMean = topHalfInkMeanX(rtlSearch)
        assertTrue(
            "SearchHeaderBar PLAN_TURN should point right in LTR ($ltrSearchMean vs ${ltrSearch.width / 2f})",
            ltrSearchMean > ltrSearch.width / 2f + 1f,
        )
        assertTrue(
            "SearchHeaderBar PLAN_TURN should mirror left in RTL ($rtlSearchMean vs ${rtlSearch.width / 2f})",
            rtlSearchMean < rtlSearch.width / 2f - 1f,
        )

        val ltrChromeMean = topHalfInkMeanX(ltrChrome)
        val rtlChromeMean = topHalfInkMeanX(rtlChrome)
        assertTrue(
            "chrome_trip_plan should point right in LTR ($ltrChromeMean vs ${ltrChrome.width / 2f})",
            ltrChromeMean > ltrChrome.width / 2f + 2f,
        )
        assertTrue(
            "chrome_trip_plan should mirror left in RTL ($rtlChromeMean vs ${rtlChrome.width / 2f})",
            rtlChromeMean < rtlChrome.width / 2f - 2f,
        )
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun largeFontCompactPoiStaysInlineAndStationActionsIndentToContent() {
        val poi =
            Place.newBuilder()
                .setId("poi:cafe-aare")
                .setName("Café Aare")
                .setCategory("Café")
                .setDetail("Café · Bahnhofplatz 1")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setInfo(PoiInfo.newBuilder().setOpeningHours("Mo-Su 07:00-20:00"))
                .setPos(coord(46.9489, 7.4396))
                .build()
        val station =
            Place.newBuilder()
                .setId("st:8507001")
                .setName("Bern, Zytglogge")
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .addModes(Mode.MODE_TRAM)
                .setDistM(20)
                .setPos(coord(46.9480, 7.4478))
                .build()
        val rows = preparePlaceRows("res", listOf(poi, station), emptyList(), "en", lightPalette, noon)

        show(fontScale = 1.35f) {
            Column(Modifier.width(336.dp)) {
                TypedPlaceResultRow(
                    row = rows[0],
                    palette = lightPalette,
                    reducedMotion = true,
                    showStar = true,
                    showTopHairline = false,
                    onSelect = {},
                    onDepartures = {},
                    onToggleStar = {},
                    onFill = {},
                )
                TypedPlaceResultRow(
                    row = rows[1],
                    palette = lightPalette,
                    reducedMotion = true,
                    showStar = true,
                    showTopHairline = true,
                    onSelect = {},
                    onDepartures = {},
                    onToggleStar = {},
                    onFill = {},
                )
            }
        }

        assertNoNestedClickables()
        val density = host.get().resources.displayMetrics.density
        val starNodes = ui.onAllNodesWithContentDescription("Save this place").fetchSemanticsNodes()
        val fillNodes = ui.onAllNodesWithContentDescription("Fill in the search box").fetchSemanticsNodes()
        assertEquals(2, starNodes.size)
        assertEquals(2, fillNodes.size)

        // POI keeps Star/Fill inline on the same row as the title instead of creating an orphan row.
        val poiPrimaryBounds = ui.onNodeWithText("Café Aare").fetchSemanticsNode().boundsInRoot
        val poiStarBounds = starNodes[0].boundsInRoot
        val poiFillBounds = fillNodes[0].boundsInRoot
        assertTrue(
            "POI Star ($poiStarBounds) should stay inline with primary row ($poiPrimaryBounds)",
            abs(poiStarBounds.center.y - poiPrimaryBounds.center.y) <= 4f * density,
        )
        assertTrue(
            "POI Fill ($poiFillBounds) should stay inline with primary row ($poiPrimaryBounds)",
            abs(poiFillBounds.center.y - poiPrimaryBounds.center.y) <= 4f * density,
        )

        // Station indents Departures to align with its title content edge and aligns Star/Fill on the same row.
        val stationTitleBounds =
            ui.onNodeWithText("Bern, Zytglogge", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val departuresBounds = ui.onNodeWithText("Departures").fetchSemanticsNode().boundsInRoot
        val stationStarBounds = starNodes[1].boundsInRoot
        val stationFillBounds = fillNodes[1].boundsInRoot

        assertTrue(
            "Station Departures left (${departuresBounds.left / density}dp) should indent to title (${stationTitleBounds.left / density}dp)",
            abs(departuresBounds.left - stationTitleBounds.left) <= 2f * density,
        )
        assertTrue(
            "Station Departures and Star should stay vertically aligned ($departuresBounds vs $stationStarBounds)",
            abs(departuresBounds.center.y - stationStarBounds.center.y) <= 2f * density,
        )
        assertTrue(
            "Station Star and Fill should stay vertically aligned ($stationStarBounds vs $stationFillBounds)",
            abs(stationStarBounds.center.y - stationFillBounds.center.y) <= 2f * density,
        )
        assertTrue(
            "Station Star should sit to the trailing side of Departures",
            departuresBounds.right <= stationStarBounds.left + 1f &&
                stationStarBounds.right <= stationFillBounds.left + 1f,
        )
    }
}
