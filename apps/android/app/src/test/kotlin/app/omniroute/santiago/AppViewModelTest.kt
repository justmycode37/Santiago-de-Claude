package app.omniroute.santiago

import android.app.Application
import android.content.Context
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.api.IncomingLink
import app.omniroute.santiago.api.KanteException
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.LineColorCatalog
import app.omniroute.santiago.api.ShareLink
import app.omniroute.santiago.api.SharedPlace
import app.omniroute.santiago.api.SharedTrip
import app.omniroute.santiago.data.AppLanguage
import app.omniroute.santiago.data.AppStorage
import app.omniroute.santiago.data.I18n
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.data.ThemePreference
import app.omniroute.santiago.data.UserSettings
import app.omniroute.santiago.data.WalkSpeed
import app.omniroute.santiago.live.FollowController
import app.omniroute.santiago.live.FollowSnapshot
import app.omniroute.santiago.ui.AppViewModel
import app.omniroute.santiago.ui.SearchTarget
import app.omniroute.santiago.ui.SheetMode
import app.omniroute.santiago.ui.buildMapOverlay
import kante.v1.Mode
import kante.v1.PlanResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AppViewModelTest {
    private lateinit var app: Application
    private lateinit var storage: AppStorage
    private lateinit var api: FakeKanteApi
    private lateinit var vm: AppViewModel
    private var clockSec: Long = TestFixtures.BASE_EPOCH_SEC

    @Before
    fun setup() {
        app = ApplicationProvider.getApplicationContext()
        app.getSharedPreferences(AppStorage.PREFS_NAME, Context.MODE_PRIVATE).edit().clear().commit()
        FollowController.update(null)
        storage = AppStorage(app)
        api = FakeKanteApi()
        vm =
            AppViewModel(
                application = app,
                api = api,
                storage = storage,
                initialI18n = I18n.ENGLISH,
                initialLineColors = LineColorCatalog.loadFromAssets(app),
                nowEpochSec = { clockSec },
                searchDebounceMs = 0L,
            )
    }

    @After
    fun tearDown() {
        FollowController.update(null)
    }

    private fun drainMain() {
        shadowOf(Looper.getMainLooper()).idle()
    }

    @Test
    fun searchesSelectsPlacesPlansRouteAndPaginatesEarlierAndLater() {
        vm.openSearch(SearchTarget.FROM)
        assertEquals(SheetMode.SEARCH, vm.state.value.sheetMode)

        vm.updateSearchQuery("Bern")
        drainMain()
        assertEquals(1, vm.state.value.searchResults.size)
        assertEquals("Bern", vm.state.value.searchResults.first().name)

        vm.selectSearchResult(TestFixtures.bern)
        drainMain()
        assertEquals("Bern", vm.state.value.from?.name)
        assertEquals(1, vm.state.value.searchHistory.size)

        vm.openSearch(SearchTarget.TO)
        vm.selectSearchResult(TestFixtures.zurich)
        drainMain()

        assertEquals(SheetMode.PLANNER, vm.state.value.sheetMode)
        assertEquals(1, vm.state.value.journeys.size)
        assertEquals("page-earlier", vm.state.value.earlierPage)
        assertEquals("page-later", vm.state.value.laterPage)

        // Load later merges and deduplicates cleanly
        api.planHandler = {
            PlanResponse.newBuilder()
                .setFrom(TestFixtures.bern)
                .setTo(TestFixtures.zurich)
                .addJourneys(TestFixtures.directJourney("j-1"))
                .addJourneys(
                    TestFixtures.directJourney(
                        id = "j-2",
                        depSec = TestFixtures.BASE_EPOCH_SEC + 1800L,
                        arrSec = TestFixtures.BASE_EPOCH_SEC + 5220L,
                    ),
                )
                .setLater("page-later-2")
                .build()
        }
        vm.loadLater()
        drainMain()
        assertEquals(2, vm.state.value.journeys.size)
        assertEquals("j-1", vm.state.value.journeys[0].id)
        assertEquals("j-2", vm.state.value.journeys[1].id)
        assertEquals("page-later-2", vm.state.value.laterPage)

        // Swap reverses origin and destination and replans
        vm.swapFromTo()
        drainMain()
        assertEquals(3, api.planRequests.size)
        assertEquals("8503000", api.planRequests.last().from.id)
        assertEquals("8507000", api.planRequests.last().to.id)
    }

    @Test
    fun addsAndRemovesViaStopAndHandlesPlanErrors() {
        vm.setFromPlace(TestFixtures.bern)
        vm.setToPlace(TestFixtures.zurich)
        drainMain()

        vm.openSearch(SearchTarget.VIA)
        vm.selectSearchResult(TestFixtures.olten)
        drainMain()
        assertEquals(1, vm.state.value.via.size)
        assertEquals(1, api.planRequests.last().viaCount)

        vm.removeVia(0)
        drainMain()
        assertTrue(vm.state.value.via.isEmpty())

        api.failAllWith(KanteException(KanteException.STATUS_UNAVAILABLE, "Engine offline"))
        vm.planRoute()
        drainMain()
        assertEquals("Engine offline", vm.state.value.planError)
        assertFalse(vm.state.value.isPlanning)
    }

    @Test
    fun opensJourneyDetailRefreshesLiveTimesFollowsSavesAndBuildsShareLink() {
        val journey = TestFixtures.directJourney("j-1")
        vm.setFromPlace(TestFixtures.bern)
        vm.setToPlace(TestFixtures.zurich)
        drainMain()

        vm.openJourney(journey)
        assertEquals(SheetMode.JOURNEY_DETAIL, vm.state.value.sheetMode)
        assertEquals("j-1", vm.state.value.selectedJourney?.id)

        vm.toggleLegExpanded(0)
        assertTrue(0 in vm.state.value.expandedLegIndices)
        vm.toggleLegExpanded(0)
        assertFalse(0 in vm.state.value.expandedLegIndices)

        // Start following updates FollowController and banner state
        vm.startFollowingSelectedJourney()
        drainMain()
        assertNotNull(vm.state.value.followSnapshot)
        assertEquals("j-1", vm.state.value.followSnapshot?.journeyId)
        assertTrue(vm.state.value.followSnapshot!!.notificationTitle().contains("IC8"))

        // Refresh updates journey times from RefreshResponse and propagates to follow state
        vm.refreshSelectedJourney()
        drainMain()
        assertEquals(1, api.refreshRequests.size)
        assertEquals((TestFixtures.BASE_EPOCH_SEC + 300L).toInt(), vm.state.value.selectedJourney?.dep)
        assertEquals(5, vm.state.value.followSnapshot?.delayMinutes)

        // Save journey and build share link
        vm.saveSelectedJourney()
        assertEquals(1, vm.state.value.savedJourneys.size)
        val share = vm.buildShareLinkForSelectedJourney()
        assertNotNull(share)
        assertTrue(share!!.second.contains("#trip="))

        vm.stopFollowing()
        drainMain()
        assertNull(vm.state.value.followSnapshot)
    }

    @Test
    fun loadsBoardFiltersQuaysOpensTripAndHandlesMapTapAndVehicles() {
        vm.openBoard("8507000", TestFixtures.bern)
        drainMain()
        assertEquals(SheetMode.BOARD, vm.state.value.sheetMode)
        assertEquals("Bern", vm.state.value.boardStation?.name)
        assertEquals(2, vm.state.value.departures.size)

        vm.selectBoardQuay("q-7")
        assertEquals("q-7", vm.state.value.boardSelectedQuayId)

        vm.openTrip("trip-ic8-1", "2025-12-29")
        drainMain()
        assertEquals(SheetMode.TRIP_STOPS, vm.state.value.sheetMode)
        assertEquals(3, vm.state.value.selectedTrip?.callsCount)

        // Map overlay builds segments and stops cleanly for both Trip and Journey
        val tripOverlay =
            buildMapOverlay(
                journey = null,
                trip = vm.state.value.selectedTrip,
                vehicles = listOf(TestFixtures.sampleVehicle()),
                tappedPlace = TestFixtures.bern,
                lineColors = vm.state.value.lineColors,
            )
        assertEquals(1, tripOverlay.rideSegments.size)
        assertEquals(3, tripOverlay.stops.size)
        assertEquals(1, tripOverlay.vehicleMarkers.size)
        assertNotNull(tripOverlay.pin)

        // Map tap triggers Reverse RPC
        vm.onMapTap(LatLon(46.9488, 7.4391))
        drainMain()
        assertEquals("Bern", vm.state.value.mapTappedPlace?.name)

        // Vehicles fetch obeys zoom threshold and throttle
        clockSec += 10L
        vm.onMapBoundsChanged(46.9, 7.3, 47.0, 7.5, LatLon(46.95, 7.44), zoom = 12.0)
        drainMain()
        assertEquals(1, vm.state.value.vehicles.size)
        assertEquals(1, api.vehicleRequests.size)

        // Immediate second call within 5s is throttled
        vm.onMapBoundsChanged(46.9, 7.3, 47.0, 7.5, LatLon(46.95, 7.44), zoom = 12.5)
        drainMain()
        assertEquals(1, api.vehicleRequests.size)
    }

    @Test
    fun updatesSettingsMetaAndHandlesIncomingDeepLinks() {
        vm.openSettings()
        drainMain()
        assertEquals(SheetMode.SETTINGS, vm.state.value.sheetMode)
        assertEquals("2026-12-29", vm.state.value.meta?.feedVersion)

        vm.setLanguage(AppLanguage.DE)
        assertEquals("de", vm.state.value.i18n.languageCode)
        assertEquals("Einstellungen", vm.state.value.i18n.t("Settings"))

        vm.setTheme(ThemePreference.DARK)
        vm.setWalkSpeed(WalkSpeed.FAST)
        vm.setStepFree(true)
        assertEquals(ThemePreference.DARK, vm.state.value.settings.theme)
        assertEquals(WalkSpeed.FAST, vm.state.value.settings.walkSpeed)
        assertTrue(vm.state.value.settings.stepFree)

        // Disabling every mode preserves the last remaining enabled mode
        for (mode in UserSettings.FILTERABLE_MODES) {
            vm.toggleModeFilter(mode)
        }
        assertTrue(vm.state.value.settings.allowedModes().isNotEmpty())

        // Incoming shared trip plans automatically
        val trip =
            SharedTrip(
                from = SharedPlace("8507000", "Bern", 46.9488, 7.4391),
                to = SharedPlace("8503000", "Zürich HB", 47.3779, 8.5402),
                atEpochSec = TestFixtures.BASE_EPOCH_SEC,
                wantedRides = listOf("IC8|8507000|1767000000|8503000"),
            )
        val link = ShareLink.parseUri(ShareLink.encodeUrl(trip))!!
        vm.handleIncomingLink(link)
        drainMain()
        assertEquals("8507000", vm.state.value.from?.id)
        assertEquals("8503000", vm.state.value.to?.id)
        assertTrue(api.planRequests.last().hasChoose())

        // Invalid link surfaces snackbar
        vm.handleIncomingLink(IncomingLink.Invalid("This shared journey could not be read."))
        assertNotNull(vm.state.value.snackbarMessage)

        // Shortcut home opens SAVE_HOME when unset, or routes to saved place when set
        vm.handleIncomingLink(IncomingLink.Shortcut("home"))
        assertEquals(SheetMode.SEARCH, vm.state.value.sheetMode)
        assertEquals(SearchTarget.SAVE_HOME, vm.state.value.searchTarget)

        vm.clearRoute()
        vm.savePlace(TestFixtures.bern, SavedPlaceRole.HOME, "Home")
        vm.handleIncomingLink(IncomingLink.Shortcut("home"))
        assertEquals("Bern", vm.state.value.to?.name)
    }

    @Test
    fun followSnapshotTracksActiveWalkAndCancelledLegs() {
        val journey = TestFixtures.directJourney(cancelled = true, withWalk = true)
        val duringRide = FollowSnapshot.fromJourney(journey, TestFixtures.BASE_EPOCH_SEC + 600L)
        assertTrue(duringRide.cancelled)
        assertTrue(duringRide.notificationTitle().contains("Cancelled"))
        assertTrue(duringRide.notificationText().contains("Olten"))

        val duringWalk = FollowSnapshot.fromJourney(journey, TestFixtures.BASE_EPOCH_SEC + 3600L)
        assertFalse(duringWalk.cancelled)
        assertTrue(duringWalk.legTitle.startsWith("Walk"))
        assertEquals("Bahnhofstrasse", duringWalk.nextStop)
    }

    @Test
    fun loadsEarlierJourneysHandlesLocationFallbackAndNearestBoardEmptyState() {
        vm.setFromPlace(TestFixtures.bern)
        vm.setToPlace(TestFixtures.zurich)
        drainMain()

        api.planHandler = {
            PlanResponse.newBuilder()
                .setFrom(TestFixtures.bern)
                .setTo(TestFixtures.zurich)
                .addJourneys(
                    TestFixtures.directJourney(
                        id = "j-earlier",
                        depSec = TestFixtures.BASE_EPOCH_SEC - 1800L,
                        arrSec = TestFixtures.BASE_EPOCH_SEC + 1620L,
                    ),
                )
                .setEarlier("page-earlier-2")
                .build()
        }
        vm.loadEarlier()
        drainMain()
        assertEquals(2, vm.state.value.journeys.size)
        assertEquals("j-earlier", vm.state.value.journeys[0].id)
        assertEquals("j-1", vm.state.value.journeys[1].id)

        // Reverse failure falls back cleanly to a coordinate Place for current location
        vm.clearRoute()
        api.reverseHandler = { throw KanteException(KanteException.STATUS_UNAVAILABLE, "Offline") }
        vm.useCurrentLocation(LatLon(47.05, 8.31), SearchTarget.FROM)
        drainMain()
        assertEquals("Current location", vm.state.value.from?.name)
        assertEquals(47.05, vm.state.value.from!!.pos.latE7 / 1e7, 1e-4)

        // Nearest board with no search results shows friendly empty error
        api.searchHandler = { kante.v1.SearchResponse.getDefaultInstance() }
        vm.openNearestBoard(LatLon(46.5, 8.0))
        drainMain()
        assertNotNull(vm.state.value.boardError)
        assertTrue(vm.state.value.boardError!!.contains("No stops nearby"))
    }
}
