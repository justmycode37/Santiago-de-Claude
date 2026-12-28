package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.CommunitySheet
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.community.communityLayersFlow
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassOptics
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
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

    private val bern: Place =
        Place.newBuilder()
            .setName("Bern")
            .setId("st:Parentch:1:sloid:7000")
            .setPos(coord(46.9487, 7.4392))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().getSharedPreferences(PrefsValues.FILE, 0).edit().clear().commit()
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

        // Tap outcomes (src/app/menu.ts & apps/web/src/app/map-bar.ts)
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
            listOf(
                CornerMenuSlot.Nearby,
                CornerMenuSlot.Saved,
                CornerMenuSlot.Now,
                CornerMenuSlot.Explore,
                CornerMenuSlot.Addons,
                CornerMenuSlot.Settings,
                CornerMenuSlot.Views,
            ),
            cornerMenuSlots(eventsEnabled = false, placesEnabled = false),
        )
        assertEquals(
            listOf(
                CornerMenuSlot.Nearby,
                CornerMenuSlot.Saved,
                CornerMenuSlot.Now,
                CornerMenuSlot.Explore,
                CornerMenuSlot.Events,
                CornerMenuSlot.Addons,
                CornerMenuSlot.Settings,
                CornerMenuSlot.Views,
            ),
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

        // Adaptive MapButtons & MapCornerMenu layout rules
        assertEquals(
            62.dp,
            effectiveControlsHeight(room = 1, boundedMaxHeight = 800.dp, availableHeight = Dp.Unspecified),
        )
        assertEquals(
            124.dp,
            effectiveControlsHeight(room = 2, boundedMaxHeight = 800.dp, availableHeight = Dp.Unspecified),
        )
        assertEquals(180.dp, effectiveControlsHeight(room = 4, boundedMaxHeight = 800.dp, availableHeight = 180.dp))
        assertEquals(
            800.dp,
            effectiveControlsHeight(room = 4, boundedMaxHeight = 800.dp, availableHeight = Dp.Unspecified),
        )

        assertEquals(
            CollapsedControlsLayout.Vertical,
            collapsedControlsLayout(availableHeight = 160.dp, showMenu = true, showLocate = true, showNorth = true),
        )
        assertEquals(
            CollapsedControlsLayout.TwoRows,
            collapsedControlsLayout(availableHeight = 124.dp, showMenu = true, showLocate = true, showNorth = true),
        )
        assertEquals(
            CollapsedControlsLayout.SingleRow,
            collapsedControlsLayout(availableHeight = 62.dp, showMenu = true, showLocate = true, showNorth = true),
        )
        assertEquals(
            CollapsedControlsLayout.SingleRow,
            collapsedControlsLayout(availableHeight = 62.dp, showMenu = false, showLocate = true, showNorth = true),
        )

        assertEquals(
            CornerMenuLayoutMode.FanOut,
            cornerMenuLayoutMode(availableHeight = 300.dp, availableWidth = 400.dp, slotCount = 4, fontScale = 1.0f),
        )
        assertEquals(
            CornerMenuLayoutMode.CompactBelow,
            cornerMenuLayoutMode(availableHeight = 248.dp, availableWidth = 400.dp, slotCount = 4, fontScale = 1.0f),
        )
        assertEquals(
            CornerMenuLayoutMode.CompactBeside,
            cornerMenuLayoutMode(availableHeight = 124.dp, availableWidth = 400.dp, slotCount = 4, fontScale = 1.0f),
        )
        assertEquals(
            CornerMenuLayoutMode.CompactBelow,
            cornerMenuLayoutMode(availableHeight = 600.dp, availableWidth = 400.dp, slotCount = 4, fontScale = 1.8f),
        )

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
        val journey =
            Journey.newBuilder()
                .setId("j1")
                .setDep(1_000)
                .setArr(2_200)
                .addLegs(
                    Leg.newBuilder()
                        .setRide(
                            RideLeg.newBuilder()
                                .setLine(Line.newBuilder().setName("10").setCategory("B").setMode(Mode.MODE_BUS))
                                .setFrom(
                                    StopCall.newBuilder().setDep(1_200).setQuay(Quay.newBuilder().setStationName("A")),
                                )
                                .setTo(
                                    StopCall.newBuilder().setArr(2_000).setQuay(Quay.newBuilder().setStationName("B")),
                                ),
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
        ui.onNodeWithText("Nearby departures").assertIsDisplayed()
        ui.onNodeWithText("Saved").assertIsDisplayed()
        ui.onNodeWithText("Events and places").assertIsDisplayed()
        ui.onNodeWithText("Add-ons").assertIsDisplayed()
        ui.onNodeWithText("Settings").assertIsDisplayed()
        ui.onNodeWithText("Views").assertIsDisplayed().performClick()
        ui.onNodeWithText("Normal").assertIsDisplayed()
        ui.onNodeWithContentDescription("3D terrain").assertIsDisplayed().assert(hasClickAction())
        ui.onNodeWithText("Satellite").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
        val before = model.center
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Views").assertIsDisplayed().performClick()
        ui.onNodeWithContentDescription("3D terrain").assertIsDisplayed().performClick()
        ui.runOnIdle {
            assertTrue(model.terrainOpen)
            assertTrue(model.satellite)
            assertEquals(before, model.center)
        }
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
        ui.onNodeWithContentDescription("Maps")
            .assertIsDisplayed()
            .assert(hasClickAction())
            .assert(
                SemanticsMatcher.expectValue(
                    androidx.compose.ui.semantics.SemanticsProperties.Role,
                    androidx.compose.ui.semantics.Role.Button,
                ),
            )
        ui.onNodeWithContentDescription("Settings").assertIsDisplayed()

        // Tap Maps while on normal map opens Map layers popover
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.onNodeWithText("Map layers").assertIsDisplayed()
        ui.onNodeWithText("Live vehicles").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.settings.prefs.liveVehicles) }
        ui.onNodeWithText("3D stations when tilted").assertIsDisplayed()
        ui.onNodeWithText("Buildings in 3D").assertIsDisplayed()
        ui.onNodeWithContentDescription("3D terrain").assertIsDisplayed().performClick()
        ui.runOnIdle {
            assertTrue(model.terrainOpen)
            model.terrainOpen = false
        }
        ui.onNodeWithText("Map layers").assertDoesNotExist()
        ui.onNodeWithContentDescription("Maps").performClick()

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

    @Test
    fun compactRoomsAndShortHeightKeepAllActionsReachableAboveMapSheet() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)

        var currentRoom by mutableIntStateOf(1)
        var densityPx = 1f

        host.get().setContent {
            SantiagoTheme("en", false) {
                densityPx = LocalDensity.current.density
                Box(Modifier.fillMaxSize()) {
                    MapButtons(
                        model = model,
                        modifier = Modifier.align(Alignment.TopEnd),
                        room = currentRoom,
                    )
                }
            }
        }

        for ((room, limitDp) in listOf(1 to 62.dp, 2 to 124.dp, 3 to 186.dp)) {
            ui.runOnIdle {
                currentRoom = room
                model.selectMap(false)
                model.bearing = 35.0
            }
            ui.waitForIdle()
            val limitPx = limitDp.value * densityPx

            // Collapsed controls stay within the room budget above MapSheet
            for (desc in listOf("More", "Show my location", "Turn the map north up")) {
                val node = ui.onNodeWithContentDescription(desc).assertIsDisplayed()
                assertTrue(
                    "room=$room $desc bottom exceeded $limitDp: ${node.fetchSemanticsNode().boundsInRoot.bottom} > $limitPx",
                    node.fetchSemanticsNode().boundsInRoot.bottom <= limitPx + 1f,
                )
            }

            // Open More and reach every action + Normal/Satellite within the same height budget
            ui.onNodeWithContentDescription("More").performClick()
            for (label in listOf("Nearby departures", "Saved", "Events and places", "Add-ons", "Settings", "Views")) {
                val item = ui.onNodeWithText(label).performScrollTo().assertIsDisplayed()
                assertTrue(
                    "room=$room $label bottom exceeded $limitDp",
                    item.fetchSemanticsNode().boundsInRoot.bottom <= limitPx + 1f,
                )
            }
            ui.onNodeWithText("Views").performScrollTo().performClick()
            ui.onNodeWithText("Normal").performScrollTo().assertIsDisplayed()
            val sat = ui.onNodeWithText("Satellite").performScrollTo().assertIsDisplayed()
            assertTrue(
                "room=$room Satellite bottom exceeded $limitDp",
                sat.fetchSemanticsNode().boundsInRoot.bottom <= limitPx + 1f,
            )
            sat.performClick()
            ui.runOnIdle { assertTrue(model.satellite) }
        }
    }

    @Test
    fun explicitAvailableHeightCapsFourSlotFanOutBeforeMapSheet() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)
        model.selectMap(false)
        var limitPx = 0f

        host.get().setContent {
            SantiagoTheme("en", false) {
                limitPx = with(LocalDensity.current) { 248.dp.toPx() }
                Box(Modifier.fillMaxSize()) {
                    MapButtons(
                        model = model,
                        modifier = Modifier.align(Alignment.TopEnd),
                        room = 4,
                        availableHeight = 248.dp,
                    )
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Views").performScrollTo().performClick()
        val sat = ui.onNodeWithText("Satellite").performScrollTo().assertIsDisplayed()
        assertTrue(sat.fetchSemanticsNode().boundsInRoot.bottom <= limitPx + 1f)
        sat.performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
    }

    @Test
    fun highFontScaleAndRtlKeepMenuActionsAndViewChoicesReachable() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)
        model.bearing = 25.0

        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(
                    LocalDensity provides Density(density = 1f, fontScale = 2.0f),
                    LocalLayoutDirection provides LayoutDirection.Rtl,
                ) {
                    Box(Modifier.size(width = 360.dp, height = 320.dp)) {
                        MapButtons(
                            model = model,
                            modifier = Modifier.align(Alignment.TopEnd),
                            room = 4,
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").assertIsDisplayed().performClick()
        ui.onNodeWithText("Nearby departures").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Saved").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Events and places").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Add-ons").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Settings").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Views").performScrollTo().assertIsDisplayed().performClick()
        ui.onNodeWithText("3D terrain").performScrollTo().assertIsDisplayed().assert(hasClickAction())
        ui.onNodeWithText("Normal").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Satellite").performScrollTo().assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
    }

    @Test
    fun alternativeSettingsCompactRoomKeepsLocateAndNorthWithinHeight() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.bearing = 45.0
        var limitPx = 0f

        host.get().setContent {
            SantiagoTheme("en", false) {
                limitPx = with(LocalDensity.current) { 62.dp.toPx() }
                Box(Modifier.fillMaxSize()) {
                    MapButtons(
                        model = model,
                        modifier = Modifier.align(Alignment.TopEnd),
                        room = 1,
                    )
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").assertDoesNotExist()
        val locate = ui.onNodeWithContentDescription("Show my location").assertIsDisplayed()
        val north = ui.onNodeWithContentDescription("Turn the map north up").assertIsDisplayed()
        assertTrue(locate.fetchSemanticsNode().boundsInRoot.bottom <= limitPx + 1f)
        assertTrue(north.fetchSemanticsNode().boundsInRoot.bottom <= limitPx + 1f)
        north.performClick()
        ui.runOnIdle { assertEquals(0.0, model.camera?.bearing ?: -1.0, 0.001) }
    }

    @Test
    fun cornerMenuAndMenuSheetAccessibilitySemanticsAreClean() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)

        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) {
                    MapButtons(model, Modifier.align(Alignment.TopEnd))
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").performClick()

        // Label pills are hidden from TalkBack so each fan-out slot exposes a single accessible button
        assertTrue(
            SemanticsProperties.HideFromAccessibility in
                ui.onNodeWithText("Events and places").fetchSemanticsNode().config,
        )
        assertTrue(
            SemanticsProperties.HideFromAccessibility in ui.onNodeWithText("Views").fetchSemanticsNode().config,
        )
        val unhiddenButtons =
            ui.onAllNodes(
                    hasClickAction() and
                        SemanticsMatcher("visible to accessibility") {
                            SemanticsProperties.HideFromAccessibility !in it.config
                        },
                )
                .fetchSemanticsNodes()
        assertEquals(9, unhiddenButtons.size)
        for (label in listOf("Now", "Explore")) {
            assertEquals(
                label,
                1,
                unhiddenButtons.count { it.config.getOrNull(SemanticsProperties.ContentDescription) == listOf(label) },
            )
        }

        val viewsFab = ui.onNodeWithContentDescription("Views")
        assertEquals(
            "Collapsed",
            viewsFab.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription),
        )
        viewsFab.performClick()
        assertEquals(
            "Expanded",
            viewsFab.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription),
        )
    }

    @Test
    fun savedAndNearbyAreTwoTapsAwayFromHomeMapInStandardMenu() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) { MapButtons(model, Modifier.align(Alignment.TopEnd)) }
            }
        }
        ui.waitForIdle()

        // Tap 1: More. Tap 2: Saved.
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithContentDescription("Saved").assertIsDisplayed().performClick()
        ui.runOnIdle { assertEquals(Panel.Saved, model.panel) }
    }

    @Test
    fun nearbyDeparturesAreTwoTapsAwayFromHomeMapInStandardMenu() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) { MapButtons(model, Modifier.align(Alignment.TopEnd)) }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithContentDescription("Nearby departures").assertIsDisplayed().performClick()
        // The departures shortcut opens the list at once and may then jump to the closest board.
        ui.runOnIdle { assertTrue(model.panel == Panel.Nearby || model.panel is Panel.Board) }
    }

    @Test
    fun manyFavoritesAnnounceTheCountWithoutGrowingTheMenu() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) { MapButtons(model, Modifier.align(Alignment.TopEnd)) }
            }
        }
        ui.waitForIdle()
        ui.onNodeWithContentDescription("More").performClick()
        val viewsBefore = ui.onNodeWithContentDescription("Views").fetchSemanticsNode().boundsInRoot
        assertNull(
            ui.onNodeWithContentDescription("Saved")
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )

        ui.runOnIdle {
            repeat(9) { i ->
                val stop =
                    Place.newBuilder()
                        .setName("Favourite $i")
                        .setId("st:fav:$i")
                        .setPos(coord(46.90 + i * 0.01, 7.40 + i * 0.01))
                        .setKind(PlaceKind.PLACE_KIND_STATION)
                        .build()
                assertTrue(model.library.savePlace(stop, "fav"))
            }
        }
        ui.waitForIdle()

        assertEquals(
            "Saved places: 9",
            ui.onNodeWithContentDescription("Saved")
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.StateDescription),
        )
        val viewsAfter = ui.onNodeWithContentDescription("Views").fetchSemanticsNode().boundsInRoot
        assertEquals(viewsBefore, viewsAfter)
    }

    @Test
    fun fallbackMenuSheetLeadsWithNearbyDeparturesAndSaved() {
        host.get().setContent {
            SantiagoTheme("en", false) {
                Menu(model)
            }
        }
        ui.waitForIdle()

        ui.onNodeWithText("Nearby departures").assertIsDisplayed().assert(hasClickAction())
        ui.onNodeWithText("Saved").assertIsDisplayed().assert(hasClickAction()).performClick()
        ui.runOnIdle { assertEquals(Panel.Saved, model.panel) }
    }

    @Test
    fun glassPaletteKeepsLightInkReadableOnDarkGlassEvenOverALightMap() {
        var light: ChromePalette? = null
        host.get().setContent {
            SantiagoTheme("en", false) { light = chromePalette() }
        }
        ui.waitForIdle()

        // Worst realistic glass: dark glass that a bright map has lifted to a mid grey.
        val backdrop = androidx.compose.ui.graphics.Color(0xFF48484A)
        val glass = liquidGlassChromePalette()
        for (ink in listOf(glass.barText, glass.icon, glass.barSecondary, glass.accentInk)) {
            assertTrue(
                "ink $ink contrast ${chromeContrastRatio(ink, backdrop)}",
                chromeContrastRatio(ink, backdrop) >= 4.5f,
            )
        }
        // The late-arrival time is 17sp semibold (large text: 3:1).
        assertTrue(chromeContrastRatio(glass.alert, backdrop) >= 3f)
        // Active fills carry white ink, and the pins stay visible against the glass.
        assertTrue(chromeContrastRatio(androidx.compose.ui.graphics.Color.White, glass.navy) >= 4.5f)
        assertTrue(chromeContrastRatio(glass.pinToFill, backdrop) >= 4.5f)
        // The light-theme ink would not have been readable: why the palette is swapped.
        assertTrue(chromeContrastRatio(light!!.icon, backdrop) < 3f)
    }

    @Test
    fun dayAndNightGlassChromePalettesClearContrastAcrossDarkBusyAndBrightMaps() {
        fun glassSurface(mapHex: Int, kind: GlassKind, light: Boolean): Color {
            val linear =
                floatArrayOf(
                    GlassOptics.toLinear(((mapHex shr 16) and 0xFF) / 255f),
                    GlassOptics.toLinear(((mapHex shr 8) and 0xFF) / 255f),
                    GlassOptics.toLinear((mapHex and 0xFF) / 255f),
                )
            val out = FloatArray(3)
            GlassOptics.interiorSrgb(linear, GlassMaterial.of(kind, GlassStyle.LIVE.copy(light = light)), out)
            return Color(out[0].coerceIn(0f, 1f), out[1].coerceIn(0f, 1f), out[2].coerceIn(0f, 1f), 1f)
        }

        val darkDefault = liquidGlassChromePalette()
        val darkExplicit = liquidGlassChromePalette(light = false)
        val lightGlass = liquidGlassChromePalette(light = true)
        assertEquals(darkExplicit, darkDefault)
        assertTrue(darkDefault.dark)
        assertFalse(lightGlass.dark)

        // Exact luminous light glass ink and light-surface vs dark-surface pin assets.
        assertEquals(Color(0xFF1A1D21), lightGlass.barText)
        assertEquals(Color(0xFF31353D), lightGlass.barSecondary)
        assertEquals(Color(0xFF1A1D21), lightGlass.icon)
        assertEquals(Color(0xFF1A1D21), lightGlass.pinToFill)
        assertEquals(Color(0xFFFFD34B), lightGlass.pinToDot)
        assertEquals(Color.White, lightGlass.pinFromFill)
        assertEquals(Color(0xFF1A1D21), lightGlass.pinFromStroke)
        assertEquals(Color(0xFF1A1D21), lightGlass.pinFromDot)
        assertEquals(Color(0xFFF2F3F5), darkDefault.pinToFill)
        assertEquals(Color(0xFF14161A), darkDefault.pinToDot)
        assertEquals(Color(0xFF14161A), darkDefault.pinFromFill)
        assertEquals(Color(0xFFF2F3F5), darkDefault.pinFromStroke)
        assertEquals(Color(0xFFF2F3F5), darkDefault.pinFromDot)

        val mapTiles =
            intArrayOf(
                0x000000,
                0x141820,
                0x0B3B17,
                0x0B2D5C,
                0x4A0D12,
                0x7F7F7F,
                0xFFE9A6,
                0xD8EDC9,
                0xF2EFE9,
                0xFFFFFF,
            )
        val lightSwitch = liquidGlassSwitchColors(lightGlass, light = true)
        val darkSwitch = liquidGlassSwitchColors(darkDefault, light = false)

        for (kind in listOf(GlassKind.BAR, GlassKind.CARD)) {
            for (tile in mapTiles) {
                val lBg = glassSurface(tile, kind, light = true)
                for (ink in
                    listOf(
                        lightGlass.barText,
                        lightGlass.icon,
                        lightGlass.barSecondary,
                        lightGlass.accentInk,
                        lightGlass.alert,
                    )) {
                    assertTrue(
                        "light $kind tile=#%06X ink=$ink cr=${chromeContrastRatio(ink, lBg)}".format(tile),
                        chromeContrastRatio(ink, lBg) >= 4.5f,
                    )
                }
                val lRowBg = lightGlass.rowBg.compositeOver(lBg)
                val lPressedBg = lightGlass.pressed.compositeOver(lBg)
                for (ink in listOf(lightGlass.barText, lightGlass.barSecondary, lightGlass.accentInk)) {
                    assertTrue(chromeContrastRatio(ink, lRowBg) >= 4.5f)
                    assertTrue(chromeContrastRatio(ink, lPressedBg) >= 4.5f)
                }
                for (ctrl in
                    listOf(
                        lightGlass.you,
                        lightGlass.northRed,
                        lightGlass.clearBg,
                        lightGlass.navy,
                        lightGlass.pinToFill,
                        lightGlass.pinFromStroke,
                    )) {
                    assertTrue(
                        "light $kind tile=#%06X ctrl=$ctrl cr=${chromeContrastRatio(ctrl, lBg)}".format(tile),
                        chromeContrastRatio(ctrl, lBg) >= 3.0f,
                    )
                }
                assertTrue(chromeContrastRatio(lightGlass.barBg, lightGlass.clearBg) >= 4.5f)
                assertTrue(chromeContrastRatio(Color.White, lightGlass.navy) >= 4.5f)
                assertTrue(chromeContrastRatio(lightGlass.pinToDot, lightGlass.pinToFill) >= 4.5f)
                assertTrue(chromeContrastRatio(lightGlass.pinFromDot, lightGlass.pinFromFill) >= 4.5f)
                // Day off is pale and outlined, since a dark fill read as active beside navy. A pale
                // track cannot also be 3:1 against the map or its white thumb (either needs a mid or
                // dark fill), so the outline marks the control and the thumb's edge marks the thumb.
                val lOffTrack = lightSwitch.offTrack.compositeOver(lBg)
                assertTrue(lOffTrack.luminance() > 0.7f)
                assertTrue(chromeContrastRatio(lOffTrack, lightSwitch.onTrack) >= 4.5f)
                assertTrue(chromeContrastRatio(lightSwitch.offHairline, lBg) >= 3.0f)
                assertTrue(chromeContrastRatio(lightSwitch.offHairline, lOffTrack) >= 3.0f)
                assertTrue(chromeContrastRatio(lightSwitch.offThumbBorder, lOffTrack) >= 3.0f)
                assertTrue(chromeContrastRatio(lightSwitch.offThumbBorder, lightSwitch.thumb) >= 3.0f)
                assertTrue(chromeContrastRatio(lightSwitch.thumb, lightSwitch.onTrack) >= 4.5f)
                assertTrue(chromeContrastRatio(lightSwitch.onTrack, lBg) >= 3.0f)

                val dBg = glassSurface(tile, kind, light = false)
                for (ink in
                    listOf(darkDefault.barText, darkDefault.icon, darkDefault.barSecondary, darkDefault.accentInk)) {
                    assertTrue(
                        "dark $kind tile=#%06X ink=$ink cr=${chromeContrastRatio(ink, dBg)}".format(tile),
                        chromeContrastRatio(ink, dBg) >= 4.5f,
                    )
                }
                for (ctrl in
                    listOf(
                        darkDefault.alert,
                        darkDefault.clearBg,
                        darkDefault.you,
                        darkDefault.northRed,
                        darkDefault.pinToFill,
                        darkDefault.pinFromStroke,
                    )) {
                    assertTrue(
                        "dark $kind tile=#%06X ctrl=$ctrl cr=${chromeContrastRatio(ctrl, dBg)}".format(tile),
                        chromeContrastRatio(ctrl, dBg) >= 3.0f,
                    )
                }
                assertTrue(chromeContrastRatio(darkDefault.barBg, darkDefault.clearBg.compositeOver(dBg)) >= 4.5f)
                assertTrue(chromeContrastRatio(Color.White, darkDefault.navy) >= 4.5f)
                val dOffTrack = darkSwitch.offShade.compositeOver(darkSwitch.offTrack.compositeOver(dBg))
                assertTrue(chromeContrastRatio(darkSwitch.offHairline, dBg) >= 3.0f)
                assertTrue(chromeContrastRatio(darkSwitch.thumb, dOffTrack) >= 4.5f)
                assertTrue(chromeContrastRatio(darkSwitch.thumb, darkSwitch.onTrack) >= 4.5f)
            }
        }

        // Zero-tint extreme black backdrop for light glass still keeps primary, secondary, accent, and alert >= 4.5:1.
        val zeroTintLight = Color(0xFFC3C3C3)
        for (ink in listOf(lightGlass.barText, lightGlass.barSecondary, lightGlass.accentInk, lightGlass.alert)) {
            assertTrue(chromeContrastRatio(ink, zeroTintLight) >= 4.5f)
        }
        assertTrue(chromeContrastRatio(lightGlass.clearBg, zeroTintLight) >= 3.0f)
        assertTrue(chromeContrastRatio(lightSwitch.offHairline, zeroTintLight) >= 3.0f)
        // The night switch keeps its unedged thumb.
        assertEquals(darkSwitch.thumbBorder, darkSwitch.offThumbBorder)
    }

    @Test
    fun rememberChromePaletteFollowsLocalGlassLightOverrideAndPreservesNonGlass() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        var darkTheme by mutableStateOf(false)
        var captured: ChromePalette? = null
        var menuExpanded by mutableStateOf(true)

        host.get().setContent {
            SantiagoTheme("en", darkTheme) {
                ProvideLiquidGlassPreference(model.settings, policyOverride = LiquidGlassPolicy()) {
                    captured = rememberChromePalette(LocalLiquidGlassEnabled.current)
                    Box(Modifier.fillMaxSize()) {
                        MapButtons(
                            model = model,
                            modifier = Modifier.align(Alignment.TopEnd),
                            menuExpanded = menuExpanded,
                            onMenuExpandedChange = { menuExpanded = it },
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        // Non-glass light and dark preserve original palettes even when a glass tone is configured.
        try {
            ui.runOnIdle {
                model.settings.setLiquidGlass(false)
                model.settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Dark))
                darkTheme = false
            }
            ui.waitForIdle()
            assertEquals(Color(0xFF1C1C1E), captured!!.barText)
            assertFalse(captured!!.dark)

            ui.runOnIdle {
                model.settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Light))
                darkTheme = true
            }
            ui.waitForIdle()
            assertEquals(Color.White, captured!!.barText)
            assertTrue(captured!!.dark)

            // Opt-in Liquid Glass resolves Auto against app theme, and honors Settings Light/Dark tone overrides.
            fun checkGlass(dark: Boolean, tone: GlassTone, expectLightGlass: Boolean) {
                ui.runOnIdle {
                    darkTheme = dark
                    model.settings.setLiquidGlass(true)
                    model.settings.setGlassAppearance(GlassAppearance(tone = tone))
                }
                ui.waitForIdle()
                assertEquals(liquidGlassChromePalette(light = expectLightGlass), captured)
                ui.onNodeWithText("Views").performScrollTo().assertIsDisplayed()
            }

            checkGlass(dark = false, tone = GlassTone.Auto, expectLightGlass = true)
            checkGlass(dark = true, tone = GlassTone.Auto, expectLightGlass = false)
            checkGlass(dark = true, tone = GlassTone.Light, expectLightGlass = true)
            checkGlass(dark = false, tone = GlassTone.Dark, expectLightGlass = false)
        } finally {
            ui.runOnIdle {
                model.settings.setLiquidGlass(false)
                model.settings.resetGlassAppearance()
            }
            ui.waitForIdle()
        }
    }

    @Test
    fun menuSheetToggleRowsExposeSwitchStateDescription() {
        host.get().setContent {
            SantiagoTheme("en", false) {
                Menu(model)
            }
        }
        ui.waitForIdle()

        val vehiclesRow = ui.onNodeWithText("Live vehicles")
        vehiclesRow.assert(isToggleable()).assertIsOff()
        assertEquals("Off", vehiclesRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        vehiclesRow.performClick()
        vehiclesRow.assertIsOn()
        assertEquals("On", vehiclesRow.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
    }

    @Test
    fun mapTopicsPopoverAndPlacesSheetShareInstantLayerStateAcrossRapidTogglesAndReEntry() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.addon("events", true)
        model.settings.addon("places", true)
        model.settings.toggleOverlays(true)
        model.settings.applyCommunitySettings(host.get())

        host.get().setContent {
            SantiagoTheme("en", false) {
                Column(Modifier.fillMaxSize()) {
                    CommunitySheet(
                        events = false,
                        center = bern.pos,
                        bounds = null,
                        onPlaces = {},
                        onDirections = {},
                        onClose = {},
                        onWeb = { _, _ -> },
                        modifier = Modifier.height(360.dp),
                    )
                    Box(Modifier.weight(1f).testTag("test-chrome-bar"), contentAlignment = Alignment.BottomCenter) {
                        MapBottomBar(model)
                    }
                }
            }
        }
        ui.waitForIdle()

        fun popoverRow(label: String) = ui.onNode(hasAnyAncestor(hasTestTag("test-chrome-bar")) and hasText(label))
        fun sheetRow(label: String) = ui.onNode(hasAnyAncestor(hasTestTag("community-places-list")) and hasText(label))

        // Open MapTopicsPopover over the live Places sheet.
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()

        popoverRow("Toilets").performScrollTo().assertIsSelected()
        sheetRow("Toilets").assertIsOn()

        // Rapid sequence inside MapTopicsPopover updates shared state & Places sheet immediately without closing
        // popover.
        popoverRow("Toilets").performClick()
        popoverRow("Toilets").performClick()
        popoverRow("Toilets").performClick()
        popoverRow("Health & emergency").performScrollTo().performClick()
        ui.waitForIdle()

        assertEquals(setOf("events", "water", "health"), communityLayersFlow(host.get()).value.on)
        popoverRow("Toilets").performScrollTo().assertIsNotSelected()
        popoverRow("Health & emergency").performScrollTo().assertIsSelected()

        ui.onNodeWithTag("community-places-list").performScrollToNode(hasText("Toilets"))
        sheetRow("Toilets").performScrollTo().assertIsOff()
        ui.onNodeWithTag("community-places-list").performScrollToNode(hasText("Health & emergency"))
        sheetRow("Health & emergency").performScrollTo().assertIsOn()

        // Toggling in Places sheet immediately updates the still-open MapTopicsPopover.
        ui.onNodeWithTag("community-places-list").performScrollToNode(hasText("Drinking water"))
        sheetRow("Drinking water").performScrollTo().performClick()
        ui.waitForIdle()
        assertEquals(setOf("events", "health"), communityLayersFlow(host.get()).value.on)
        popoverRow("Drinking water").performScrollTo().assertIsNotSelected()

        // Close and re-enter MapTopicsPopover: exact switches appear immediately on re-entry.
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()
        popoverRow("Toilets").performScrollTo().assertIsNotSelected()
        popoverRow("Drinking water").performScrollTo().assertIsNotSelected()
        popoverRow("Health & emergency").performScrollTo().assertIsSelected()
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun fanOutMenuOnCompactPhoneKeepsLabelsAndFabsWithinViewportAndOrdered() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)

        host.get().setContent {
            SantiagoTheme("en", false) {
                Box(Modifier.fillMaxSize()) {
                    MapButtons(model, Modifier.align(Alignment.TopEnd))
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithContentDescription("More").performClick()
        val expected =
            listOf(
                "Nearby departures" to "Nearby departures",
                "Saved" to "Saved",
                "Events and places" to "Show events and places",
                "Add-ons" to "Add-ons",
                "Settings" to "Settings",
                "Views" to "Views",
            )
        var prevTop = Float.NEGATIVE_INFINITY
        for ((label, fabDesc) in expected) {
            val pill = ui.onNodeWithText(label).assertIsDisplayed().fetchSemanticsNode()
            val fab = ui.onNodeWithContentDescription(fabDesc).assertIsDisplayed().fetchSemanticsNode()
            assertTrue(
                "$label pill must stay within 360dp viewport (${pill.boundsInRoot})",
                pill.boundsInRoot.left >= -0.5f && pill.boundsInRoot.right <= 360.5f,
            )
            assertTrue(
                "$fabDesc FAB must stay within 360dp viewport (${fab.boundsInRoot})",
                fab.boundsInRoot.left >= -0.5f && fab.boundsInRoot.right <= 360.5f,
            )
            assertTrue("$label pill must not overlap its FAB", pill.boundsInRoot.right <= fab.boundsInRoot.left + 1f)
            assertTrue(
                "$label pill must stay hidden from TalkBack",
                SemanticsProperties.HideFromAccessibility in pill.config,
            )
            assertTrue("$fabDesc must follow previous menu slot vertically", fab.boundsInRoot.top > prevTop)
            prevTop = fab.boundsInRoot.top
        }

        // Tapping the decorative label pill still opens Saved in 2 taps from the home map.
        ui.onNodeWithText("Saved").performClick()
        ui.runOnIdle { assertEquals(Panel.Saved, model.panel) }
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun smallPhoneLargeTextCornerMenuKeepsOrderTwoTapShortcutsAndBoundsClean() {
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
        model.settings.addon("events", true)
        model.settings.addon("places", true)

        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.6f)) {
                    Box(Modifier.fillMaxSize()) {
                        MapButtons(model, Modifier.align(Alignment.TopEnd))
                    }
                }
            }
        }
        ui.waitForIdle()

        val more = ui.onNodeWithContentDescription("More").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("More FAB must stay within 320dp viewport ($more)", more.left >= -0.5f && more.right <= 320.5f)

        ui.onNodeWithContentDescription("More").performClick()
        val orderedLabels =
            listOf(
                "Nearby departures",
                "Saved",
                "Events and places",
                "Add-ons",
                "Settings",
                "Views",
            )
        var prevTop = Float.NEGATIVE_INFINITY
        for (label in orderedLabels) {
            val bounds = ui.onNodeWithText(label).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            assertTrue(
                "$label must stay within 320dp viewport ($bounds)",
                bounds.left >= -0.5f && bounds.right <= 320.5f,
            )
            assertTrue("$label touch target must be >= 48dp ($bounds)", bounds.height >= 47.5f)
            assertTrue("$label must preserve menu order ($bounds vs prevTop=$prevTop)", bounds.top > prevTop)
            prevTop = bounds.top
        }

        // 2-tap shortcut to Nearby departures works directly at 320dp + 1.6x font scale.
        ui.onNodeWithText("Nearby departures").performClick()
        ui.runOnIdle { assertTrue(model.panel == Panel.Nearby || model.panel is Panel.Board) }

        // Re-open More and verify Views choices stay within 320dp.
        ui.runOnIdle { model.home() }
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Views").performScrollTo().performClick()
        for (choice in listOf("Normal", "Satellite", "3D terrain")) {
            val bounds =
                ui.onNodeWithText(choice).performScrollTo().assertIsDisplayed().fetchSemanticsNode().boundsInRoot
            assertTrue(
                "$choice must stay within 320dp viewport ($bounds)",
                bounds.left >= -0.5f && bounds.right <= 320.5f,
            )
        }
        ui.onNodeWithText("Satellite").performScrollTo().performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
    }

    @Test
    fun mapLayersPopoverSnapsWholeRowsShowsScrollCueAndUsesDistinctSatelliteIcon() {
        // Pure whole-row sizing holds across compact, phone, and tablet heights.
        for (height in listOf(412.dp, 640.dp, 780.dp, 892.dp, 1024.dp)) {
            for (glass in listOf(false, true)) {
                for (cue in listOf(false, true)) {
                    val listHeight =
                        topicsPopoverMaxListHeight(
                            screenHeight = height,
                            liquidGlass = glass,
                            reserveScrollCue = cue,
                        )
                    assertEquals(
                        "List height $listHeight for screen=$height glass=$glass cue=$cue must be a whole multiple of ${TOPIC_ROW_MIN_HEIGHT}",
                        0f,
                        listHeight.value % TOPIC_ROW_MIN_HEIGHT.value,
                        0.001f,
                    )
                    assertTrue(
                        "List height $listHeight must fit at least 2 rows",
                        listHeight >= TOPIC_ROW_MIN_HEIGHT * 2,
                    )
                }
            }
        }
        assertEquals(350.dp, topicsPopoverMaxListHeight(892.dp, liquidGlass = true, reserveScrollCue = true))

        model.settings.update(model.settings.prefs.copy(alternativeSettings = true))
        model.settings.toggleOverlays(false)

        host.get().setContent {
            SantiagoTheme("en", dark = true) {
                CompositionLocalProvider(
                    LocalLiquidGlassEnabled provides true,
                    LocalReducedMotion provides true,
                ) {
                    Box(Modifier.fillMaxSize()) {
                        QuickActions(model, null, Modifier.align(Alignment.BottomCenter))
                    }
                }
            }
        }
        ui.waitForIdle()

        // Distinct orbital Satellite icon replaces ambiguous stacked-layers icon.
        ui.onNodeWithContentDescription("Satellite").assertIsDisplayed()
        ui.onNodeWithTag(BAR_SATELLITE_ICON_TAG, useUnmergedTree = true).assertIsDisplayed()

        // Non-scrollable popover (few rows) hides scroll cue cleanly.
        ui.onNodeWithContentDescription("Maps").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithTag(TOPICS_LIST_TAG, useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithTag(TOPICS_SCROLL_CUE_TAG, useUnmergedTree = true).assertDoesNotExist()

        // Full community overlay set (24 rows) snaps to 7 exact whole rows (350dp) + bottom scroll cue.
        ui.runOnIdle {
            model.settings.addon("events", true)
            model.settings.addon("places", true)
            model.settings.addon("station-3d", true)
            model.settings.toggleOverlays(true)
            model.settings.applyCommunitySettings(host.get())
        }
        ui.waitForIdle()

        val popoverBounds =
            ui.onNodeWithTag(TOPICS_POPOVER_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val listBounds = ui.onNodeWithTag(TOPICS_LIST_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val cueNode =
            ui.onNodeWithTag(TOPICS_SCROLL_CUE_TAG, useUnmergedTree = true).assertIsDisplayed().fetchSemanticsNode()
        val cueBounds = cueNode.boundsInRoot

        assertEquals("Expected exact 7 whole 50dp rows in scrollable list", 350f, listBounds.height, 1.5f)
        assertTrue(
            "Scroll cue must sit below list (${cueBounds.top} >= ${listBounds.bottom})",
            cueBounds.top >= listBounds.bottom - 1f,
        )
        assertTrue(
            "Scroll cue must stay inside popover (${cueBounds.bottom} <= ${popoverBounds.bottom})",
            cueBounds.bottom <= popoverBounds.bottom + 1f,
        )
        assertFalse("Decorative scroll cue must not expose a click action", SemanticsActions.OnClick in cueNode.config)

        val seventhRowBounds = ui.onNodeWithText("Drinking water").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "7th row must fit wholly inside list without clipping (${seventhRowBounds.bottom} <= ${listBounds.bottom})",
            seventhRowBounds.bottom <= listBounds.bottom + 1f,
        )
        val eighthRowBounds = ui.onNodeWithText("Health & emergency").fetchSemanticsNode().boundsInRoot
        assertTrue(
            "8th row must not peek half-sliced into initial viewport (visible height=${eighthRowBounds.height})",
            eighthRowBounds.height <= 1f,
        )
        // Scrolling still reaches rows below the initial 7-row viewport cleanly.
        ui.onNodeWithText("Health & emergency").performScrollTo().assertIsDisplayed()
    }
}
