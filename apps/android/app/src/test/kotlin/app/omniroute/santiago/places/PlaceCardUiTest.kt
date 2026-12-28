package app.omniroute.santiago.places

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.sports.PlaceAction
import app.omniroute.santiago.sports.TripRole
import app.omniroute.santiago.ui.SantiagoTheme
import java.time.LocalDateTime
import org.junit.After
import org.junit.Assert.assertEquals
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
@Config(sdk = [35], qualifiers = "w360dp-h640dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PlaceCardUiTest {
    @get:Rule val ui = createEmptyComposeRule()

    private var host: ActivityController<ComponentActivity>? = null

    @After
    fun tearDown() {
        host?.pause()?.stop()?.destroy()
        host = null
    }

    private fun launch(content: @androidx.compose.runtime.Composable () -> Unit) {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        activity.setContent(content = content)
        ui.waitForIdle()
    }

    private fun samplePopup(
        title: String = "Hygienecenter Bern Bahnhof",
        subtitle: String? = "Public toilet",
        rows: List<MapPlaceRowItem> =
            listOf(
                MapPlaceRowItem("Address", "Bahnhofplatz 1, 3011 Bern"),
                MapPlaceRowItem("Open", "Day and night", translateValue = true),
                MapPlaceRowItem("Phone", "+41 61 3274646", link = "tel:+41613274646"),
            ),
    ) =
        MapPlacePopupModel(
            title = title,
            titleIsKind = false,
            subtitle = subtitle,
            groupKey = "toilets",
            colorName = "navy",
            glyphPath = PlaceCatalog.glyphs["wc"].orEmpty(),
            fillArgb = 0xFF344D77L,
            inkArgb = 0xFFFFFFFFL,
            tags = listOf(MapPlaceTag("Fee", "CHF 1.00"), MapPlaceTag("Wheelchair accessible")),
            rows = rows,
            source = "Stadt Bern",
            enriched = true,
        )

    @Test
    fun narrowAndLargeTextTitleGetsWideHeaderWhileSaveAndShareLiveInActionStrip() {
        var closed = 0
        var directed = 0
        var started = 0
        var shared = 0
        var sportClicked: String? = null
        val fixedNow = LocalDateTime.of(2026, 12, 16, 12, 0)

        launch {
            SantiagoTheme("en", dark = false) {
                CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.6f)) {
                    var saved by remember { mutableStateOf(false) }
                    Box(Modifier.width(360.dp)) {
                        MapPlacePopupContent(
                            popup = samplePopup(),
                            saved = saved,
                            primaryLabel = "Directions",
                            showSecondaryStart = true,
                            secondaryStartLabel = "Start here",
                            sports = listOf(PlaceAction(bike = true, role = TripRole.TO_PLACE, label = "Bike route")),
                            onClose = { closed++ },
                            onToggleSave = { saved = !saved },
                            onShare = { shared++ },
                            onPrimaryAction = { directed++ },
                            onSecondaryStart = { started++ },
                            onSportAction = { sportClicked = it.label },
                            onOpenUri = {},
                            openStateForHours = { null to fixedNow },
                        )
                    }
                }
            }
        }

        // Removing Save/Share from the header gives the title ~230dp on 360dp instead of 114dp.
        val titleNode = ui.onNodeWithText("Hygienecenter Bern Bahnhof").assertIsDisplayed()
        assertTrue(
            "Expected wide title (>200px at density=1), was ${titleNode.fetchSemanticsNode().size.width}",
            titleNode.fetchSemanticsNode().size.width >= 200,
        )

        // Primary Directions, Close, and action strip pills preserve labels and >= 44dp touch height.
        val directionsNode = ui.onNodeWithText("Directions").assertIsDisplayed()
        assertTrue(directionsNode.fetchSemanticsNode().size.height >= 44)

        val closeNode = ui.onNodeWithContentDescription("Close").assertIsDisplayed()
        assertTrue(closeNode.fetchSemanticsNode().size.height >= 44)
        assertTrue(closeNode.fetchSemanticsNode().size.width >= 44)

        val startNode = ui.onNodeWithText("Start here").performScrollTo().assertIsDisplayed()
        assertTrue(startNode.fetchSemanticsNode().size.height >= 44)

        val saveNode = ui.onNodeWithText("Save").performScrollTo().assertIsDisplayed()
        assertTrue(saveNode.fetchSemanticsNode().size.height >= 44)
        assertTrue(
            saveNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription).isNullOrEmpty(),
        )

        val shareNode = ui.onNodeWithText("Share").performScrollTo().assertIsDisplayed()
        assertTrue(shareNode.fetchSemanticsNode().size.height >= 44)
        assertTrue(
            shareNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription).isNullOrEmpty(),
        )

        val bikeNode = ui.onNodeWithText("Bike route").performScrollTo().assertIsDisplayed()
        assertTrue(bikeNode.fetchSemanticsNode().size.height >= 44)

        // No duplicated accessible text on title or action buttons.
        ui.onAllNodesWithText("Directions").assertCountEquals(1)
        ui.onAllNodesWithText("Save").assertCountEquals(1)
        ui.onAllNodesWithText("Share").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Close").assertCountEquals(1)

        saveNode.performScrollTo().assertIsDisplayed().performClick()
        ui.onAllNodesWithText("Saved").assertCountEquals(1)
        ui.onNodeWithText("Saved").assertIsDisplayed()

        shareNode.performScrollTo().assertIsDisplayed().performClick()
        startNode.performScrollTo().assertIsDisplayed().performClick()
        directionsNode.performScrollTo().assertIsDisplayed().performClick()
        bikeNode.performScrollTo().assertIsDisplayed().performClick()
        closeNode.performScrollTo().assertIsDisplayed().performClick()

        assertEquals(1, shared)
        assertEquals(1, started)
        assertEquals(1, directed)
        assertEquals("Bike route", sportClicked)
        assertEquals(1, closed)
    }

    @Test
    fun duplicateSubtitleAndTitleNeverRepeatsAccessibleTitle() {
        val fixedNow = LocalDateTime.of(2026, 12, 16, 12, 0)
        launch {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.width(360.dp)) {
                    MapPlacePopupContent(
                        popup = samplePopup(title = "Public toilet", subtitle = "Public toilet", rows = emptyList()),
                        saved = false,
                        primaryLabel = "Directions",
                        showSecondaryStart = false,
                        secondaryStartLabel = "Start here",
                        sports = emptyList(),
                        onClose = {},
                        onToggleSave = {},
                        onShare = null,
                        onPrimaryAction = {},
                        onSecondaryStart = {},
                        onSportAction = {},
                        onOpenUri = {},
                        openStateForHours = { null to fixedNow },
                    )
                }
            }
        }

        ui.onAllNodesWithText("Public toilet").assertCountEquals(1)
    }

    @Test
    fun shortScreenScrollsToBottomActionsAndSource() {
        val fixedNow = LocalDateTime.of(2026, 12, 16, 12, 0)
        val longRows =
            listOf(
                MapPlaceRowItem("Address", "Bahnhofplatz 1, 3011 Bern"),
                MapPlaceRowItem(
                    "Opening hours",
                    "Mo-Th 06:00-24:00, Fr-Sa 06:00-02:30, Su 06:00-24:00",
                    openingHoursRaw = "Mo-Th 06:00-24:00, Fr-Sa 06:00-02:30, Su 06:00-24:00",
                ),
                MapPlaceRowItem("Floor", "-1"),
                MapPlaceRowItem("About", "Near platform 1 underground passage"),
                MapPlaceRowItem("Run by", "Schweizerische Bundesbahnen SBB"),
                MapPlaceRowItem("Phone", "+41 61 3274646", link = "tel:+41613274646"),
                MapPlaceRowItem("Website", "cff.ch", link = "https://www.cff.ch"),
            )
        var savedClicks = 0

        launch {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.width(360.dp).height(240.dp)) {
                    MapPlacePopupContent(
                        popup = samplePopup(rows = longRows),
                        saved = false,
                        primaryLabel = "Directions",
                        showSecondaryStart = true,
                        secondaryStartLabel = "Start here",
                        sports = emptyList(),
                        onClose = {},
                        onToggleSave = { savedClicks++ },
                        onShare = {},
                        onPrimaryAction = {},
                        onSecondaryStart = {},
                        onSportAction = {},
                        onOpenUri = {},
                        openStateForHours = { null to fixedNow },
                    )
                }
            }
        }

        ui.onNodeWithText("Source: Stadt Bern").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Directions").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Save").performScrollTo().assertIsDisplayed().performClick()
        assertEquals(1, savedClicks)
    }
}
