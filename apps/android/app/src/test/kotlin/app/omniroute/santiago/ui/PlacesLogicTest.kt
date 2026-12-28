package app.omniroute.santiago.ui

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import app.omniroute.santiago.kante.coord
import kante.v1.Coord
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Vehicle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class PlacesLogicTest {
    private val dispatcher = StandardTestDispatcher()

    private class TestLifecycleOwner : LifecycleOwner {
        val registry: LifecycleRegistry = LifecycleRegistry.createUnsafe(this)
        override val lifecycle: Lifecycle
            get() = registry
    }

    @Before fun setUp() = Dispatchers.setMain(dispatcher)

    @After fun tearDown() = Dispatchers.resetMain()

    private fun TestScope.nowMs(): Long = testScheduler.currentTime

    private fun station(
        id: String,
        name: String,
        lat: Double,
        lon: Double,
        distM: Int? = null,
        detail: String = "",
        modes: List<Mode> = emptyList(),
    ): Place =
        Place.newBuilder()
            .setId(id)
            .setName(name)
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .setPos(coord(lat, lon))
            .setDetail(detail)
            .addAllModes(modes)
            .apply { if (distM != null) setDistM(distM) }
            .build()

    private fun vehicle(
        tripId: String,
        serviceDate: String,
        lineName: String = "IC 1",
        headsign: String = "Zürich HB",
        nextSeq: Int = 2,
    ): Vehicle =
        Vehicle.newBuilder()
            .setTripId(tripId)
            .setServiceDate(serviceDate)
            .setNextSeq(nextSeq)
            .setHeadsign(headsign)
            .setLine(Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName(lineName).build())
            .build()

    @Test
    fun stablePlaceKeysAvoidCollisionsForSameNamesBlankIdsAndDuplicates() {
        val bahnhofA = station("st:8501001", "Bahnhof", 46.948, 7.439)
        val bahnhofB = station("st:8502002", "Bahnhof", 47.378, 8.540)
        val anonA = station("", "Bahnhof", 46.948, 7.439)
        val anonB = station("", "Bahnhof", 47.001, 7.501)

        val keys = stablePlaceKeys(listOf(bahnhofA, bahnhofB, bahnhofA, anonA, anonB, anonA), "nearby")
        assertEquals(6, keys.toSet().size)
        assertNotEquals(keys[0], keys[1])
        assertNotEquals(keys[3], keys[4])

        // Reordering unique stops keeps each stop's exact key intact.
        val reordered = stablePlaceKeys(listOf(bahnhofB, bahnhofA), "nearby")
        assertEquals(keys[0], reordered[1])
        assertEquals(keys[1], reordered[0])
    }

    @Test
    fun stableVehicleKeysStayStableAcrossNextSeqAndDisambiguateDuplicates() {
        val v1 = vehicle("trip|a", "2026-12-21", nextSeq = 2)
        val v1Moved = vehicle("trip|a", "2026-12-21", nextSeq = 5)
        val v2 = vehicle("trip", "a|2026-12-21", nextSeq = 2)

        val before = stableVehicleKeys(listOf(v1 to 100, v2 to 180))
        val after = stableVehicleKeys(listOf(v2 to 150, v1Moved to 80))

        // Length-prefixing prevents `trip|a` + `2026-12-21` from colliding with `trip` + `a|2026-12-21`.
        assertNotEquals(before[0], before[1])
        // Passing a stop (`nextSeq`) and reordering does not churn the Compose item key.
        assertEquals(before[0], after[1])
        assertEquals(before[1], after[0])

        // Duplicate live entities never produce duplicate LazyColumn keys.
        val duplicated = stableVehicleKeys(listOf(v1 to 100, v1 to 100))
        assertEquals(2, duplicated.toSet().size)
    }

    @Test
    fun stableStationModelKeysDistinguishSameNamesAndDuplicates() {
        val bernA = "bern" to station("st:8507000", "Bern", 46.9487, 7.4392)
        val bernB = "bern-west" to station("st:8507099", "Bern", 46.9410, 7.4100)
        val keys = stableStationModelKeys(listOf(bernA, bernB, bernA))
        assertEquals(3, keys.toSet().size)
        assertNotEquals(keys[0], keys[1])
    }

    @Test
    fun accessibilityLabelsAreSingleConciseAndContextual() {
        assertEquals("Save place", placeSaveAnnouncement(false, "Save place", "Saved"))
        assertEquals("Saved", placeSaveAnnouncement(true, "Save place", "Saved"))

        assertEquals("Trip details: IC 1 · Zürich HB", vehicleDetailsActionLabel("Trip details", "IC 1", "Zürich HB"))
        assertEquals("Trip details", vehicleDetailsActionLabel("Trip details", "", ""))

        assertEquals("Departures: Bern", stationDeparturesActionLabel("Departures", "Bern"))
        assertEquals("Departures", stationDeparturesActionLabel("Departures", "   "))
    }

    @Test
    fun stationAndOnboardSubtitlesCombineModesDetailAndDistance() {
        val railStop =
            station("st:8507000", "Bern", 46.9487, 7.4392, distM = 140, modes = listOf(Mode.MODE_RAIL, Mode.MODE_TRAM))
        assertEquals("Train, Tram · 140 m", stationRowSubtitle(railStop, "en"))

        val detailedStop = station("st:8507000", "Bern", 46.9487, 7.4392, distM = 80, detail = "Bahnhofplatz")
        assertEquals("Bahnhofplatz · 80 m", stationRowSubtitle(detailedStop, "en"))

        assertEquals("Bern, Bärenplatz · 120 m", onboardNextStopSummary("Bern, Bärenplatz", 120))
        assertEquals("50 m", onboardNextStopSummary("  ", 50))
    }

    @Test
    fun sheetPhasesCoverLoadingEmptyFilteredErrorAndStaleListsAccurately() {
        assertEquals(NearbyUiPhase.LOADING, nearbyUiPhase(null, locating = false))
        assertEquals(NearbyUiPhase.LOADING, nearbyUiPhase(emptyList(), locating = true))
        assertEquals(NearbyUiPhase.EMPTY, nearbyUiPhase(emptyList(), locating = false))
        assertEquals(
            NearbyUiPhase.LIST,
            nearbyUiPhase(listOf(station("st:8507000", "Bern", 46.9487, 7.4392)), locating = true),
        )

        val oneVehicle = listOf(vehicle("t1", "2026-12-21") to 80)
        // Initial load & manual retry both render LOADING (not stuck ERROR).
        assertEquals(OnboardUiPhase.LOADING, onboardUiPhase(null, 0, hasFilter = false, failed = false, loading = true))
        assertEquals(OnboardUiPhase.LOADING, onboardUiPhase(null, 0, hasFilter = false, failed = true, loading = true))
        assertEquals(OnboardUiPhase.ERROR, onboardUiPhase(null, 0, hasFilter = false, failed = true, loading = false))
        // Empty response followed by failed refresh renders ERROR (not contradictory EMPTY_NEARBY).
        assertEquals(
            OnboardUiPhase.ERROR,
            onboardUiPhase(emptyList(), 0, hasFilter = false, failed = true, loading = false),
        )
        assertEquals(
            OnboardUiPhase.EMPTY_NEARBY,
            onboardUiPhase(emptyList(), 0, hasFilter = false, failed = false, loading = false),
        )
        assertEquals(
            OnboardUiPhase.EMPTY_FILTERED,
            onboardUiPhase(oneVehicle, 0, hasFilter = true, failed = false, loading = false),
        )
        // Existing vehicles remain usable even if a background refresh fails.
        assertEquals(
            OnboardUiPhase.LIST,
            onboardUiPhase(oneVehicle, 1, hasFilter = false, failed = true, loading = false),
        )

        assertEquals(ModelListUiPhase.LOADING, modelListUiPhase(null, ""))
        assertEquals(ModelListUiPhase.EMPTY_SEARCH, modelListUiPhase(emptyList<Any>(), "xyz"))
        assertEquals(ModelListUiPhase.EMPTY_CATALOG, modelListUiPhase(emptyList<Any>(), ""))
        assertEquals(ModelListUiPhase.LIST, modelListUiPhase(listOf("bern"), ""))
    }

    @Test
    fun onboardPollingPausesWhenStoppedResumesByStalenessAndDebouncesMapPan() =
        runTest(dispatcher) {
            val owner = TestLifecycleOwner()
            val bern = coord(46.9487, 7.4392)
            val zurich = coord(47.3782, 8.5402)
            val centerFlow = MutableStateFlow<Coord>(bern)
            var lastCenter: Coord? = null
            var lastLoadedMs: Long? = null
            val fetches = mutableListOf<Pair<Long, Coord>>()

            val job = launch {
                runOnboardVehiclePolling(
                    lifecycleOwner = owner,
                    centerFlow = centerFlow,
                    clockMs = { nowMs() },
                    lastCenter = { lastCenter },
                    lastLoadedMs = { lastLoadedMs },
                ) { center ->
                    fetches += nowMs() to center
                    lastCenter = center
                    lastLoadedMs = nowMs()
                }
            }

            // Starts immediately when visible and repeats every 12 s.
            owner.registry.currentState = Lifecycle.State.RESUMED
            runCurrent()
            assertEquals(listOf(0L to bern), fetches)
            advanceTimeBy(12_000L)
            runCurrent()
            assertEquals(listOf(0L to bern, 12_000L to bern), fetches)

            // App paused/stopped for 5 minutes: zero live vehicle requests in the background.
            owner.registry.currentState = Lifecycle.State.CREATED
            advanceTimeBy(300_000L)
            runCurrent()
            assertEquals(2, fetches.size)

            // Returned while stale (>= 12 s elapsed): refreshes immediately.
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(3, fetches.size)
            assertEquals(312_000L to bern, fetches.last())

            // Brief pause (< 12 s): waits out the remainder of the 12 s interval without hammering Kante.
            owner.registry.currentState = Lifecycle.State.CREATED
            advanceTimeBy(4_000L)
            runCurrent()
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(3, fetches.size)
            advanceTimeBy(7_999L)
            runCurrent()
            assertEquals(3, fetches.size)
            advanceTimeBy(1L)
            runCurrent()
            assertEquals(4, fetches.size)
            assertEquals(324_000L to bern, fetches.last())

            // Map pan is debounced (220 ms) and fetches for the new center.
            centerFlow.value = zurich
            advanceTimeBy(219L)
            runCurrent()
            assertEquals(4, fetches.size)
            advanceTimeBy(1L)
            runCurrent()
            assertEquals(5, fetches.size)
            assertEquals(zurich, fetches.last().second)

            job.cancel()
            assertTrue(onboardPollDelayMs(null, 100_000L) == 0L)
            assertEquals(5_000L, onboardPollDelayMs(93_000L, 100_000L, 12_000L))
        }
}
