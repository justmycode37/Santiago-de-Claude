package app.omniroute.santiago.board

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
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
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class LiveLifecycleTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private val dispatcher = StandardTestDispatcher()

    private class Owner : LifecycleOwner {
        val registry: LifecycleRegistry = LifecycleRegistry.createUnsafe(this)
        override val lifecycle: Lifecycle
            get() = registry
    }

    @Before fun setUp() = Dispatchers.setMain(dispatcher)

    @After fun tearDown() = Dispatchers.resetMain()

    private fun TestScope.now() = testScheduler.currentTime

    @Test
    fun aSupersededOrCancelledCallCannotPublishOrDelayTheNextVisibleCall() {
        var ms = 1_000L
        val card = RefreshFlow("now") { ms }
        val old = requireNotNull(card.start())
        val latest = requireNotNull(card.start())
        assertEquals(null, card.finish(old, success = true, allowStore = true))
        assertFalse(requireNotNull(card.finish(latest, success = true, allowStore = false)).store)
        val missed = requireNotNull(card.start())
        assertFalse(requireNotNull(card.finish(missed, success = false)).said)
        ms += 1_000L
        assertEquals(1_000L, card.view()?.waitMs)
        assertEquals(null, card.view(offline = true)?.waitMs)
        assertEquals(0L, card.view(reconnect = true)?.waitMs)
        val cancelled = requireNotNull(card.start())
        assertTrue(card.cancel(cancelled))
        assertEquals(null, card.finish(cancelled, success = true, allowStore = true))
        assertEquals(0L, card.view()?.waitMs)
    }

    @Test
    fun pollDelayIsTheRestOfTheIntervalOrZeroWhenStale() {
        assertEquals(30_000L, livePollDelayMs(null, 100_000L, 30_000L))
        assertEquals(20_000L, livePollDelayMs(90_000L, 100_000L, 30_000L))
        assertEquals(0L, livePollDelayMs(60_000L, 100_000L, 30_000L))
        // a clock that went back never waits longer than one interval
        assertEquals(30_000L, livePollDelayMs(200_000L, 100_000L, 30_000L))
    }

    private fun TestScope.loadedBoard() =
        RefreshFlow("board") { now() }
            .apply {
                finish(requireNotNull(start()), success = true)
            }

    private suspend fun RefreshFlow.pollBoard(load: suspend () -> Boolean) {
        while (true) {
            delay(requireNotNull(view()?.waitMs))
            val id = requireNotNull(start())
            try {
                finish(id, success = load())
            } finally {
                cancel(id)
            }
        }
    }

    @Test
    fun pollsStopWhenStoppedAndResumeAtOnceOnlyIfStale() =
        runTest(dispatcher) {
            val owner = Owner()
            val board = loadedBoard()
            val polls = mutableListOf<Long>()
            val job = launch {
                owner.whileStarted {
                    board.pollBoard {
                        polls += now()
                        true
                    }
                }
            }
            owner.registry.currentState = Lifecycle.State.RESUMED
            advanceTimeBy(61_000L)
            runCurrent()
            assertEquals(listOf(30_000L, 60_000L), polls)

            // hidden for five minutes: nothing is asked
            owner.registry.currentState = Lifecycle.State.CREATED
            advanceTimeBy(300_000L)
            runCurrent()
            assertEquals(2, polls.size)

            // back on screen with a stale board: updated at once, then every 30 s
            owner.registry.currentState = Lifecycle.State.RESUMED
            runCurrent()
            assertEquals(361_000L, polls.last())
            advanceTimeBy(30_000L)
            runCurrent()
            assertEquals(391_000L, polls.last())

            // hidden briefly: no extra update on return, the next one keeps its 30 s rhythm
            owner.registry.currentState = Lifecycle.State.CREATED
            advanceTimeBy(5_000L)
            runCurrent()
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(4, polls.size)
            advanceTimeBy(24_999L)
            runCurrent()
            assertEquals(4, polls.size)
            advanceTimeBy(2L)
            runCurrent()
            assertEquals(421_000L, polls.last())
            job.cancel()
        }

    @Test
    fun aPollThatChangesNothingDoesNotSpin() =
        runTest(dispatcher) {
            val owner = Owner()
            var polls = 0
            val board = loadedBoard()
            advanceTimeBy(BOARD_REFRESH_MS) // The test clock starts at zero, as does the cached answer.
            val job = launch {
                owner.whileStarted {
                    board.pollBoard {
                        polls++
                        false
                    }
                }
            }
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(1, polls) // stale at once
            advanceTimeBy(90_001L)
            runCurrent()
            assertEquals(4, polls)
            job.cancel()
        }

    @Test
    fun aRefreshCutShortByStopLeavesNoSpinnerAndPollingGoesOn() =
        runTest(dispatcher) {
            val owner = Owner()
            var state = BoardUiState(isLoading = false, allRows = listOf(row()), lastLoadedMs = 0L)
            val gate = CompletableDeferred<Unit>()
            var loads = 0
            val board = loadedBoard()
            advanceTimeBy(BOARD_REFRESH_MS) // The cached rows must already be due for refresh.
            suspend fun load() { // the shape of BoardSheet.loadBoard(silent = true)
                state = state.copy(isRefreshing = true)
                try {
                    loads++
                    if (loads == 1) gate.await()
                    state = state.copy(isRefreshing = false, lastLoadedMs = now())
                } catch (ce: CancellationException) {
                    state = state.afterCancelledLoad()
                    throw ce
                }
            }
            val job = launch {
                owner.whileStarted {
                    board.pollBoard {
                        load()
                        true
                    }
                }
            }
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(1, loads)
            assertTrue(state.isRefreshing)
            owner.registry.currentState = Lifecycle.State.CREATED
            runCurrent()
            assertFalse(state.isRefreshing)
            assertFalse(state.isLoading)
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(2, loads)
            assertEquals(now(), state.lastLoadedMs)
            job.cancel()
        }

    @Test
    fun cancelledLoadStateKeepsOnlyAFirstLoadSpinner() {
        val refreshing =
            BoardUiState(
                isLoading = false,
                isRefreshing = true,
                isLoadingLater = true,
                allRows = listOf(row()),
            )
        val after = refreshing.afterCancelledLoad()
        assertFalse(after.isRefreshing)
        assertFalse(after.isLoadingLater)
        assertFalse(BoardUiState(isLoading = true, allRows = listOf(row())).afterCancelledLoad().isLoading)
        assertTrue(BoardUiState(isLoading = true).afterCancelledLoad().isLoading)
        val trip = TripUiState(isLoading = false, isRefreshing = true, trip = Trip.getDefaultInstance())
        assertFalse(trip.afterCancelledLoad().isRefreshing)
        assertFalse(trip.afterCancelledLoad().isLoading)
    }

    @Test
    fun formationRetryBackoffStopsWithTheScreenAndRunsAgainOnReturn() =
        runTest(dispatcher) {
            val owner = Owner()
            var calls = 0
            val source =
                object : BoardDataSource {
                    override suspend fun departures(request: DeparturesRequest): DeparturesResponse = error("unused")

                    override suspend fun getTrip(request: TripRequest): Trip = error("unused")

                    override suspend fun getFormation(request: FormationRequest): Formation {
                        calls++
                        throw RuntimeException("UNAVAILABLE")
                    }
                }
            val states = mutableListOf<FormationLoadState>()
            var done: String? = null
            val job = launch { // the shape of TripSheet's formation effect
                owner.whileStarted {
                    if (done == "k") return@whileStarted
                    loadFormationWithRetries(
                        dataSource = source,
                        operator = "Schweizerische Bundesbahnen SBB",
                        serviceDate = "2026-12-16",
                        trainNumber = "1083",
                        cache = FormationCache(),
                        clockMs = { now() },
                        onState = { states += it },
                    )
                    done = "k"
                }
            }
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(1, calls)
            advanceTimeBy(2_001L)
            runCurrent()
            assertEquals(2, calls) // first retry after 2 s
            owner.registry.currentState = Lifecycle.State.CREATED
            advanceTimeBy(600_000L)
            runCurrent()
            assertEquals(2, calls) // no retries while hidden
            assertEquals(FormationLoadState.Loading(retrying = true), states.last())

            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(3, calls) // cut short: asked again on return
            advanceTimeBy(70_000L)
            runCurrent()
            assertEquals(7, calls) // 1 + 4 retries, then it settles
            assertEquals(FormationLoadState.Unavailable(FormationMissing.FAILED), states.last())
            assertEquals("k", done)

            owner.registry.currentState = Lifecycle.State.CREATED
            runCurrent()
            owner.registry.currentState = Lifecycle.State.STARTED
            runCurrent()
            assertEquals(7, calls) // a settled answer is not asked again
            job.cancel()
        }

    @Test
    fun resilientPollingSkipsOfflineAndBacksOffOnFailures() =
        runTest(dispatcher) {
            val owner = Owner()
            var online = false
            var ok = true
            var polls = 0
            var lastLoaded: Long? = now()
            val job = launch {
                owner.whileStarted {
                    runResilientLivePolling(
                        intervalMs = BOARD_REFRESH_MS,
                        clockMs = { now() },
                        lastUpdateMs = { lastLoaded },
                        isOnline = { online },
                        randomUnit = { 0.5 },
                    ) {
                        polls++
                        if (ok) lastLoaded = now()
                        ok
                    }
                }
            }
            owner.registry.currentState = Lifecycle.State.STARTED
            // 1 full minute offline: 0 network polls (was 2/min).
            advanceTimeBy(61_000L)
            runCurrent()
            assertEquals(0, polls)

            // Online + failing: backs off 30 s -> 60 s -> 120 s (2 polls in 120 s vs 4).
            online = true
            ok = false
            advanceTimeBy(121_000L)
            runCurrent()
            assertEquals(3, polls)
            job.cancel()
        }

    @Test
    fun aRefreshFromElsewhereEndsTheBackoff() = runTest {
        fun now() = testScheduler.currentTime
        val polls = mutableListOf<Long>()
        var ok = false
        var lastLoaded: Long? = 0L
        val job = launch {
            runResilientLivePolling(
                intervalMs = BOARD_REFRESH_MS,
                clockMs = { now() },
                lastUpdateMs = { lastLoaded },
                isOnline = { true },
                randomUnit = { 0.5 },
            ) {
                polls += now()
                if (ok) lastLoaded = now()
                ok
            }
        }
        // Three failures: the next attempt would be two minutes after the last.
        advanceTimeBy(121_000L)
        runCurrent()
        assertEquals(listOf(30_000L, 60_000L, 120_000L), polls)
        // The network comes back and its listener loads the board.
        advanceTimeBy(9_000L)
        ok = true
        lastLoaded = now()
        advanceTimeBy(60_000L)
        runCurrent()
        assertTrue("$polls", polls.size > 3 && polls[3] - 130_000L <= 2 * BOARD_REFRESH_MS)
        job.cancel()
    }

    @Test
    fun aClockSetBackDoesNotStopABackedOffPoll() = runTest {
        var offset = 0L
        fun now() = testScheduler.currentTime + offset
        val polls = mutableListOf<Long>()
        var ok = true
        var lastLoaded: Long? = null
        val job = launch {
            runResilientLivePolling(
                intervalMs = BOARD_REFRESH_MS,
                clockMs = { now() },
                lastUpdateMs = { lastLoaded },
                isOnline = { true },
                randomUnit = { 0.5 },
            ) {
                polls += testScheduler.currentTime
                if (ok) lastLoaded = now()
                ok
            }
        }
        // Loaded at 30 s, then the server fails twice: the next attempt is a minute away.
        advanceTimeBy(30_001L)
        runCurrent()
        ok = false
        advanceTimeBy(60_000L)
        runCurrent()
        assertEquals(listOf(30_000L, 60_000L, 90_000L), polls)
        // The phone's clock is set back an hour; the server answers again.
        offset = -3_600_000L
        ok = true
        advanceTimeBy(5 * 60_000L)
        runCurrent()
        assertTrue("$polls", polls.size > 3 && polls[3] <= 90_000L + 2 * 60_000L)
        job.cancel()
    }

    private fun row() = toBoardRow(kante.v1.Departure.newBuilder().setTripId("t").setDep(1).build(), null)
}
