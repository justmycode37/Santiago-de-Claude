package app.omniroute.santiago.community

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.isReducedMotion
import kante.v1.Place
import kante.v1.PoiInfo
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class CommunityUiTest {
    @get:Rule val ui = createEmptyComposeRule()

    private var host: ActivityController<ComponentActivity>? = null

    @After
    fun tearDown() {
        host?.pause()?.stop()?.destroy()
        host = null
    }

    private fun launch(content: @androidx.compose.runtime.Composable () -> Unit): ComponentActivity {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        activity.setContent(content = content)
        ui.waitForIdle()
        return activity
    }

    private fun sampleEvent(
        id: String = "speak-out-dinner",
        kind: EventKind = EventKind.FOOD,
        title: String = "Free dinner at Speak-Out",
        whenText: String = "Weekdays from 20:00",
    ) =
        CommunityEvent(
            id = id,
            kind = kind,
            title = title,
            lon = 8.544008,
            lat = 47.374928,
            city = "Zürich",
            venue = "Gassenküche Speak-Out, Häringstrasse 3",
            whenText = whenText,
            through = null,
            cost = "Free meal",
            attendance = "Drop in",
            about = "A warm meal is served from 20:00.",
            audience = "Open to everyone",
            tags = listOf("free-food"),
            url = "https://www.speakout-zueri.ch/besuchen",
            image = null,
            imageSource = null,
            areaOnly = false,
        )

    @Test
    fun webGlyphsColorsTransitionLogicAndFallbackCardMatchSpec() {
        for (path in CommunityGlyphs.allPaths) {
            assertFalse(PathParser().parsePathString(path).toNodes().isEmpty())
        }

        // Dark mode lifts navy #344D77 -> #4A6AA3 (index.html --navy)
        assertEquals(Color(0xFF344D77), communityAccent(0xFF344D77L, isDark = false))
        assertEquals(Color(0xFF4A6AA3), communityAccent(0xFF344D77L, isDark = true))
        assertEquals(Color(0xFFC55A82), communityAccent(0xFFC55A82L, isDark = true))

        val base = Color(0xFF344D77)
        assertEquals(lerp(Color(0xFF1C1C1E), base, 0.45f), eventCategoryInk(base, Color(0xFF1C1C1E)))
        assertEquals(lerp(Color.Black, base, 0.72f), eventHeroEndColor(base))
        assertEquals(lerp(Color.Black, base, 0.82f), pressedPrimaryColor(base))

        // Transition direction classification and reduced motion
        val ev1 = CommunitySheetView.EventView(sampleEvent("a"))
        val ev2 = CommunitySheetView.EventView(sampleEvent("b"))
        val place = CommunitySheetView.PlaceView(testPlace(placeId("toilets", 7.439, 46.948)))
        assertEquals(
            CommunityTransitionKind.EVENT_OPEN,
            communityTransitionKind(CommunitySheetView.ListView, ev1, false),
        )
        assertEquals(
            CommunityTransitionKind.EVENT_BACK,
            communityTransitionKind(ev1, CommunitySheetView.ListView, false),
        )
        assertEquals(CommunityTransitionKind.EVENT_SWITCH, communityTransitionKind(ev1, ev2, false))
        assertEquals(
            CommunityTransitionKind.PLACE_OPEN,
            communityTransitionKind(CommunitySheetView.ListView, place, false),
        )
        assertEquals(
            CommunityTransitionKind.PLACE_BACK,
            communityTransitionKind(place, CommunitySheetView.ListView, false),
        )
        assertEquals(CommunityTransitionKind.NONE, communityTransitionKind(CommunitySheetView.ListView, ev1, true))
        assertEquals(CommunityTransitionKind.NONE, communityTransitionKind(place, CommunitySheetView.ListView, true))

        // fallbackCard preserves exact place glyph, maps 24/7, extracts website host, and blocks non-http links
        val pin =
            Place.newBuilder()
                .setId(placeId("health", 7.441, 46.950))
                .setName("Inselspital")
                .setCategory("Hospital")
                .setIcon("hospital")
                .setPos(coord(46.950, 7.441))
                .setInfo(
                    PoiInfo.newBuilder()
                        .setOpeningHours("24/7")
                        .setPhone("+41 31 632 21 11")
                        .setWebsite("https://www.insel.ch/de")
                        .build(),
                )
                .build()
        val card = fallbackCard(pin)
        assertEquals("hospital", card.glyph)
        assertEquals(PlaceLine("Open", "Day and night", translate = true), card.lines.first { it.label == "Open" })
        assertEquals("insel.ch", card.lines.first { it.label == "Website" }.value)
        assertEquals("https://www.insel.ch/de", card.lines.first { it.label == "Website" }.link)

        val unsafePin = pin.toBuilder().setInfo(PoiInfo.newBuilder().setWebsite("javascript:alert(1)").build()).build()
        assertNull(fallbackCard(unsafePin).lines.first { it.label == "Website" }.link)
    }

    @Test
    fun eventDetailMatchesWebHierarchyPinnedBackAndSiblingSwitch() {
        val primary = sampleEvent("a", EventKind.FOOD, "Free dinner at Speak-Out")
        val sibling = sampleEvent("b", EventKind.COMMUNITY, "Evening meetup", "Fridays, 18:00")
        var selectedId: String? = null
        var backed = false
        var directed = false
        var openedUrl: String? = null

        launch {
            SantiagoTheme("en", dark = false) {
                EventDetail(
                    event = primary,
                    atPin = listOf(primary, sibling),
                    onSelect = { selectedId = it.id },
                    onBack = { backed = true },
                    onDirections = { directed = true },
                    onOpenUrl = { openedUrl = it },
                )
            }
        }

        ui.onNodeWithTag("community-event-detail").assertIsDisplayed()
        ui.onNodeWithText("COMMUNITY MEAL").assertIsDisplayed()
        val current = hasText("Free dinner at Speak-Out")
        // The title is both the page heading and the selected option at this pin.
        ui.onNode(current and SemanticsMatcher.keyIsDefined(SemanticsProperties.Heading)).assertIsDisplayed()
        ui.onNodeWithText("Gassenküche Speak-Out, Häringstrasse 3").assertIsDisplayed()
        ui.onNodeWithText("Who it’s for").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Events at this map pin").performScrollTo().assertIsDisplayed()
        ui.onNode(current and isSelected()).performScrollTo().assertIsDisplayed()

        ui.onNodeWithText("Evening meetup").performScrollTo().performClick()
        assertEquals("b", selectedId)

        ui.onNodeWithText("Organiser details").performScrollTo().performClick()
        assertEquals("https://www.speakout-zueri.ch/besuchen", openedUrl)

        ui.onNodeWithText("Directions").performScrollTo().performClick()
        assertTrue(directed)

        // Pinned Back FAB stays reachable even after scrolling down
        ui.onNodeWithTag("community-event-back").assertIsDisplayed().performClick()
        assertTrue(backed)
    }

    @Test
    fun placeDetailMatchesWebRowsFullRowLinksAndSwissGerman() {
        val card =
            PlaceCard(
                title = "Public toilet",
                subtitle = null,
                label = "Public toilet",
                group = "toilets",
                glyph = "wc",
                lon = 7.439,
                lat = 46.948,
                tags = listOf("Fee CHF 1.00", "Wheelchair toilet", "Eurokey"),
                lines =
                    listOf(
                        PlaceLine("Address", "Bahnhofplatz 1, 3011 Bern"),
                        PlaceLine("Opening hours", "Tu-Su 06:00-22:00"),
                        PlaceLine("Phone", "+41 31 123 45 67", "tel:+41311234567"),
                        PlaceLine("Website", "bern.ch", "https://www.bern.ch"),
                    ),
                source = "Stadt Bern",
            )
        var backed = false
        var directed = false
        val opened = mutableListOf<String>()

        val activity = launch {
            SantiagoTheme("de", dark = false) {
                PlaceDetail(
                    card = card,
                    onBack = { backed = true },
                    onDirections = { directed = true },
                    onOpenUrl = { opened += it },
                )
            }
        }

        val engine = AppLocalization.engine(activity)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            val state = engine.state.value
            state.language == "de" && !state.loading
        }
        ui.waitForIdle()

        ui.onNodeWithTag("community-place-detail").assertIsDisplayed()
        ui.onNodeWithText("Öffentliche Toilette").assertIsDisplayed()
        ui.onNodeWithText("Gebühr CHF 1.00").assertIsDisplayed()
        ui.onNodeWithText("Rollstuhl-WC").assertIsDisplayed()
        ui.onNodeWithText("Di-So 06:00-22:00").assertIsDisplayed()
        ui.onNodeWithText("TELEFON").assertIsDisplayed()
        ui.onNodeWithText("WEBSITE").assertIsDisplayed()
        ui.onNodeWithText("Quelle: Stadt Bern").assertIsDisplayed()

        ui.onNodeWithText("+41 31 123 45 67").performClick()
        ui.onNodeWithText("bern.ch").performClick()
        assertEquals(listOf("tel:+41311234567", "https://www.bern.ch"), opened)

        ui.onNodeWithTag("community-place-back").performClick()
        assertTrue(backed)

        val goText = engine.state.value.words["Directions"] ?: "Directions"
        ui.onNodeWithText(goText).performClick()
        assertTrue(directed)
    }

    @Test
    fun eventsListSearchFiltersSwitchAndOpenWork() {
        val meal = sampleEvent("meal", EventKind.FOOD, "Free dinner at Speak-Out")
        var opened: CommunityEvent? = null
        var lastFilters = EventFilters()
        var lastLayer = false

        launch {
            SantiagoTheme("en", dark = false) {
                var query by remember { mutableStateOf("") }
                var filters by remember { mutableStateOf(EventFilters()) }
                var layerOn by remember { mutableStateOf(false) }
                LazyColumn {
                    eventsContent(
                        rows = listOf(EventRow(meal, 350.0)),
                        total = 1,
                        loaded = true,
                        gallery = emptyList(),
                        query = query,
                        onQuery = { query = it },
                        filters = filters,
                        onFilters = {
                            filters = it
                            lastFilters = it
                        },
                        layerOn = layerOn,
                        onLayer = {
                            layerOn = it
                            lastLayer = it
                        },
                        visibleCount = 30,
                        onMore = {},
                        onOpen = { opened = it },
                    )
                }
            }
        }

        ui.onNode(hasSetTextAction()).performTextInput("dinner")
        ui.onNodeWithContentDescription("Clear").assertIsDisplayed().performClick()

        ui.onNodeWithText("Free food").performClick()
        assertTrue(lastFilters.freeFood)

        val mapSwitch = ui.onNodeWithText("Show events on the map")
        mapSwitch.assert(isToggleable()).assertIsOff()
        mapSwitch.performClick()
        mapSwitch.assertIsOn()
        assertTrue(lastLayer)

        ui.onNodeWithText("Free dinner at Speak-Out").performClick()
        assertEquals("meal", opened?.id)
    }

    @Test
    fun twoAmenitiesAtOneSpotKeepTheirOwnCards() {
        val assets = MemoryAssets()
        val cats = listOf(listOf("water", "drop", 3, "Drinking water"), listOf("water", "drop", 3, "Shower"))
        val tap = SampleRow(7.44, 46.949, 0, "Camping", mapOf("a" to "North tap"))
        val shower = SampleRow(7.44, 46.949, 1, "Camping", mapOf("a" to "South shower"))
        assets["public/map-places/index.json"] = indexJson("v1", cats, listOf(listOf("t", 7.375, 46.875, 7.5, 47.0, 3)))
        assets["public/map-places/t.c.json"] = tileJson("v1", listOf(tap, tap, shower))
        val results = Pins.searchPlaceRows(PlaceStore(assets), "camping", 46.949, 7.44, limit = 2)
        assertEquals(2, results.size)
        assertEquals(results.first().pin.id, results.last().pin.id)
        var opened: Pins.PlaceResult? = null
        launch {
            SantiagoTheme("en", false) {
                LazyColumn {
                    placesContent(
                        layers = CommunityLayers(setOf("water")),
                        onLayer = { _, _ -> },
                        query = "camping",
                        onQuery = {},
                        results = results,
                        searching = false,
                        pinCount = 1,
                        tooWide = false,
                        credits = "",
                        onOpen = { opened = it },
                        onAllOff = {},
                        onDefaults = {},
                    )
                }
            }
        }
        for (address in listOf("North tap", "South shower")) {
            ui.onNodeWithText(address, substring = true).performClick()
            assertEquals(address, opened?.source?.row?.text("a"))
        }
    }

    @Test
    fun placesListSearchQuickActionsAndWholeRowSwitchWork() {
        val pin =
            Place.newBuilder()
                .setId(placeId("toilets", 7.439, 46.948))
                .setName("Public toilet")
                .setCategory("Public toilet")
                .setIcon("wc")
                .setDistM(120)
                .setPos(coord(46.948, 7.439))
                .build()
        var opened: Place? = null
        var toggledLayer: Pair<String, Boolean>? = null
        var allOffCalled = false

        launch {
            SantiagoTheme("en", dark = false) {
                var layers by remember { mutableStateOf(CommunityLayers(setOf("toilets", "water"))) }
                LazyColumn {
                    placesContent(
                        layers = layers,
                        onLayer = { key, on ->
                            toggledLayer = key to on
                            layers = layers.with(key, on)
                        },
                        query = "wc",
                        onQuery = {},
                        results = listOf(Pins.PlaceResult(pin)),
                        searching = false,
                        pinCount = 4,
                        tooWide = false,
                        credits = "© OpenStreetMap contributors (ODbL 1.0)",
                        onOpen = { opened = it.pin },
                        onAllOff = {
                            allOffCalled = true
                            layers = CommunityLayers(emptySet())
                        },
                        onDefaults = { layers = CommunityLayers(setOf("toilets", "water")) },
                    )
                }
            }
        }

        ui.onNodeWithText("Public toilet").performClick()
        assertEquals(pin.id, opened?.id)

        val toiletsSwitch = ui.onNodeWithText("Toilets")
        toiletsSwitch.assert(isToggleable()).assertIsOn()
        toiletsSwitch.performClick()
        toiletsSwitch.assertIsOff()
        assertEquals("toilets" to false, toggledLayer)

        ui.onNodeWithText("All off").performClick()
        assertTrue(allOffCalled)
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun darkModeRtlLargeTextAndReducedMotionStayAccessible() {
        val event = sampleEvent()
        var observedDirection: LayoutDirection? = null
        var observedReduced = false
        var directed = false
        var backed = false

        launch {
            CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.6f)) {
                SantiagoTheme("ar", dark = true) {
                    CompositionLocalProvider(LocalReducedMotion provides true) {
                        observedDirection = LocalLayoutDirection.current
                        observedReduced = isReducedMotion
                        EventDetail(
                            event = event,
                            atPin = listOf(event),
                            onSelect = {},
                            onBack = { backed = true },
                            onDirections = { directed = true },
                            onOpenUrl = {},
                        )
                    }
                }
            }
        }

        assertEquals(LayoutDirection.Rtl, observedDirection)
        assertTrue(observedReduced)
        ui.onNodeWithTag("community-event-back").assertIsDisplayed().performClick()
        assertTrue(backed)
        ui.onNodeWithText("Directions").performScrollTo().performClick()
        assertTrue(directed)
    }
}
