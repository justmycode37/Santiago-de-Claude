package app.omniroute.santiago.board

import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationGoal
import kante.v1.FormationRequest
import kante.v1.FormationStop
import kante.v1.FormationVehicle
import kante.v1.FormationVehicleAt
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class FormationLogicTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun evuOfMatchesSwissOperatorsAndExcludesAustrianOebb() {
        assertEquals("SBBP", evuOf("Schweizerische Bundesbahnen SBB"))
        assertEquals("SBBP", evuOf("CFF"))
        assertEquals("BLSP", evuOf("BLS AG (bls)"))
        assertEquals("SOB", evuOf("Schweizerische Südostbahn"))
        assertEquals("THURBO", evuOf("Thurbo AG"))
        assertEquals("RhB", evuOf("Rhätische Bahn"))
        assertEquals("ZB", evuOf("Zentralbahn"))
        assertEquals("OeBB", evuOf("Oensingen-Balsthal-Bahn OeBB"))
        // Austrian ÖBB must be excluded even though it contains "Bundesbahnen"
        assertNull(evuOf("Österreichische Bundesbahnen ÖBB"))
        assertNull(evuOf("OBB"))
        assertNull(evuOf("RBS"))
        assertNull(evuOf(""))
    }

    @Test
    fun sectorListExpandsRangesAndDeduplicates() {
        assertEquals(listOf("A", "B", "C", "D"), sectorList("A-D"))
        assertEquals(listOf("A", "B", "C", "D"), sectorList("D-A"))
        assertEquals(listOf("A", "B"), sectorList("B,A"))
        assertEquals(listOf("A", "B", "C"), sectorList("AB, C"))
        assertEquals(emptyList<String>(), sectorList("N/A"))
        assertEquals(emptyList<String>(), sectorList(""))
    }

    @Test
    fun parseFormationHandlesFullSplitAndUnitEvnAndPartBounds() {
        val formation =
            Formation.newBuilder()
                .addStops(
                    FormationStop.newBuilder()
                        .setUic("8507000")
                        .addGoals(
                            FormationGoal.newBuilder()
                                .setFromPosition(1)
                                .setToPosition(3)
                                .setDestination("Brig")
                                .build(),
                        )
                        .addGoals(
                            FormationGoal.newBuilder()
                                .setFromPosition(4)
                                .setToPosition(5)
                                .setDestination("Interlaken Ost")
                                .build(),
                        )
                        .build(),
                )
                .addStops(FormationStop.newBuilder().setUic("8507100").build())
                .addStops(FormationStop.newBuilder().setUic("8501609").build())
                // Loco at pos 1
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(1)
                        .setTypeCode("Re 460")
                        .setEvn("91854460001")
                        .setFromUic("8507000")
                        .setToUic("8501609")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507000").setSectors("A"))
                        .addStops(FormationVehicleAt.newBuilder().setUic("8501609").setSectors("A"))
                        .build(),
                )
                // Multi-part GTW unit sharing EVN at pos 2 and 3
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(2)
                        .setNumber(11)
                        .setTypeCode("A")
                        .setEvn("94857526001")
                        .setSeatsFirst(42)
                        .setBusiness(true)
                        .setFromUic("8507000")
                        .setToUic("8501609")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507000").setSectors("B"))
                        .addStops(FormationVehicleAt.newBuilder().setUic("8501609").setSectors("B"))
                        .build(),
                )
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(3)
                        .setNumber(12)
                        .setTypeCode("B")
                        .setEvn("94857526001")
                        .setSeatsSecond(68)
                        .setWheelchairSpaces(2)
                        .setBikeHooks(4)
                        .setFromUic("8507000")
                        .setToUic("8501609")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507000").setSectors("BC"))
                        .addStops(FormationVehicleAt.newBuilder().setUic("8501609").setSectors("BC"))
                        .build(),
                )
                // Portion 2 coach going only to 8507100, declassed 1st class
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(4)
                        .setNumber(21)
                        .setTypeCode("A")
                        .setEvn("50851095021")
                        .setSeatsFirst(48)
                        .setStatus("Deklassiert")
                        .setFromUic("8507000")
                        .setToUic("8507100")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507000").setSectors("D"))
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507100").setSectors("D"))
                        .build(),
                )
                // Closed coach at pos 5
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(5)
                        .setNumber(22)
                        .setTypeCode("B")
                        .setEvn("50852095022")
                        .setSeatsSecond(72)
                        .setStatus("Geschlossen wegen Defekt")
                        .setFromUic("8507000")
                        .setToUic("8507100")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507000").setSectors("E"))
                        .build(),
                )
                .build()

        val coaches = parseFormation(formation, uic = "8507000", toUic = "8501609")
        assertNotNull(coaches)
        // Both GTW parts with shared EVN must remain distinct
        assertEquals(5, coaches!!.size)
        assertEquals(CoachKind.LOCO, coaches[0].kind)
        assertEquals(1, coaches[1].travelClass)
        assertTrue(coaches[1].business)
        assertEquals("Brig", coaches[1].goesTo)
        assertEquals(true, coaches[1].reaches)

        assertEquals(2, coaches[2].travelClass)
        assertTrue(coaches[2].wheelchair)
        assertTrue(coaches[2].bike)
        assertEquals(listOf("B", "C"), coaches[2].sectors)

        assertTrue(coaches[3].declassed)
        assertEquals("Interlaken Ost", coaches[3].goesTo)
        assertEquals(false, coaches[3].reaches)

        assertTrue(coaches[4].closed)

        // Recommend 2nd class + wheelchair going to Brig (only index 2 reaches Brig with wheelchair)
        val picks = coachesFor(coaches, travelClass = 2, wheelchair = true)
        assertEquals(setOf(2), picks.picks)
        assertNull(picks.missing)

        // Recommend 1st class + wheelchair going to Brig -> none has wheelchair in 1st class
        val noWheelchair1st = coachesFor(coaches, travelClass = 1, wheelchair = true)
        assertTrue(noWheelchair1st.picks.isEmpty())
        assertEquals(CoachPickMissing.WHEELCHAIR, noWheelchair1st.missing)

        val state = FormationLoadState.Loaded(formation)
        val view = stopFormationFor(state, "8507000", null, "8501609")
        val info = boardingCoachesOf(view, "8507000", "7", travelClass = 2, wheelchair = true)
        assertEquals(listOf("B", "C"), info.pickSectors)
        assertEquals(listOf(false, false, true, false, false), info.coaches.map { it.recommended })
        assertEquals(CoachKind.LOCO, info.coaches.first().kind)
        assertTrue(info.coaches[2].wheelchair)
        assertFalse(info.unplaced)
        assertEquals("7", info.platformLabel)

        val unplaced = StopFormationView(null, view.coaches, listOf("A"), FormationMissing.UNPLACED)
        val withoutSectors = boardingCoachesOf(unplaced, null, "7", 2, false)
        assertTrue(withoutSectors.unplaced)
        assertTrue(withoutSectors.pickSectors.isEmpty())
        assertEquals(5, withoutSectors.coaches.size)

        assertEquals(setOf("8507000", "8507100", "8501609"), formationStateStopUics(state))
        val elsewhere = stopFormationFor(state, "8500000", "C-D")
        assertNull(elsewhere.coaches)
        assertEquals(listOf("C", "D"), elsewhere.sectors)
        assertEquals(FormationMissing.NONE, elsewhere.missing)
        val unknown = stopFormationFor(state, "8507000", null, "8500000")
        assertTrue(requireNotNull(unknown.coaches).all { it.reaches == null })
    }

    @Test
    fun parseFormationSupportsStopBasedShortKinds() {
        val formation =
            Formation.newBuilder()
                .addStops(FormationStop.newBuilder().setUic("8503000"))
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(1)
                        .setShortKind("LK")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8503000").setSectors("A")),
                )
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(2)
                        .setNumber(10)
                        .setShortKind("12")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8503000").setSectors("B")),
                )
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(3)
                        .setNumber(11)
                        .setShortKind("WR")
                        .addStops(FormationVehicleAt.newBuilder().setUic("8503000").setSectors("C")),
                )
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(4)
                        .setNumber(12)
                        .setShortKind("FA")
                        .setFamily(true)
                        .addStops(FormationVehicleAt.newBuilder().setUic("8503000").setSectors("D")),
                )
                .build()

        val coaches = parseFormation(formation, "8503000")
        assertNotNull(coaches)
        assertEquals(4, coaches!!.size)
        assertEquals(CoachKind.LOCO, coaches[0].kind)
        assertEquals(12, coaches[1].travelClass)
        assertEquals(CoachKind.RESTAURANT, coaches[2].kind)
        assertEquals(2, coaches[3].travelClass)
        assertTrue(coaches[3].family)
    }

    @Test
    fun loadFormationWithRetriesBacksOffAndCachesSuccess() = runBlocking {
        var calls = 0
        val sampleFormation =
            Formation.newBuilder()
                .addVehicles(
                    FormationVehicle.newBuilder()
                        .setPosition(1)
                        .setSeatsSecond(60)
                        .addStops(FormationVehicleAt.newBuilder().setUic("8507000").setSectors("A")),
                )
                .build()

        val fakeSource =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                    DeparturesResponse.getDefaultInstance()

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation {
                    calls++
                    if (calls < 3) throw RuntimeException("UNAVAILABLE: temporary error")
                    return sampleFormation
                }
            }

        val cache = FormationCache(ttlMs = 180_000L)
        val recordedDelays = mutableListOf<Long>()
        val states = mutableListOf<FormationLoadState>()
        var now = 1_000_000L

        val first =
            loadFormationWithRetries(
                dataSource = fakeSource,
                operator = "Schweizerische Bundesbahnen SBB",
                serviceDate = "2026-12-16",
                trainNumber = "1083",
                cache = cache,
                clockMs = { now },
                delayFn = { ms -> recordedDelays.add(ms) },
                onState = { states.add(it) },
            )

        assertTrue(first is FormationLoadState.Loaded)
        assertEquals(3, calls)
        assertEquals(listOf(2_000L, 6_000L), recordedDelays)

        // Second call within TTL hits cache without calling dataSource
        now += 30_000L
        val second =
            loadFormationWithRetries(
                dataSource = fakeSource,
                operator = "Schweizerische Bundesbahnen SBB",
                serviceDate = "2026-12-16",
                trainNumber = "1083",
                cache = cache,
                clockMs = { now },
                delayFn = { recordedDelays.add(it) },
                onState = {},
            )
        assertTrue(second is FormationLoadState.Loaded)
        assertEquals(3, calls)
        assertFalse(states.isEmpty())
    }

    private fun testFormation(tag: String): Formation =
        Formation.newBuilder()
            .addVehicles(FormationVehicle.newBuilder().setPosition(1).setEvn("CH-$tag-1").setSeatsSecond(60))
            .build()

    private fun fakeSource(client: Any? = null, block: suspend (FormationRequest) -> Formation): BoardDataSource =
        object : BoardDataSource {
            override val formationSource: Any
                get() = client ?: this

            override suspend fun departures(request: DeparturesRequest): DeparturesResponse = error("unused")

            override suspend fun getTrip(request: TripRequest): Trip = error("unused")

            override suspend fun getFormation(request: FormationRequest): Formation = block(request)
        }

    private suspend fun load(
        source: BoardDataSource,
        cache: FormationCache,
        train: String = "1083",
        force: Boolean = false,
        delays: LongArray = longArrayOf(),
        clock: () -> Long = { 1_000_000L },
    ) =
        loadFormationWithRetries(
            source,
            "Schweizerische Bundesbahnen SBB",
            "2026-12-16",
            train,
            force,
            cache,
            delays,
            clock,
        ) {}

    @Test
    fun coalescesConcurrentFetchForOneClientAndIsolatesOthers() = runTest {
        val d = StandardTestDispatcher(testScheduler)
        val fA = testFormation("A")
        val fB = testFormation("B")
        val clientA = Any()
        val gate = CompletableDeferred<Formation>()
        val cache = FormationCache()
        var callsA = 0
        var callsB = 0
        val (a, b) =
            List(2) {
                async(d) {
                    load(
                        fakeSource(clientA) {
                            callsA++
                            gate.await()
                        },
                        cache,
                    )
                }
            }
        val c =
            async(d) {
                load(
                    fakeSource(Any()) {
                        callsB++
                        fB
                    },
                    cache,
                )
            }
        runCurrent()
        assertEquals(1 to 1, callsA to callsB)
        assertEquals(FormationLoadState.Loaded(fB), c.await())
        gate.complete(fA)
        runCurrent()
        assertEquals(listOf(FormationLoadState.Loaded(fA), FormationLoadState.Loaded(fA)), listOf(a.await(), b.await()))
    }

    @Test
    fun cancelsUnderlyingFetchOnlyWhenLastWaiterCancels() = runTest {
        val d = StandardTestDispatcher(testScheduler)
        val f = testFormation("1083")
        val gates = mapOf("1083" to CompletableDeferred<Formation>(), "719" to CompletableDeferred<Formation>())
        val cancelled = mutableSetOf<String>()
        val src = fakeSource { req ->
            try {
                gates.getValue(req.train).await()
            } catch (ce: CancellationException) {
                cancelled.add(req.train)
                throw ce
            }
        }
        val cache = FormationCache()
        val owner = launch(d) { load(src, cache) }
        val waiter = async(d) { load(src, cache) }
        runCurrent()
        owner.cancel()
        runCurrent()
        assertFalse("1083" in cancelled)
        gates.getValue("1083").complete(f)
        runCurrent()
        assertEquals(FormationLoadState.Loaded(f), waiter.await())
        val w1 = launch(d) { load(src, cache, "719") }
        val w2 = launch(d) { load(src, cache, "719") }
        runCurrent()
        w1.cancel()
        runCurrent()
        assertFalse("719" in cancelled)
        w2.cancel()
        runCurrent()
        assertTrue("719" in cancelled)
    }

    @Test
    fun forceRefreshIgnoresStaleCompletion() = runTest {
        val d = StandardTestDispatcher(testScheduler)
        val stale = testFormation("stale")
        val fresh = testFormation("fresh")
        val cache = FormationCache(ttlMs = 180_000L)
        for ((train, succeeds) in listOf("1083" to true, "719" to false)) {
            val g0 = CompletableDeferred<Formation>()
            val g1 = CompletableDeferred<Formation>()
            var n = 0
            val src = fakeSource { if (n++ == 0) g0.await() else g1.await() }
            val slow = async(d) { load(src, cache, train) }
            runCurrent()
            val forced = async(d) { load(src, cache, train, force = true) }
            runCurrent()
            if (succeeds) g1.complete(fresh) else g1.completeExceptionally(RuntimeException("UNAVAILABLE"))
            runCurrent()
            val expected =
                if (succeeds) FormationLoadState.Loaded(fresh)
                else FormationLoadState.Unavailable(FormationMissing.FAILED)
            assertEquals(expected, forced.await())
            g0.complete(stale)
            runCurrent()
            assertEquals(FormationLoadState.Loaded(stale), slow.await())
            assertEquals(if (succeeds) expected else null, cache.get("SBBP|2026-12-16|$train", 1_000_000L))
        }
    }

    @Test
    fun reusesCachedResultAfterNotWaitingForBackoff() = runTest {
        val d = StandardTestDispatcher(testScheduler)
        val f = testFormation("1083")
        var calls = 0
        val src = fakeSource { if (++calls == 1) throw RuntimeException("UNAVAILABLE") else f }
        val cache = FormationCache()
        val sleeper = async(d) { load(src, cache, delays = longArrayOf(40_000L)) { testScheduler.currentTime } }
        runCurrent()
        assertEquals(1, calls)
        advanceTimeBy(5_000L)
        val fresh = async(d) { load(src, cache, delays = longArrayOf(40_000L)) { testScheduler.currentTime } }
        runCurrent()
        assertEquals(FormationLoadState.Loaded(f), fresh.await())
        assertEquals(2, calls)
        advanceTimeBy(35_000L)
        runCurrent()
        assertEquals(FormationLoadState.Loaded(f), sleeper.await())
        assertEquals(2, calls)
    }
}
