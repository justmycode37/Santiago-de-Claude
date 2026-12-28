package app.omniroute.santiago.community

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.ui.SantiagoTheme
import kante.v1.Place
import kante.v1.PlaceKind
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
class PinCardUiTest {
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

    private fun toiletPin(): Place =
        Place.newBuilder()
            .setId(placeId("toilets", 7.439, 46.948))
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setName("Hygienecenter")
            .setCategory("Public toilet")
            .setIcon("wc")
            .setPos(coord(46.948, 7.439))
            .build()

    @Test
    fun overflowingPinCardShowsScrollCueWithPinnedDirectionsAndRevealsAccessibleLinksOnScroll() {
        val openedUrls = mutableListOf<String>()
        var directedTo: Place? = null
        val card =
            PinCardData(
                pin = toiletPin(),
                isEvent = false,
                title = "Hygienecenter",
                translateTitle = false,
                subtitle = "Public toilet",
                style = checkNotNull(communityPinStyle(toiletPin())),
                tags = listOf("Fee", "Wheelchair accessible", "Wheelchair toilet", "Baby changing"),
                lines =
                    listOf(
                        PlaceLine("Address", "3011 Bern"),
                        PlaceLine("Opening hours", "Mo-Th 06:00-24:00, Fr-Sa 06:00-02:30, Su 06:00-24:00"),
                        PlaceLine("Floor", "-1"),
                        PlaceLine("Run by", "Schweizerische Bundesbahnen SBB"),
                        PlaceLine("Phone", "+41 61 3274646", link = "tel:+41613274646"),
                        PlaceLine("Website", "cff.ch", link = "https://www.cff.ch"),
                    ),
                source = "OpenStreetMap",
                photo = null,
                areaCity = null,
                complete = true,
            )

        launch {
            SantiagoTheme("en", dark = true) {
                CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.2f)) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                        CommunityPinCardContent(
                            card = card,
                            title = card.title,
                            maxHeight = 260.dp,
                            onDirections = { directedTo = it },
                            onClose = {},
                            onOpenUrl = { openedUrls += it },
                        )
                    }
                }
            }
        }

        // Pinned Directions and scroll cue are visible before scrolling.
        ui.onNodeWithText("Directions").assertIsDisplayed()
        ui.onNodeWithTag(PIN_CARD_SCROLL_CUE_TAG).assertIsDisplayed()

        // Scroll to the hidden bottom rows + credit; scroll cue disappears at the bottom.
        ui.onNodeWithText("Source: OpenStreetMap").performScrollTo().assertIsDisplayed()
        ui.onNodeWithTag(PIN_CARD_SCROLL_CUE_TAG).assertDoesNotExist()

        val phoneNode = ui.onNodeWithText("+41 61 3274646").performScrollTo().assertIsDisplayed()
        val phoneSemantics = phoneNode.fetchSemanticsNode()
        assertEquals(Role.Button, phoneSemantics.config.getOrNull(SemanticsProperties.Role))
        assertTrue("Expected >= 48px touch target, got ${phoneSemantics.size.height}", phoneSemantics.size.height >= 48)
        phoneNode.performClick()

        val webNode = ui.onNodeWithText("cff.ch").performScrollTo().assertIsDisplayed()
        val webSemantics = webNode.fetchSemanticsNode()
        assertEquals(Role.Button, webSemantics.config.getOrNull(SemanticsProperties.Role))
        assertTrue("Expected >= 48px touch target, got ${webSemantics.size.height}", webSemantics.size.height >= 48)
        webNode.performClick()

        assertEquals(listOf("tel:+41613274646", "https://www.cff.ch"), openedUrls)

        ui.onNodeWithText("Directions").performClick()
        assertEquals("Hygienecenter", directedTo?.name)
    }

    @Test
    fun shortPinCardHidesScrollCue() {
        val card =
            PinCardData(
                pin = toiletPin(),
                isEvent = false,
                title = "Hygienecenter",
                translateTitle = false,
                subtitle = "Public toilet",
                style = checkNotNull(communityPinStyle(toiletPin())),
                tags = listOf("Free"),
                lines = listOf(PlaceLine("Address", "3011 Bern")),
                source = "OpenStreetMap",
                photo = null,
                areaCity = null,
                complete = true,
            )

        launch {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
                    CommunityPinCardContent(
                        card = card,
                        title = card.title,
                        maxHeight = 420.dp,
                        onDirections = {},
                        onClose = {},
                        onOpenUrl = {},
                    )
                }
            }
        }

        ui.onNodeWithText("Source: OpenStreetMap").assertIsDisplayed()
        ui.onNodeWithText("Directions").assertIsDisplayed()
        ui.onNodeWithTag(PIN_CARD_SCROLL_CUE_TAG).assertDoesNotExist()
    }
}
