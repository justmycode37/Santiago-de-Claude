package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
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
class MapChromeTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    private val bern: Place = Place.newBuilder()
        .setName("Bern")
        .setId("st:Parentch:1:sloid:7000")
        .setPos(coord(46.9487, 7.4392))
        .setKind(PlaceKind.PLACE_KIND_STATION)
        .addModes(Mode.MODE_RAIL)
        .build()

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        model = Planner(host.get().application)
        model.ready = true
        model.settings.completeIntro()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun pureChromeLogicMatchesWebRules() {
        // Bottom bar drag mapping (0..2 across 300px)
        assertEquals(0f, barDragPosition(0f, 300f), 0.001f)
        assertEquals(0f, barDragPosition(50f, 300f), 0.001f)
        assertEquals(1f, barDragPosition(150f, 300f), 0.001f)
        assertEquals(2f, barDragPosition(250f, 300f), 0.001f)
        assertEquals(2f, barDragPosition(300f, 300f), 0.001f)

        assertEquals(MapBarTab.Satellite, barTargetTab(0.2f))
        assertEquals(MapBarTab.Maps, barTargetTab(1.0f))
        assertEquals(MapBarTab.Settings, barTargetTab(1.8f))

        // Pull progress over 64px
        assertEquals(0f, barPullProgress(200f, 220f, 64f), 0.001f)
        assertEquals(0.5f, barPullProgress(200f, 168f, 64f), 0.001f)
        assertEquals(1f, barPullProgress(200f, 100f, 64f), 0.001f)

        // Tap outcomes (src/app/menu.ts & src/app/map-bar.ts)
        assertEquals(
            BarTapOutcome.SelectView(satellite = true, closeSettings = true),
            resolveBarTap(MapBarTab.Satellite, satellite = false, settingsOpen = false, topicsOpen = false),
        )
        assertEquals(
            BarTapOutcome.SelectView(satellite = false, closeSettings = true),
            resolveBarTap(MapBarTab.Satellite, satellite = true, settingsOpen = false, topicsOpen = false),
        )
        assertEquals(
            BarTapOutcome.SetTopicsOpen(true),
            resolveBarTap(MapBarTab.Maps, satellite = false, settingsOpen = false, topicsOpen = false),
        )
        assertEquals(
            BarTapOutcome.SetTopicsOpen(false),
            resolveBarTap(MapBarTab.Maps, satellite = false, settingsOpen = false, topicsOpen = true),
        )
        assertEquals(
            BarTapOutcome.SelectView(satellite = false, closeSettings = true),
            resolveBarTap(MapBarTab.Maps, satellite = true, settingsOpen = false, topicsOpen = false),
        )
        assertEquals(
            BarTapOutcome.OpenSettings,
            resolveBarTap(MapBarTab.Settings, satellite = false, settingsOpen = false, topicsOpen = false),
        )

        // Corner menu slot order & overlay naming
        assertEquals(
            listOf(CornerMenuSlot.Addons, CornerMenuSlot.Settings, CornerMenuSlot.Views),
            cornerMenuSlots(eventsEnabled = false, placesEnabled = false),
        )
        assertEquals(
            listOf(CornerMenuSlot.Events, CornerMenuSlot.Addons, CornerMenuSlot.Settings, CornerMenuSlot.Views),
            cornerMenuSlots(eventsEnabled = true, placesEnabled = false),
        )
        assertNull(chromeOverlayLabel(eventsEnabled = false, placesEnabled = false))
        assertEquals("Events", chromeOverlayLabel(eventsEnabled = true, placesEnabled = false))
        assertEquals("Places", chromeOverlayLabel(eventsEnabled = false, placesEnabled = true))
        assertEquals("Events and places", chromeOverlayLabel(eventsEnabled = true, placesEnabled = true))

        // North button visibility rule
        assertFalse(shouldShowNorthButton(0.2, 0.0, followingLocked = false))
        assertTrue(shouldShowNorthButton(15.0, 0.0, followingLocked = false))
        assertTrue(shouldShowNorthButton(0.0, 30.0, followingLocked = false))
        assertFalse(shouldShowNorthButton(45.0, 45.0, followingLocked = true))

        // When chip formatting
        val base = 1_763_900_000L
        assertEquals(
            "Leave now",
            formatWhenChipText(null, false, base, "", "", "Leave now", "Leave", "Arrive by", "Tomorrow", "Yesterday"),
        )
        assertEquals(
            "Arrive by 14:30 Tomorrow",
            formatWhenChipText(
                timeSeconds = (base + 86_400L).toInt(),
                arriveBy = true,
                nowEpochSeconds = base,
                timeFormatted = "14:30",
                dayFormatted = "Tue",
                leaveNowLabel = "Leave now",
                leavePrefix = "Leave",
                arriveByPrefix = "Arrive by",
                tomorrowLabel = "Tomorrow",
                yesterdayLabel = "Yesterday",
            ),
        )

        // Progress bar layout produces segments covering width
        val journey = Journey.newBuilder()
            .setId("j1")
            .setDep(1_000)
            .setArr(2_200)
            .addLegs(
                Leg.newBuilder().setRide(
                    RideLeg.newBuilder()
                        .setLine(Line.newBuilder().setName("10").setCategory("B").setMode(Mode.MODE_BUS))
                        .setFrom(StopCall.newBuilder().setDep(1_200).setQuay(Quay.newBuilder().setStationName("A")))
                        .setTo(StopCall.newBuilder().setArr(2_000).setQuay(Quay.newBuilder().setStationName("B"))),
                ),
            )
            .build()
        val (segs, _) = layoutProgressBar(FollowState(journey, 0, null, null), widthPx = 220f, density = 1f)
        assertEquals(3, segs.size) // walk -> ride 10 -> walk
        assertFalse(segs[0].isRide)
        assertTrue(segs[1].isRide)
        assertEquals("10", segs[1].label)
        assertFalse(segs[2].isRide)
    }

    @Test
    fun plannerBarStartsAsSinglePillAndExpandsToWebTripCard() {
        host.get().setContent {
            SantiagoTheme("en", false) {
                PlannerBar(model)
            }
        }
        ui.waitForIdle()

        // Collapsed idle state: single "Search places" pill, no "Your location" row
        ui.onNodeWithText("Search places").assertIsDisplayed()
        ui.onNodeWithText("Your location").assertDoesNotExist()
        ui.onNodeWithText("Close").assertDoesNotExist()

        // Tap destination pin token arms pin-drop mode
        ui.onNodeWithContentDescription("Destination pin: drag it onto the map, or tap it and then tap the map")
            .performClick()
        ui.runOnIdle { assertEquals(false, model.pinTarget) }

        // Tap plan button expands card with Start row, Swap button, "Where to?" and Close chip
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        ui.onNodeWithText("Your location").assertIsDisplayed()
        ui.onNodeWithText("Where to?").assertIsDisplayed()
        ui.onNodeWithContentDescription("Swap start and destination").assertIsDisplayed()
        ui.onNodeWithText("Close").assertIsDisplayed()

        // Setting destination reveals "Leave now" and "Less outside" chips
        ui.runOnIdle { model.destination = bern }
        ui.onNodeWithText("Leave now").assertIsDisplayed()
        ui.onNodeWithText("Less outside").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.lessOutside) }

        // Closing resets and collapses back to single pill
        ui.onNodeWithText("Close").performClick()
        ui.onNodeWithText("Search places").assertIsDisplayed()
        ui.onNodeWithText("Your location").assertDoesNotExist()
    }

    @Test
    fun standardModeShowsTopRightFanOutMenuAndNoBottomBar() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)
        model.bearing = 35.0

        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) {
                    MapButtons(model, Modifier.align(Alignment.TopEnd))
                    QuickActions(model, null, Modifier.align(Alignment.BottomCenter))
                }
            }
        }
        ui.waitForIdle()

        // No bottom bar in standard mode
        ui.onNodeWithContentDescription("Satellite").assertDoesNotExist()
        ui.onNodeWithContentDescription("Maps").assertDoesNotExist()

        // Top-right corner controls present: More, Locate, North
        ui.onNodeWithContentDescription("More").assertIsDisplayed()
        ui.onNodeWithContentDescription("Show my location").assertIsDisplayed()
        ui.onNodeWithContentDescription("Turn the map north up").assertIsDisplayed().performClick()
        ui.runOnIdle {
            assertEquals(0.0, model.camera?.bearing ?: -1.0, 0.001)
            assertEquals(0.0, model.camera?.tilt ?: -1.0, 0.001)
        }

        // Open More menu -> exact 4 web fan-out items + inline Views Normal/Satellite picker
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Events and places").assertIsDisplayed()
        ui.onNodeWithText("Add-ons").assertIsDisplayed()
        ui.onNodeWithText("Settings").assertIsDisplayed()
        ui.onNodeWithText("Views").assertIsDisplayed().performClick()
        ui.onNodeWithText("Normal").assertIsDisplayed()
        ui.onNodeWithText("Satellite").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
    }

    @Test
    fun alternativeSettingsModeShowsThreeTabBottomBarAndMapLayersPopover() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.addon("station-3d", true)

        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) {
                    MapButtons(model, Modifier.align(Alignment.TopEnd))
                    QuickActions(model, null, Modifier.align(Alignment.BottomCenter))
                }
            }
        }
        ui.waitForIdle()

        // Corner ••• menu is absent; Locate remains
        ui.onNodeWithContentDescription("More").assertDoesNotExist()
        ui.onNodeWithContentDescription("Show my location").assertIsDisplayed()

        // Exact 3 web tabs: Satellite, Maps, Settings
        ui.onNodeWithContentDescription("Satellite").assertIsDisplayed()
        ui.onNodeWithContentDescription("Maps").assertIsDisplayed()
        ui.onNodeWithContentDescription("Settings").assertIsDisplayed()

        // Tap Maps while on normal map opens Map layers popover
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        ui.onNodeWithText("Live vehicles").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.liveVehicles) }
        ui.onNodeWithText("3D stations when tilted").assertIsDisplayed()
        ui.onNodeWithText("Buildings in 3D").assertIsDisplayed()

        // Tap Satellite switches map view and closes popover
        ui.onNodeWithContentDescription("Satellite").performClick()
        ui.runOnIdle { assertTrue(model.satellite) }

        // Tap Maps while on Satellite switches back to normal Map
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.runOnIdle { assertFalse(model.satellite) }

        // Tap Settings opens Panel.Settings
        ui.onNodeWithContentDescription("Settings").performClick()
        ui.runOnIdle { assertEquals(Panel.Settings, model.panel) }
    }
}
