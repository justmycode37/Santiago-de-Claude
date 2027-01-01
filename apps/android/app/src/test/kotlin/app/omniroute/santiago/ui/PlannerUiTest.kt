package app.omniroute.santiago.ui

import android.Manifest
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.incoming.PanelLink
import app.omniroute.santiago.journeys.*
import app.omniroute.santiago.journeys.chosen
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.localClient
import app.omniroute.santiago.map.MapPopup
import app.omniroute.santiago.search.SEARCH_RESULTS_SURFACE_TAG
import app.omniroute.santiago.system.Fix
import app.omniroute.santiago.tracking.Follow
import java.io.File
import java.time.LocalDate
import kante.v1.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Exercises the actual Compose launcher offline. Inspection mode omits the native MapLibre GL surface only. Plans come
 * from a local engine session.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PlannerUiTest {
    @get:Rule val rules = SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner
    private val sent = java.util.concurrent.CopyOnWriteArrayList<PlanRequest>()
    private val bern = station("Bern", "7000", 46.9487, 7.4392)
    private val zurich = station("Zürich HB", "3000", 47.3782, 8.5402)

    private fun station(name: String, id: String, lat: Double, lon: Double): Place =
        Place.newBuilder()
            .setName(name)
            .setId("st:Parentch:1:sloid:$id")
            .setPos(coord(lat, lon))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    private fun offer(): PlanResponse {
        val seconds = (System.currentTimeMillis() / 1000).toInt()
        fun quay(p: Place, label: String) =
            Quay.newBuilder()
                .setStationName(p.name)
                .setStationId(p.id)
                .setId(p.id.removePrefix("st:Parent") + ":0:" + label)
                .setPos(p.pos)
                .setLabel(label)
        val leg =
            ride("test-ic", seconds + 900 - T, seconds + 4300 - T) {
                setLine(testLine(Mode.MODE_RAIL, "IC", "1", "SBB"))
                setHeadsign("St. Gallen")
                setServiceDate(LocalDate.now(swissZone).toString())
                setFrom(from.toBuilder().setQuay(quay(bern, "7")))
                setTo(to.toBuilder().setQuay(quay(zurich, "12")))
            }
        return PlanResponse.newBuilder().setFrom(bern).setTo(zurich).addJourneys(trip("trip-1", leg)).build().chosen()
    }

    private val baseTime = (System.currentTimeMillis() / 1000).toInt()
    private val tramLine = testLine(Mode.MODE_TRAM, "T", "9", "BERNMOBIL")

    private fun boardQuay(stop: Place, label: String) =
        Quay.newBuilder()
            .setStationName(stop.name)
            .setStationId(stop.id)
            .setLabel(label)
            .setId(stop.id.removePrefix("st:Parent") + ":0:" + label)
            .setPos(stop.pos)
            .setAccess(if (label == "A") QuayAccess.QUAY_ACCESS_AUTONOMOUS else QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE)
            .build()

    private fun board(): DeparturesResponse =
        DeparturesResponse.newBuilder()
            .setStation(bern)
            .setRealtime(true)
            .apply {
                listOf("A" to "Wabern", "B" to "Wankdorf Bahnhof").forEachIndexed { i, (label, headsign) ->
                    val q = boardQuay(bern, label)
                    addQuays(q)
                    val dep = baseTime + 300 + i * 180
                    addDepartures(
                        Departure.newBuilder()
                            .setTripId("tram-$label")
                            .setSeq(1)
                            .setServiceDate(LocalDate.now(swissZone).toString())
                            .setHeadsign(headsign)
                            .setQuayId(q.id)
                            .setDep(dep)
                            .setAimedDep(dep - 120)
                            .setLine(tramLine)
                            .setLive(true),
                    )
                }
            }
            .build()

    private fun tram(): Trip {
        val destination = station("Wabern", "7051", 46.9289, 7.4488)
        return Trip.newBuilder()
            .setTripId("tram-A")
            .setServiceDate(LocalDate.now(swissZone).toString())
            .setLine(tramLine)
            .setHeadsign("Wabern")
            .addCalls(
                StopCall.newBuilder()
                    .setSeq(1)
                    .setDep(baseTime + 300)
                    .setAimedDep(baseTime + 180)
                    .setLive(true)
                    .setQuay(boardQuay(bern, "A")),
            )
            .addCalls(
                StopCall.newBuilder().setSeq(2).setArr(baseTime + 900).setQuay(boardQuay(destination, "D")),
            )
            .build()
    }

    private fun api() = localClient { method, bytes ->
        when (val name = method) {
            "Search" -> {
                val text = SearchRequest.parseFrom(bytes).q
                SearchResponse.newBuilder().addResults(if (text.startsWith("Ber")) bern else zurich).build()
            }
            "Plan" -> {
                sent += PlanRequest.parseFrom(bytes)
                offer()
            }
            "Departures" -> board()
            "GetTrip" -> {
                if (TripRequest.parseFrom(bytes).id == "tram-A") tram()
                else throw java.io.IOException("Trip unavailable")
            }
            else -> throw java.io.IOException("Offline test has no fixture for $name")
        }
    }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        model = Planner(activity.application, api())
        model.ready = true
        model.settings.completeIntro()
        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(model.settings.language, model.settings.theme == "dark") {
                    Santiago(model, model.settings.theme == "dark")
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun screenshot(name: String) {
        val dest = System.getProperty("santiago.uiDir")?.let(::File) ?: return
        dest.mkdirs()
        val bitmap = ui.onRoot().captureToImage().asAndroidBitmap()
        File(dest, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun assertNoPlan() {
        assertTrue(sent.isEmpty())
    }

    private fun awaitPlan() {
        ui.waitUntil(12_000) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            model.plan != null || model.planError != null
        }
        ui.runOnIdle {
            assertNull(model.planError)
            assertTrue(sent.isNotEmpty())
            for (request in sent) {
                assertTrue(request.from.hasPos() && !request.from.hasId())
                assertTrue(request.to.id.startsWith("st:") && request.to.hasPos())
                assertFalse(request.from.hasName() || request.to.hasName())
            }
        }
    }

    @Test
    fun holdingTheMapChangesNothingUntilAnEndIsChosen() {
        val popup = MapPopup()
        val point = bern.pos
        ui.runOnIdle {
            model.lockPosition = true
            model.faceForward = true
            host.get().setContent {
                SantiagoTheme("en", false) {
                    MapPressMenu(
                        model,
                        popup,
                        top = 70.dp,
                        bottom = 240.dp,
                        modifier = androidx.compose.ui.Modifier.fillMaxSize(),
                    )
                }
            }
            popup.press(point)
            popup.anchor = androidx.compose.ui.unit.IntOffset(180, 332)
        }
        ui.onNodeWithText("From here").assertIsDisplayed()
        ui.onNodeWithText("To here").assertIsDisplayed()
        ui.runOnIdle {
            host.get().onBackPressedDispatcher.onBackPressed()
            assertNull(popup.point)
            assertTrue(model.lockPosition)
            assertTrue(model.faceForward)
            assertNull(model.origin)
            assertNull(model.destination)
            assertNull(model.panel)
        }
        ui.onNodeWithText("From here").assertDoesNotExist()
        ui.runOnIdle {
            popup.press(point)
            popup.anchor = androidx.compose.ui.unit.IntOffset(180, 332)
        }
        ui.onNodeWithText("From here").performClick()
        ui.runOnIdle {
            assertEquals(point, model.origin?.pos)
            assertNull(popup.point)
            assertFalse(model.lockPosition)
            assertNoPlan()
        }
    }

    @Test
    fun aDropOutsideCoverageDoesNotReplaceTheExistingTripOrDismissPicking() {
        ui.runOnIdle {
            model.origin = bern
            model.pinTarget = false
            model.dropped(coord(48.8, 9.0), start = false)
            assertEquals(false, model.pinTarget)
            assertEquals(bern, model.origin)
            assertNull(model.destination)
            assertNoPlan()
        }
    }

    @Test
    fun backFromTwoDifferentCardsRestoresTheExpandedCategoryList() {
        ui.runOnIdle {
            model.search(false)
            model.showCategory(
                app.omniroute.santiago.search.Category("Toilets", listOf("wc"), listOf("amenity=toilets")),
            )
            val list = model.panel
            model.sheetFraction = .97f
            val pin =
                Place.newBuilder()
                    .setName("Toilets")
                    .setKind(PlaceKind.PLACE_KIND_POI)
                    .setPos(coord(46.948, 7.44))
                    .build()
            model.show(pin)
            assertEquals(.45f, model.sheetFraction)
            model.sheetFraction = .12f
            model.push(Panel.Settings)
            model.push(Panel.Language)
            model.back()
            model.back()
            assertEquals(.12f, model.sheetFraction)
            model.show(pin.toBuilder().setName("Accessible toilets").build())
            assertEquals(.45f, model.sheetFraction)
            model.back()
            assertSame(list, model.panel)
            assertEquals(.97f, model.sheetFraction)
            model.back()
        }
    }

    @Test
    fun theTappedClockSeedsOnlyThisEditorAndCancelPreservesThePlan() {
        val dep = (System.currentTimeMillis() / 1000L).toInt() + 1_800
        ui.runOnIdle {
            model.time = dep
            model.arriveBy = false
            model.sheetFraction = .97f
            model.editJourneyTime(dep + 3600, true)
        }
        ui.onNodeWithTag("trip-time-mode-arr").assertIsSelected()
        ui.runOnIdle {
            assertEquals(.97f, model.sheetFraction)
            model.back()
            assertEquals(dep, model.time)
            assertFalse(model.arriveBy)
            assertEquals(.97f, model.sheetFraction)
            assertNull(model.tappedTime)
        }
        ui.onNodeWithTag("trip-time-mode-arr").assertDoesNotExist()
        ui.runOnIdle { model.push(Panel.Time) }
        ui.onNodeWithTag("trip-time-mode-dep").assertIsSelected()
    }

    @Test
    fun leavingStationOrCameraKeepsTheBoardHeightAndTheMapYouWereLookingAt() {
        ui.runOnIdle {
            model.show(bern, "6")
            val parent = model.panel
            val before = model.camera
            val visiblePins = listOf(bern, zurich)
            model.pins = visiblePins
            model.sheetFraction = .97f
            for (overlay in listOf(Panel.Station(bern.id), Panel.Addon("ar"))) {
                model.push(overlay)
                assertTrue(model.panel.overMap)
                assertEquals(.97f, model.sheetFraction)
                model.back()
                assertSame(parent, model.panel)
                assertSame(before, model.camera)
                assertEquals(.97f, model.sheetFraction)
                assertEquals(visiblePins, model.pins)
            }
        }
    }

    @Test
    fun openingAPlaceOnlyRevealsItAndPlanningMovesOnceForTheCompleteRoute() {
        val cafe =
            Place.newBuilder().setName("Café").setKind(PlaceKind.PLACE_KIND_POI).setPos(coord(46.9489, 7.4393)).build()
        ui.runOnIdle {
            model.show(cafe)
            assertTrue(requireNotNull(model.camera).revealOnly)
            assertEquals(cafe.pos, model.camera?.target)
            model.back()
            model.choose(bern, start = true)
            val before = requireNotNull(model.camera)
            assertEquals(bern.pos, before.target)
            assertFalse(before.revealOnly)
            model.choose(zurich)
            assertFalse(model.camera?.target == zurich.pos)
        }
        awaitPlan()
        ui.runOnIdle {
            assertTrue(requireNotNull(model.camera).fit)
            assertFalse(requireNotNull(model.camera).revealOnly)
        }
    }

    @Test
    fun clearingStartHidesTheOldRouteWhileWaitingForLocation() {
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        ui.onNodeWithContentDescription("Start from where you are").performClick()
        ui.runOnIdle {
            assertNull(model.origin)
            assertEquals(zurich, model.destination)
            assertEquals(Locate.Start, model.waitingFor)
            assertNull(model.active)
            assertNull(model.plan)
            assertNull(model.plannedFrom)
            assertEquals(1, sent.size)
            assertFalse(Panel.Results in model.stack)
        }
    }

    @Test
    fun clearingAnOriginWithoutADestinationLeavesTheCurrentSheetAlone() {
        ui.runOnIdle {
            model.origin = bern
            model.push(Panel.Board(bern))
            model.clearStart()
            assertNull(model.origin)
            assertNull(model.waitingFor)
            assertEquals(Panel.Board(bern), model.panel)
        }
    }

    @Test
    fun cancellingMapPinAfterLocationDenialRestoresTheOriginalCamera() {
        ui.runOnIdle {
            model.center = bern.pos
            model.zoom = 14.5
            model.bearing = 37.0
            model.tilt = 31.0
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        val fit = ui.runOnIdle {
            val camera = requireNotNull(model.camera)
            assertTrue(camera.fit)
            model.center = coord(47.1635, 7.9897)
            model.zoom = 7.6
            model.bearing = 0.0
            model.tilt = 0.0
            camera.id
        }
        ui.onNodeWithContentDescription("Start from where you are").performClick()
        ui.runOnIdle {
            assertEquals(Locate.Start, model.waitingFor)
            model.locationDenied()
            assertEquals(Panel.Search(true), model.panel)
        }
        ui.onNodeWithContentDescription("Choose on map").performClick()
        ui.runOnIdle {
            assertEquals(true, model.pinTarget)
            assertNull(model.panel)
            host.get().onBackPressedDispatcher.onBackPressed()
        }
        ui.runOnIdle {
            assertNull(model.pinTarget)
            assertNull(model.panel)
            assertEquals(zurich, model.destination)
            assertEquals(1, sent.size)
            val camera = requireNotNull(model.camera)
            assertEquals(bern.pos, camera.target)
            assertTrue(camera.id > fit)
            assertEquals(14.5, requireNotNull(camera.zoom), 0.0)
            assertEquals(37.0, requireNotNull(camera.bearing), 0.0)
            assertEquals(31.0, requireNotNull(camera.tilt), 0.0)
        }
    }

    private fun clearStartOnOuting(sport: Panel.Addon) {
        ui.runOnIdle {
            model.settings.addon(sport.id, true)
            model.center = bern.pos
            model.zoom = 14.5
            model.push(sport)
            model.origin = bern
            model.sportDirections(zurich)
        }
        awaitPlan()
        ui.onNodeWithContentDescription("Start from where you are").performClick()
        ui.runOnIdle { assertEquals(Locate.Start, model.waitingFor) }
    }

    private fun pressBack() {
        ui.runOnIdle { host.get().onBackPressedDispatcher.onBackPressed() }
        ui.waitForIdle()
    }

    @Test
    fun closingThePlannerWhileWaitingForAReplacementStartReturnsToTheOuting() {
        val sport = Panel.Addon("mtb")
        clearStartOnOuting(sport)
        ui.onNodeWithText("Close").performClick()
        ui.runOnIdle {
            assertSame(sport, model.panel)
            assertNull(model.waitingFor)
            assertNull(model.destination)
            assertEquals(bern.pos, model.camera?.target)
            assertEquals(14.5, model.camera?.zoom)
            assertEquals(1, sent.size)
        }
    }

    @Test
    fun backAfterClosingOptionsStillReturnsToTheOuting() {
        val sport = Panel.Addon("ski")
        clearStartOnOuting(sport)
        ui.onNodeWithText("Options").performClick()
        ui.runOnIdle { assertEquals(Panel.Options, model.panel) }
        pressBack()
        ui.runOnIdle { assertNull(model.panel) }
        pressBack()
        ui.runOnIdle {
            assertSame(sport, model.panel)
            assertFalse(host.get().isFinishing)
            assertNull(model.waitingFor)
        }
    }

    @Test
    fun denyingTheReplacementStartKeepsTheOutingAboveGuidance() {
        val app = host.get().application
        val sport = Panel.Addon("mtb")
        try {
            ui.runOnIdle {
                Follow.start(app, offer().journeysList.single(), bern.name, zurich.name)
                model.openGuidance()
            }
            clearStartOnOuting(sport)
            ui.runOnIdle {
                assertEquals(Panel.FollowRide, model.panel)
                model.locationDenied()
                assertEquals(Panel.Search(true), model.panel)
            }
            pressBack()
            ui.runOnIdle {
                assertSame(sport, model.panel)
                assertTrue(model.back())
                assertEquals(Panel.FollowRide, model.panel)
                assertNotNull(Follow.state.value)
                assertEquals(1, sent.size)
            }
        } finally {
            Follow.stop(app)
        }
    }

    @Test
    fun cancellingTheWaitForAReplacementStartReturnsToTheOriginalMap() {
        ui.runOnIdle {
            model.center = bern.pos
            model.zoom = 14.5
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        ui.onNodeWithContentDescription("Start from where you are").performClick()
        ui.runOnIdle {
            assertEquals(Locate.Start, model.waitingFor)
            model.locationDenied()
            assertEquals(Panel.Search(true), model.panel)
            assertTrue(model.back())
            assertNull(model.panel)
            assertEquals(bern.pos, model.camera?.target)
            assertEquals(14.5, model.camera?.zoom)
        }
    }

    @Test
    fun aLatePositionAfterClearingStartDoesNotCoverTheBoard() {
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        ui.onNodeWithContentDescription("Start from where you are").performClick()
        ui.runOnIdle {
            assertEquals(Locate.Start, model.waitingFor)
            model.show(bern)
            org.robolectric.Shadows.shadowOf(host.get().application)
                .grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
            model.position(Fix(bern.pos, 15f, SystemClock.elapsedRealtime(), null, null))
            assertEquals(Panel.Board(bern), model.panel)
            assertNull(model.waitingFor)
            assertEquals(1, sent.size)
        }
    }

    @Test
    fun clearingTheDestinationAfterCancellingLocateStillRestoresTheOriginalMap() {
        ui.runOnIdle {
            model.center = bern.pos
            model.zoom = 14.5
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        ui.onNodeWithContentDescription("Start from where you are").performClick()
        ui.onNodeWithContentDescription("Show my location").performClick()
        ui.runOnIdle {
            assertEquals(Locate.Center, model.waitingFor)
            assertTrue(model.back())
        }
        ui.onNodeWithContentDescription("Clear the destination").performClick()
        ui.runOnIdle {
            assertEquals(bern.pos, model.camera?.target)
            assertEquals(14.5, model.camera?.zoom)
        }
    }

    @Test
    fun showingTheSameStartSearchKeepsThePendingLocationRequest() {
        ui.runOnIdle {
            org.robolectric.Shadows.shadowOf(host.get().application)
                .grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
            model.destination = zurich
            model.search(true)
        }
        ui.onNode(
                hasText("Your location") and
                    hasClickAction() and
                    hasAnyAncestor(hasTestTag(SEARCH_RESULTS_SURFACE_TAG)),
            )
            .performClick()
        ui.runOnIdle {
            assertEquals(Locate.Start, model.waitingFor)
            model.push(Panel.Search(true))
            assertEquals(Locate.Start, model.waitingFor)
            model.position(Fix(bern.pos, 15f, SystemClock.elapsedRealtime(), null, null))
        }
        awaitPlan()
        ui.runOnIdle {
            assertEquals(bern.pos, sent.single().from.pos)
            assertEquals(zurich.id, sent.single().to.id)
        }
    }

    @Test
    fun clearingStartAboveGuidanceResumesFollowingTheTrip() {
        val app = host.get().application
        try {
            ui.runOnIdle {
                Follow.start(app, offer().journeysList.single(), bern.name, zurich.name)
                model.openGuidance()
                model.origin = bern
                model.choose(zurich)
            }
            awaitPlan()
            ui.onNodeWithContentDescription("Start from where you are").performClick()
            ui.runOnIdle {
                assertEquals(Panel.FollowRide, model.panel)
                assertTrue(model.lockPosition && model.faceForward)
            }
        } finally {
            Follow.stop(app)
        }
    }

    @Test
    fun accessibilityChangesReplaceTheCurrentPlanEvenThroughSettings() {
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        assertFalse(sent.last().options.wheelchair)
        ui.runOnIdle {
            model.push(Panel.Settings)
        }
        chooseWheelchairInSettings()
        ui.runOnIdle { assertTrue(model.back()) }
        awaitPlan()
        assertTrue(sent.last().options.wheelchair)
        assertEquals(Stairs.STAIRS_NEVER, sent.last().options.stairs)
        ui.runOnIdle {
            assertEquals(listOf(Panel.Results), model.stack.toList())
            model.push(Panel.Settings)
            model.settings.reset()
            model.back()
        }
        awaitPlan()
        assertFalse(sent.last().options.wheelchair)
    }

    @Test
    fun reopeningTheWidgetStationPreservesTheBoardAndItsPlatform() {
        ui.runOnIdle {
            model.push(Panel.Nearby)
            model.show(bern)
            val open = model.panel as Panel.Board
            open.filter = "7"
            // A lookup through the widget uses a different Place message.
            model.show(bern.toBuilder().setDetail("Bern, station").build())
            assertSame(open, model.panel)
            assertEquals("7", (model.panel as Panel.Board).filter)
            model.back()
            assertEquals(Panel.Nearby, model.panel)
            model.home()
        }
    }

    @Test
    fun closeFromDetailsClearsTheJourneyWhileTheHandleOwnsCollapse() {
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        ui.onNodeWithContentDescription("How to travel").assertDoesNotExist()
        ui.onNodeWithContentDescription("Show on map").assertDoesNotExist()
        ui.onNodeWithContentDescription("Collapse").assertExists()
        ui.onNodeWithContentDescription("Close journey").assertIsDisplayed()
        ui.runOnIdle { model.details(model.active!!) }
        ui.onNodeWithContentDescription("Show on map").assertDoesNotExist()
        ui.onNodeWithContentDescription("Close journey").performClick()
        ui.runOnIdle {
            assertNull(model.panel)
            assertNull(model.destination)
            assertNull(model.plan)
        }
    }

    @Test
    fun closingFullHeightDetailsReturnsToTheSingleSearchPill() {
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        ui.onNodeWithText("Where to?").assertIsDisplayed()
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        ui.runOnIdle {
            model.details(model.active!!)
            model.sheetFraction = 1f
        }
        ui.onNodeWithContentDescription("Swap start and destination").assertDoesNotExist()
        ui.onNodeWithContentDescription("Close journey").performClick()
        ui.onNodeWithText("Search places").assertIsDisplayed()
        ui.onNodeWithText("Where to?").assertDoesNotExist()
    }

    @Test
    fun aTemporaryPlanReturnsToGuidanceAndEditingGuidanceKeepsTheTrip() {
        ui.runOnIdle {
            model.origin = bern
            model.destination = zurich
            model.showResults(whileFollowing = true)
            assertEquals(listOf(Panel.FollowRide, Panel.Results), model.stack.toList())
            assertFalse(model.editingGuidance)
            model.back()
            assertEquals(Panel.FollowRide, model.panel)
            assertTrue(model.lockPosition && model.faceForward)
            model.showResults(whileFollowing = true)
            model.push(Panel.Details)
            model.closeResults()
            assertEquals(listOf(Panel.FollowRide), model.stack.toList())
            model.push(Panel.Details)
            model.closeResults()
            assertEquals(Panel.FollowRide, model.panel)
            model.push(Panel.Details)
            model.push(Panel.Options)
            assertTrue(model.editingGuidance)
            model.applyTravelPreferences(model.settings.prefs.copy(wheelchair = true))
            assertEquals(listOf(Panel.FollowRide, Panel.Details), model.stack.toList())
            assertTrue(model.settings.prefs.wheelchair)
            assertNoPlan()
            model.push(Panel.FollowRide)
            assertEquals(1, model.stack.count { it == Panel.FollowRide })
            model.home()
        }
    }

    @Test
    fun aTripToTheSlopesReturnsToTheSameAreaOverTheOriginalJourney() {
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        val original = model.plan
        val session = Panel.Addon("ski")
        ui.runOnIdle {
            model.settings.addon("ski", true)
            model.push(session)
            assertNotNull(session.sportsMemory)
            model.sportDirections(bern)
            assertEquals(Panel.Results, model.panel)
        }
        awaitPlan()
        ui.runOnIdle { model.updateTime(1_800_000_000, false) }
        awaitPlan()
        ui.runOnIdle {
            model.closeResults()
            assertSame(session, model.panel)
            assertEquals(zurich, model.destination)
            assertEquals(original, model.plan)
            assertNull(model.time)
            model.back()
            assertEquals(Panel.Results, model.panel)
            assertEquals(original, model.plan)
        }
    }

    @Test
    fun cancellingLocationOrPickingAManualStartKeepsTheBikeAreaButASeparateTripDoesNot() {
        val session = Panel.Addon("mtb")
        ui.runOnIdle {
            model.settings.addon("mtb", true)
            model.push(session)
            model.sportDirections(zurich)
            assertNotNull(model.waitingFor)
            model.back()
            assertSame(session, model.panel)
            model.sportDirections(zurich)
            model.locationDenied()
            assertEquals(Panel.Search(true), model.panel)
            model.back()
            assertSame(session, model.panel)
            model.sportDirections(zurich)
            model.locationDenied()
            model.choose(bern, start = true)
        }
        awaitPlan()
        ui.runOnIdle {
            model.back()
            assertSame(session, model.panel)
            assertNull(model.destination)
            assertNull(model.origin)
            model.origin = bern
            model.sportDirections(zurich)
            model.choose(bern)
            model.back()
            assertNull(model.panel)
        }
    }

    @Test
    fun missingFixUsesTheChosenMapCentreBeforeFlyingToTheDestination() {
        val chosen = coord(46.951, 7.442)
        ui.runOnIdle {
            model.center = chosen
            model.zoom = 14.0
            model.mapGesture()
            model.choose(zurich)
            assertEquals(Locate.PlanStart(chosen), model.waitingFor)
            model.center = zurich.pos
            model.locationDenied(timedOut = true)
            assertEquals("Map centre", model.origin?.name)
        }
        awaitPlan()
        val request = sent.single()
        assertEquals(chosen, request.from.pos)
        assertFalse(request.from.hasName())
        assertEquals(zurich.id, request.to.id)
    }

    @Test
    fun missingFixNeverUsesTheDefaultViewARegionOrTheDestination() {
        ui.runOnIdle {
            for ((point, level, moved) in
                listOf(
                    Triple(bern.pos, 13.0, false),
                    Triple(bern.pos, 10.9, true),
                    Triple(coord(47.3783, 8.5402), 16.0, true),
                )) {
                model.resetRoute()
                model.center = point
                model.zoom = level
                if (moved) model.mapGesture()
                model.choose(zurich)
                assertEquals(Locate.PlanStart(null), model.waitingFor)
                model.locationDenied()
                assertEquals(Panel.Search(true), model.panel)
                assertNull(model.origin)
                assertEquals(zurich, model.destination)
            }
            model.back()
            model.swap()
            assertEquals(zurich, model.origin)
            assertNull(model.destination)
            assertEquals(Panel.Search(false), model.panel)
            assertNoPlan()
        }
    }

    @Test
    fun explicitLocationAndManualStartNeverUseAFallbackMapPoint() {
        ui.runOnIdle {
            model.destination = zurich
            model.center = bern.pos
            model.mapGesture()
            model.locate(Locate.Start)
            model.locationDenied()
            assertEquals(Panel.Search(true), model.panel)
            assertNull(model.origin)
            model.back()
            model.route()
            assertNotNull(model.waitingFor)
            model.search(true, "Luzern")
            assertNull(model.waitingFor)
            model.locationDenied()
            assertEquals("Luzern", model.query)
            assertNoPlan()
        }
    }

    private fun awaitNearest() {
        ui.waitUntil(12_000) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            !model.findingBoard
        }
    }

    @Test
    fun tappingABaseMapStopUsesItsNumberThenOnlyAVeryCloseFallback() {
        ui.runOnIdle { model.mapStation("8507000", coord(47.378, 8.540)) }
        awaitNearest()
        ui.runOnIdle {
            assertEquals(bern.id, (model.panel as Panel.Board).station.id)
            model.back()
            model.mapStation("9912345", bern.pos)
        }
        awaitNearest()
        ui.runOnIdle {
            val close = (model.panel as Panel.Board).station
            assertTrue(close.name.startsWith("Bern") && close.hasDistM() && close.distM <= 150)
            model.back()
            model.mapStation("9912345", coord(46.45, 6.64))
        }
        awaitNearest()
        ui.runOnIdle { assertFalse(model.panel is Panel.Board) }
    }

    @Test
    fun departuresUsesTheMapWithoutPermissionAndKeepsNearbyAlternatives() {
        ui.runOnIdle {
            model.center = bern.pos
            model.search(false, role = "work")
            model.launchDepartures()
        }
        awaitNearest()
        ui.runOnIdle {
            val selected = (model.panel as Panel.Board).station
            assertTrue(selected.name.startsWith("Bern"))
            assertTrue(selected.hasDistM() && selected.distM <= 1_000)
            model.back()
            assertEquals(Panel.Nearby, model.panel)
            assertNull(model.waitingFor)
        }
    }

    @Test
    fun departuresAcceptsAFreshFixUnlessAnotherActionWins() {
        org.robolectric.Shadows.shadowOf(host.get().application)
            .grantPermissions(Manifest.permission.ACCESS_COARSE_LOCATION)
        ui.runOnIdle {
            model.center = bern.pos
            model.launchDepartures()
            assertTrue(model.findingBoard)
            model.position(Fix(zurich.pos, 20f, SystemClock.elapsedRealtime(), null, null))
        }
        awaitNearest()
        ui.runOnIdle {
            assertTrue((model.panel as Panel.Board).station.name.startsWith("Zürich"))
            model.back()
            model.fix = null
            model.launchDepartures()
            assertTrue(model.findingBoard)
            model.search(false)
            assertFalse(model.findingBoard)
            model.position(Fix(zurich.pos, 20f, SystemClock.elapsedRealtime(), null, null))
            assertEquals(Panel.Search(false), model.panel)
            model.back()
            model.fix = null
            model.launchDepartures()
            model.mapGesture()
            assertFalse(model.findingBoard)
            assertEquals(Panel.Nearby, model.panel)
        }
    }

    @Test
    fun outOfAreaGpsLeavesTheMapInPlaceAndLetsYouChooseAStart() {
        org.robolectric.Shadows.shadowOf(host.get().application)
            .grantPermissions(Manifest.permission.ACCESS_COARSE_LOCATION)
        ui.runOnIdle {
            val now = SystemClock.elapsedRealtime()
            val outside = Fix(coord(39.237, -123.15), 5f, now, null, null)
            model.position(Fix(bern.pos, 10f, now - 5, null, null))
            model.locate(Locate.Center)
            val camera = model.camera
            assertTrue(model.lockPosition)
            model.position(outside)
            assertNull(model.fix)
            assertFalse(model.lockPosition)
            model.locate(Locate.Center)
            assertNull(model.waitingFor)
            assertEquals(camera, model.camera)
            model.choose(zurich)
            assertNull(model.waitingFor)
            assertEquals(Panel.Search(true), model.panel)
            assertNoPlan()
            model.position(Fix(bern.pos, 5f, now - 1, null, null))
            assertNull(model.fix) // stale callback
            model.position(Fix(bern.pos, 5f, now + 1, null, null))
            assertEquals(bern.pos, model.fix?.point)
            assertEquals(Panel.Search(true), model.panel)
        }
    }

    @Test
    fun searchPinUsesTheEndpointOrSavedRoleBeingPicked() {
        ui.runOnIdle {
            model.search(true)
            model.placeTapped(bern)
            assertEquals(bern, model.origin)
            assertNull(model.destination)
            assertNull(model.panel)
            model.search(false, role = "work")
            model.placeTapped(zurich)
            assertEquals(zurich, model.library.places.first { it.role == "work" }.place)
            assertEquals(bern, model.origin)
            assertNull(model.destination)
            assertNull(model.panel)
        }
    }

    @Test
    fun shortcutsDiscardOldTimeStartAndOpenRoleEditor() {
        ui.runOnIdle {
            model.library.savePlace(zurich, "work")
            model.library.remember(zurich, bern)
            val recent = model.library.recents.single()
            model.time = 1_900_000_000
            model.arriveBy = true
            model.origin = zurich
            model.search(false, role = "home")
            model.launchShortcut("recent", recent.id)
            assertEquals(Panel.Results, model.panel)
            assertNull(model.time)
            assertFalse(model.arriveBy)
            assertTrue(model.library.places.none { it.role == "home" })
        }
        awaitPlan()
        val request = sent.single()
        assertFalse(request.from.hasId())
        assertEquals(bern.pos, request.from.pos)
        assertEquals(bern.id, model.plannedFrom?.id)
        assertEquals(zurich.id, request.to.id)
        ui.runOnIdle {
            model.time = 1_900_000_000
            model.launchShortcut("work")
            assertNull(model.time)
            assertNull(model.origin)
            assertNull(model.onboard)
            assertEquals(zurich, model.destination)
            model.resetRoute()
            model.settings.update(model.settings.prefs.copy(searchHistory = false))
            model.push(Panel.Saved)
        }
        ui.onNodeWithText("Search history").assertDoesNotExist()
    }

    @Test
    fun panelHandleAnnouncesItsNextActionAndCanBeUsedWithoutDragging() {
        ui.runOnIdle { model.push(Panel.Nearby) }
        ui.onNodeWithContentDescription("Collapse").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.sheetFraction < .35f) }
        ui.onNodeWithContentDescription("Expand").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.sheetFraction > .35f) }
        ui.onNodeWithContentDescription("Collapse").assertIsDisplayed()
    }

    private fun chooseWheelchairInSettings() {
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Stairs and access"))
        ui.onNodeWithText("Stairs and access").performScrollTo().performClick()
        ui.onNodeWithText("Wheelchair accessible").performClick()
    }

    @Test
    fun launchAndMenu() {
        ui.onNodeWithText("Search places").assertIsDisplayed()
        ui.onNodeWithText("Your location").assertDoesNotExist()
        ui.onNodeWithContentDescription("Maps").assertDoesNotExist()
        screenshot("home")
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Views").assertIsDisplayed().performClick()
        ui.onNodeWithText("Satellite").assertIsDisplayed().performClick()
        ui.runOnIdle { assertTrue(model.satellite) }
        ui.onNodeWithContentDescription("More").performClick()
        screenshot("menu")
        ui.onNodeWithText("Settings").performClick()
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Dark"))
        ui.onNodeWithText("Dark").performScrollTo().performClick()
        ui.runOnIdle { assertEquals("dark", model.settings.theme) }
        screenshot("settings-dark")
        chooseWheelchairInSettings()
        ui.runOnIdle {
            assertTrue(model.settings.prefs.wheelchair)
            assertEquals(Stairs.STAIRS_NEVER, model.settings.prefs.options().stairs)
        }
    }

    @Test
    fun journeyFromTwoSearchesIsSavedAndRestored() {
        fun find(label: String, query: String, choice: String) {
            ui.onNodeWithText(label).performClick()
            ui.onNode(hasSetTextAction()).performTextInput(query)
            ui.waitUntil(12_000) { model.searchReply?.items?.any { it.name == choice } == true }
            ui.onAllNodesWithText(choice).onFirst().performClick()
            ui.waitForIdle()
        }
        ui.onNodeWithContentDescription("Choose where the trip starts").performClick()
        find("Your location", "Ber", "Bern")
        ui.runOnIdle { assertEquals("Bern", model.origin?.name) }
        find("Where to?", "Züri", "Zürich HB")
        ui.runOnIdle {
            assertEquals("Zürich HB", model.destination?.name)
            assertEquals(Panel.Results, model.panel)
        }
        awaitPlan()
        ui.runOnIdle {
            assertNull(model.planError)
            assertEquals("trip-1", model.active!!.id)
        }
        screenshot("results")
        ui.onAllNodesWithText("IC 1", substring = true, useUnmergedTree = true).onLast().performClick()
        ui.waitUntil(3000) { model.panel == Panel.Details }
        ui.onNodeWithText("Start").assertIsDisplayed()
        screenshot("details")
        ui.onNodeWithContentDescription("Save journey").performClick()
        ui.runOnIdle {
            model.library.load()
            assertEquals(1, model.library.trips.size)
            assertEquals(zurich.name, model.library.trips.single().trip.to.name)
            assertTrue(model.back())
            assertEquals(Panel.Results, model.panel)
        }
    }

    private fun awaitText(label: String) {
        ui.waitUntil(8_000) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            ui.onAllNodesWithText(label, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test
    fun departuresNearbyOfferTheWidget() {
        ui.runOnIdle {
            model.push(Panel.Nearby)
            model.show(bern)
        }
        ui.waitForIdle()
        ui.onNodeWithContentDescription("Refresh").assertExists()
        ui.onNodeWithContentDescription("Add to home screen").assertExists()
    }

    @Test
    fun departureBoardToTripAndBackKeepsTheBoard() {
        ui.runOnIdle { model.show(bern) }
        awaitText("Wabern")
        ui.onNodeWithContentDescription("Add to home screen").assertExists()
        awaitText("Wankdorf Bahnhof")
        ui.onNodeWithText("Live times").assertExists()
        ui.onNodeWithText("Timetable only").assertDoesNotExist()
        screenshot("board")
        ui.onNodeWithText("Step-free boarding").performClick()
        ui.onNodeWithText("Wankdorf Bahnhof", useUnmergedTree = true).assertDoesNotExist()
        ui.onNodeWithText("Wabern", useUnmergedTree = true).performClick()
        ui.waitUntil(8_000) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            model.trip?.tripId == "tram-A"
        }
        ui.runOnIdle {
            val current = model.panel as Panel.TripInfo
            assertEquals(boardQuay(bern, "A").id, current.quayId)
        }
        screenshot("tram")
        ui.onNodeWithText("Follow vehicle").performClick()
        ui.onNodeWithTag("vehicle-card").assertIsDisplayed()
        screenshot("tram-follow")
        ui.runOnIdle {
            assertTrue(model.explorer.following)
            model.back()
            assertFalse(model.explorer.active)
            assertTrue(model.panel is Panel.TripInfo)
            model.back()
            assertEquals(bern, (model.panel as Panel.Board).station)
        }
        awaitText("Wabern")
    }

    @Test
    fun placesShowAccessibilityAndExpandableWeeklyOpeningTimes() {
        val place =
            Place.newBuilder()
                .setName("Café an der Aare")
                .setId("poi:cafe")
                .setPos(bern.pos)
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setCategory("Café")
                .setDetail("Café · Bahnhofplatz 1")
                .setInfo(
                    PoiInfo.newBuilder()
                        .setOpeningHours("Mo-Fr 08:00-17:00; Sa 09:00-15:30")
                        .setPhone("+41 31 000 00 00")
                        .setWebsite("https://example.org/cafe"),
                )
                .build()
        ui.runOnIdle { model.show(place) }
        ui.onNodeWithText("Café an der Aare").assertIsDisplayed()
        ui.onNodeWithText("Opening hours").performClick()
        ui.onAllNodesWithText("Monday", useUnmergedTree = true).onFirst().assertExists()
        screenshot("place-open")
        ui.onNodeWithText("Opening hours").performClick()
        ui.onNodeWithContentDescription("Save place").performClick()
        ui.runOnIdle { assertTrue(model.library.places.any { it.place.id == place.id }) }
    }

    @Test
    fun addOnLinkAsksBeforeEnablingAndCancellationKeepsPreferences() {
        val id = CommunityEngine.of(host.get()).allEvents().first().id
        fun link() {
            ui.runOnIdle { model.openPanelLink(PanelLink.Event(id)) }
            ui.waitUntil(8_000) {
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                model.offeredAddon != null
            }
        }
        ui.runOnIdle { model.settings.addon("events", null) }
        link()
        ui.onNodeWithText("Cancel").performClick()
        ui.runOnIdle {
            assertNull(model.offeredAddon)
            assertNull(model.settings.addons["events"])
        }
        link()
        ui.onNodeWithText("Enable and open").performClick()
        ui.runOnIdle {
            assertEquals(true, model.settings.addons["events"])
            assertEquals("ev:$id", (model.panel as Panel.Addon).selected?.id)
            model.back()
        }
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun compactGermanHomeAndSettingsStayUsable() {
        ui.runOnIdle { model.settings.chooseLanguage("de") }
        ui.waitForIdle() // apply the language change and start the theme's effect
        val lang = app.omniroute.santiago.i18n.AppLocalization.engine(host.get())
        ui.waitUntil(12_000) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            val state = lang.state.value
            state.language == "de" && !state.loading
        }
        val state = lang.state.value
        val paths = host.get().assets.list("public")?.filter { it.startsWith("i18n-") }
        assertEquals("Loaded ${state.words.size} words from $paths", "Orte suchen", state.words["Search places"])
        assertEquals("Orte suchen", lang.translate("Search places"))
        ui.waitForIdle()
        awaitText("Orte suchen")
        screenshot("compact-de")
        ui.runOnIdle { model.push(Panel.Settings) }
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Gehen und Hindernisfreiheit"))
        awaitText("Gehen und Hindernisfreiheit")
        screenshot("compact-de-settings")
        ui.runOnIdle {
            assertTrue(model.back())
            model.push(Panel.Options)
        }
        awaitText("Fertig")
        screenshot("compact-de-options")
        ui.onNodeWithText("Rollstuhl").performScrollTo().performClick()
        ui.runOnIdle { model.back() }
    }

    @Test
    @Config(qualifiers = "w823dp-h392dp-land-mdpi")
    fun landscapeRouteResultsAndDetailsFitShortDisplay() {
        ui.runOnIdle {
            model.origin = bern
            model.choose(zurich)
        }
        awaitPlan()
        screenshot("wide-results")
        ui.onAllNodesWithText("IC 1", substring = true, useUnmergedTree = true).onLast().performClick()
        ui.waitUntil(3000) { model.panel == Panel.Details }
        screenshot("wide-detail")
        ui.onNodeWithText("Start").assertIsDisplayed()
    }

    @Test
    fun switchesAndFavoritesPersist() {
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Add-ons").performClick()
        ui.onNodeWithTag("addons-list").performScrollToNode(hasText("3D stations"))
        ui.onNodeWithText("3D stations").performScrollTo().performClick()
        ui.onNodeWithTag("addons-list").performScrollToNode(hasText("AR camera"))
        ui.onNodeWithText("AR camera").performScrollTo().performClick()
        screenshot("addons")
        ui.runOnIdle {
            model.settings.load()
            assertEquals(true, model.settings.addons["station-3d"])
            assertEquals(true, model.settings.addons["ar"])
            assertTrue(model.back())
            assertTrue(model.library.savePlace(bern, "home"))
            assertTrue(model.library.savePlace(zurich, "fav", "A local nickname"))
            model.library.load()
        }
        ui.onNodeWithContentDescription("More").performClick()
        ui.onNodeWithText("Settings").performClick()
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("Home"))
        ui.onNodeWithText("Home").assertIsDisplayed()
        ui.onNodeWithTag("settings-list").performScrollToNode(hasText("A local nickname"))
        ui.onNodeWithText("A local nickname").assertIsDisplayed()
        screenshot("saved")
        ui.onNodeWithText("A local nickname").performClick()
        ui.runOnIdle {
            assertEquals(
                zurich,
                model.destination
                    ?.toBuilder()
                    ?.clearIcon()
                    ?.clearDetail()
                    ?.clearModes()
                    ?.addModes(Mode.MODE_RAIL)
                    ?.build(),
            )
        }
    }
}
