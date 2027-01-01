package app.omniroute.santiago.board

import app.omniroute.santiago.kante.KanteException
import java.time.ZonedDateTime
import kante.v1.Departure
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.Place
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.QuayDepartures
import kante.v1.QuayNoun
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BoardAndTripStateTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun rememberedCancellationsApplyToTopUpsUntilLiveDataReinstatesTheTrip() {
        val cache = BoardCache()
        val call = Departure.newBuilder().setTripId("a").setServiceDate("20261221").setSeq(2).setDep(500)
        val live = DeparturesResponse.newBuilder().setRealtime(true)
        cache.cancellations.mark(live.addDepartures(call.setCancelled(true)).build(), 100_000L)
        val plan =
            DeparturesResponse.newBuilder()
                .addTopUps(QuayDepartures.newBuilder().addDepartures(call.setCancelled(false)))
                .build()
        assertTrue(mergeDepartures(cache.cancellations.mark(plan, 101_000L)).single().cancelled)
        cache.cancellations.mark(live.clearDepartures().addDepartures(call).build(), 102_000L)
        assertFalse(mergeDepartures(cache.cancellations.mark(plan, 103_000L)).single().cancelled)
    }

    @Test
    fun mergeDeparturesDeduplicatesAndIncludesTopUps() {
        val q1 =
            Quay.newBuilder()
                .setId("q1")
                .setLabel("7")
                .setNoun(QuayNoun.QUAY_NOUN_TRACK)
                .setAccess(QuayAccess.QUAY_ACCESS_AUTONOMOUS)
                .build()
        val q2 =
            Quay.newBuilder()
                .setId("q2")
                .setLabel("12")
                .setNoun(QuayNoun.QUAY_NOUN_TRACK)
                .setAccess(QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE)
                .build()

        val dep1 =
            Departure.newBuilder()
                .setTripId("t1")
                .setServiceDate("2026-12-16")
                .setSeq(1)
                .setDep(2000)
                .setAimedDep(1850)
                .setLive(true)
                .setQuayId("q1")
                .setHeadsign("Zürich HB")
                .setLine(Line.newBuilder().setCategory("IC").setName("IC1").setMode(Mode.MODE_RAIL))
                .build()
        val dep2 =
            Departure.newBuilder()
                .setTripId("t2")
                .setServiceDate("2026-12-16")
                .setSeq(1)
                .setDep(2500)
                .setQuayId("q2")
                .setPlannedLabel("7")
                .setHeadsign("Thun")
                .setLine(Line.newBuilder().setCategory("S").setName("S1").setMode(Mode.MODE_RAIL))
                .build()

        val response =
            DeparturesResponse.newBuilder()
                .addQuays(q1)
                .addQuays(q2)
                .addDepartures(dep1)
                .addTopUps(
                    QuayDepartures.newBuilder()
                        .setQuayId("q1")
                        .addDepartures(dep1) // duplicate -> ignored
                        .build(),
                )
                .addTopUps(
                    QuayDepartures.newBuilder()
                        .setQuayId("q2")
                        .addDepartures(dep2) // new quay top-up -> included
                        .build(),
                )
                .build()

        val rows = mergeDepartures(response)
        assertEquals(2, rows.size)
        assertEquals("IC 1", rows[0].lineLabel)
        assertEquals(3, rows[0].lateMin)
        assertFalse(rows[0].platformChanged)

        assertEquals("S1", rows[1].lineLabel)
        assertTrue(rows[1].platformChanged)
        assertEquals("7", rows[1].plannedPlatformKey)
        assertEquals("12", rows[1].platformKey)
    }

    @Test
    fun filterVisibleRowsExpiresDepartedKeepsMovedAwayAndFiltersWheelchair() {
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").setAccess(QuayAccess.QUAY_ACCESS_AUTONOMOUS).build()
        val q12 = Quay.newBuilder().setId("q12").setLabel("12").setAccess(QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE).build()

        val expired =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId("old")
                    .setServiceDate("2026-12-16")
                    .setSeq(1)
                    .setDep(900)
                    .setQuayId("q7")
                    .setHeadsign("Gone")
                    .build(),
                q7,
            )
        val on7 =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId("stay")
                    .setServiceDate("2026-12-16")
                    .setSeq(1)
                    .setDep(1100)
                    .setQuayId("q7")
                    .setHeadsign("Basel")
                    .build(),
                q7,
            )
        val movedFrom7To12 =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId("moved")
                    .setServiceDate("2026-12-16")
                    .setSeq(1)
                    .setDep(1200)
                    .setQuayId("q12")
                    .setPlannedLabel("7")
                    .setHeadsign("Brig")
                    .build(),
                q12,
            )

        val all = listOf(expired, on7, movedFrom7To12)

        // At nowSec = 1000, expired (900) is dropped; filtering by platform "7" keeps both on7 and movedFrom7To12
        val onPlat7 = filterVisibleRows(all, nowSec = 1000L, selectedPlatformKey = "7", wheelchairOnly = false)
        assertFalse(onPlat7.showingOtherPlatforms)
        assertEquals(listOf("stay", "moved"), onPlat7.rows.map { it.tripId })

        // Wheelchair step-free filter leaves only q7 (autonomous)
        val stepFree = filterVisibleRows(all, nowSec = 1000L, selectedPlatformKey = null, wheelchairOnly = true)
        assertEquals(listOf("stay"), stepFree.rows.map { it.tripId })

        // Platform with no departures falls back to other platforms with showingOtherPlatforms = true
        val onPlat99 = filterVisibleRows(all, nowSec = 1000L, selectedPlatformKey = "99", wheelchairOnly = false)
        assertTrue(onPlat99.showingOtherPlatforms)
        assertEquals(2, onPlat99.rows.size)
    }

    @Test
    fun fetchDeparturesFallsBackWithoutParentPrefixOnRefusal() = runBlocking {
        val seenIds = mutableListOf<String>()
        val fake =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    seenIds.add(request.station)
                    if ("Parent" in request.station) {
                        throw IllegalArgumentException("INVALID_ARGUMENT: unknown station")
                    }
                    return DeparturesResponse.newBuilder().setRealtime(true).build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        val res = fetchDeparturesWithFallback(fake, "st:Parentch:1:sloid:7000")
        assertTrue(res.realtime)
        assertEquals(listOf("st:Parentch:1:sloid:7000", "st:ch:1:sloid:7000"), seenIds)
    }

    @Test
    fun boardCacheExpiresAfterTtl() {
        val cache = BoardCache(ttlMs = 60_000L)
        val res = DeparturesResponse.getDefaultInstance()
        cache.put("st:1", res, emptyList(), nowMs = 10_000L)
        assertNotNull(cache.get("st:1", nowMs = 50_000L))
        assertEquals(null, cache.get("st:1", nowMs = 70_000L))
    }

    @Test
    fun stopDelaysAndAnnouncementsUseTheDisplayedMinutes() {
        val planned = (7 * 60 + 12) * 60 // 08:12 in Zurich
        val call =
            StopCall.newBuilder()
                .setLive(true)
                .setAimedArr(planned)
                .setArr(planned + 8 * 60 + 30)
                .setAimedDep(planned + 60)
                .setDep(planned + 9 * 60 + 30)
        val trip = Trip.newBuilder().addCalls(call).build()
        val stop = buildStopItems(trip, null, nowSec = 0L).single()
        assertEquals(8, stop.arrDelayMin)
        assertEquals(8, stop.depDelayMin)
        val arrival = formatSwissTime(stop.arrSec!!)
        val departure = formatSwissTime(stop.depSec!!)
        val spoken = stopDescription(BoardWords(emptyMap()), stop, arrival, departure)
        assertEquals("08:20 – 08:21, +8 min", spoken)
    }

    @Test
    fun buildStopItemsMarksPassedCurrentBetweenAndOccupancy() {
        val occ =
            Occupancy.newBuilder()
                .setFirst(OccupancyLevel.OCCUPANCY_LEVEL_LOW)
                .setSecond(OccupancyLevel.OCCUPANCY_LEVEL_HIGH)
                .build()
        val trip =
            Trip.newBuilder()
                .setTripId("ic8")
                .setServiceDate("2026-12-16")
                .setLine(Line.newBuilder().setCategory("IC").setName("IC8").setMode(Mode.MODE_RAIL))
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setDep(1000)
                        .setAimedDep(1000)
                        .setLive(true)
                        .setOccupancy(occ)
                        .setQuay(
                            Quay.newBuilder()
                                .setStationId("st:Parentch:1:sloid:7000")
                                .setStationName("Bern")
                                .setLabel("7"),
                        ),
                )
                .addCalls(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setArr(1300)
                        .setDep(1360)
                        .setAimedDep(1240)
                        .setLive(true)
                        .setPlannedLabel("4")
                        .setQuay(
                            Quay.newBuilder()
                                .setStationId("st:Parentch:1:sloid:3000")
                                .setStationName("Zürich HB")
                                .setLabel("31"),
                        ),
                )
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(2)
                        .setDep(1000)
                        .setArr(1300)
                        .setFrac(0.5f)
                        .setT(1150),
                )
                .build()

        val pos = advancePosition(trip.position, trip.callsList, nowSec = 1150L)
        val items = buildStopItems(trip, pos, nowSec = 1150L, formationUics = setOf("8507000"))

        assertEquals(2, items.size)
        assertTrue(items[0].isOrigin)
        assertTrue(items[0].isPassed)
        assertTrue(items[0].vehicleBetweenAfter)
        assertTrue(items[0].hasFormationAtStop)
        assertNotNull(items[0].occupancy)

        assertTrue(items[1].isDestination)
        assertTrue(items[1].isNext)
        assertFalse(items[1].isPassed)
        assertTrue(items[1].platformChanged)
        assertEquals(2, items[1].depDelayMin)

        // Never use an earlier stop's forecast at the selected stop.
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_HIGH, items[0].occupancy?.second)
        assertNull(items[1].occupancy)
    }

    @Test
    fun classifyRpcFailureMapsKanteExceptionCodes() {
        assertEquals(RpcFailureKind.NOT_FOUND, classifyRpcFailure(KanteException(3, "bad station")))
        assertEquals(RpcFailureKind.NOT_FOUND, classifyRpcFailure(KanteException(5, "not found")))
        assertEquals(RpcFailureKind.NO_KEY, classifyRpcFailure(KanteException(9, "no formation key")))
        assertEquals(RpcFailureKind.TRANSIENT, classifyRpcFailure(KanteException(14, "unavailable")))
        assertEquals(RpcFailureKind.TRANSIENT, classifyRpcFailure(KanteException(4, "timeout")))
    }

    @Test
    fun laterPaginationFailureNeverStalesHealthyBoardAndRecoversOnRetry() = runBlocking {
        val station = Place.newBuilder().setId("st:Parentch:1:sloid:7000").setName("Bern").build()
        val quay = Quay.newBuilder().setId("q7").setLabel("7").build()
        val baseSec = 1_800_000_000L
        val initialDeps =
            (0 until 12).map { idx ->
                val dep = (baseSec + idx * 120L).toInt()
                Departure.newBuilder()
                    .setTripId("t-$idx")
                    .setServiceDate("2026-12-21")
                    .setSeq(1)
                    .setDep(dep)
                    .setAimedDep(dep)
                    .setLive(true)
                    .setQuayId("q7")
                    .setHeadsign("Zürich HB")
                    .setLine(Line.newBuilder().setCategory("IC").setName("1").setMode(Mode.MODE_RAIL))
                    .build()
            }
        val laterDepSec = (baseSec + 2_400L).toInt()
        val laterDep =
            Departure.newBuilder()
                .setTripId("t-later")
                .setServiceDate("2026-12-21")
                .setSeq(1)
                .setDep(laterDepSec)
                .setAimedDep(laterDepSec)
                .setLive(true)
                .setQuayId("q7")
                .setHeadsign("St. Gallen")
                .setLine(Line.newBuilder().setCategory("IC").setName("1").setMode(Mode.MODE_RAIL))
                .build()

        var failLater = true
        val seenTimes = mutableListOf<Int?>()
        val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    seenTimes += if (request.hasTime()) request.time else null
                    if (request.hasTime()) {
                        if (failLater) throw KanteException(14, "UNAVAILABLE")
                        return DeparturesResponse.newBuilder()
                            .setRealtime(true)
                            .addQuays(quay)
                            .addDepartures(laterDep)
                            .build()
                    }
                    return DeparturesResponse.newBuilder()
                        .setStation(station)
                        .setRealtime(true)
                        .addQuays(quay)
                        .addAllDepartures(initialDeps)
                        .build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        val controller =
            BoardSessionController(
                station = station,
                dataSource = source,
                cache = BoardCache(),
                clockMs = { 50_000L },
                engineNowMs = { baseSec * 1000L },
            )

        controller.loadBoard(silent = false)
        assertEquals(12, controller.uiState.allRows.size)
        assertNull(controller.uiState.staleSinceMs)
        assertFalse(controller.uiState.laterLoadFailed)

        // Later pagination fails -> healthy board stays fresh (staleSinceMs remains null) and laterLoadFailed is set
        val okFirstTry = controller.loadLaterFromServer()
        assertFalse(okFirstTry)
        assertTrue(controller.uiState.laterLoadFailed)
        assertFalse(controller.uiState.isLoadingLater)
        assertNull(controller.uiState.staleSinceMs)
        assertNull(controller.uiState.error)
        assertEquals(12, controller.uiState.allRows.size)
        assertEquals(50_000L, controller.uiState.lastLoadedMs)

        // Background silent refresh keeps laterLoadFailed intact so the user's inline retry does not vanish
        controller.loadBoard(silent = true)
        assertTrue(controller.uiState.laterLoadFailed)
        assertNull(controller.uiState.staleSinceMs)

        // Inline retry succeeds -> laterLoadFailed clears, rows merge, and visibleLimit advances
        failLater = false
        val okRetry = controller.loadLaterFromServer()
        assertTrue(okRetry)
        assertFalse(controller.uiState.laterLoadFailed)
        assertNull(controller.uiState.staleSinceMs)
        assertEquals(13, controller.uiState.allRows.size)
        assertEquals("t-later", controller.uiState.allRows.last().tripId)
        assertEquals(BOARD_INITIAL_LIMIT + BOARD_PAGE_STEP, controller.uiState.visibleLimit)
        assertEquals((baseSec + 11 * 120L + 1L).toInt(), seenTimes.last())
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun staleRequestRacesCannotOverwriteNewerRefreshOrLeakCancelledPagination() =
        runTest(StandardTestDispatcher()) {
            val station = Place.newBuilder().setId("st:1").setName("Bern").build()
            val quay = Quay.newBuilder().setId("q1").setLabel("1").build()
            val slowGate = CompletableDeferred<Unit>()
            val laterGate = CompletableDeferred<Unit>()
            var callCount = 0

            fun depResponse(headsign: String) =
                DeparturesResponse.newBuilder()
                    .setRealtime(true)
                    .addQuays(quay)
                    .addDepartures(
                        Departure.newBuilder()
                            .setTripId("trip-$headsign")
                            .setServiceDate("2026-12-21")
                            .setSeq(1)
                            .setDep(2_000)
                            .setQuayId("q1")
                            .setHeadsign(headsign)
                            .build(),
                    )
                    .build()

            val source =
                object : BoardDataSource {
                    override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                        if (request.hasTime()) {
                            laterGate.await()
                            return depResponse("StaleLaterStation")
                        }
                        val idx = ++callCount
                        if (idx == 1) {
                            slowGate.await()
                            throw KanteException(14, "slow older request failed")
                        }
                        return depResponse("FreshNewerLoad")
                    }

                    override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                    override suspend fun getFormation(request: FormationRequest): Formation =
                        Formation.getDefaultInstance()
                }

            val controller =
                BoardSessionController(
                    station = station,
                    dataSource = source,
                    cache = BoardCache(),
                    clockMs = { testScheduler.currentTime + 1_000L },
                    engineNowMs = { 1_000_000L },
                )

            // Start slow load #1, then immediately launch newer load #2
            val slowJob = launch { controller.loadBoard(silent = false) }
            runCurrent()
            val freshJob = launch { controller.loadBoard(silent = false) }
            runCurrent()
            freshJob.join()

            assertEquals(listOf("FreshNewerLoad"), controller.uiState.allRows.map { it.headsign })
            assertNull(controller.uiState.staleSinceMs)
            assertNull(controller.uiState.error)

            // Release slow load #1 (which fails): must NOT overwrite or stale load #2
            slowGate.complete(Unit)
            slowJob.join()
            assertEquals(listOf("FreshNewerLoad"), controller.uiState.allRows.map { it.headsign })
            assertNull(controller.uiState.staleSinceMs)
            assertNull(controller.uiState.error)

            // Start later-departures pagination, then cancel (simulating station switch) before response arrives
            controller.launchLater(this, hasMoreLocal = false)
            runCurrent()
            assertTrue(controller.uiState.isLoadingLater)
            controller.cancelAll()
            laterGate.complete(Unit)
            runCurrent()
            assertFalse(controller.uiState.isLoadingLater)
            assertEquals(listOf("FreshNewerLoad"), controller.uiState.allRows.map { it.headsign })
        }

    @Test
    fun groupBoardRowsAvoidsSingleGroupClutterAndSplitsImminentHoursAndTomorrow() {
        // 2026-12-21 14:10 CET = 1797858600
        val nowSec = 1_797_858_600L
        fun makeRow(id: String, depSec: Long) =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId(id)
                    .setServiceDate("2026-12-21")
                    .setSeq(1)
                    .setDep(depSec.toInt())
                    .setHeadsign("Dest $id")
                    .build(),
                null,
            )

        // Single upcoming bucket on the same day -> no section title clutter
        val singleWindow = listOf(makeRow("a", nowSec + 600L), makeRow("b", nowSec + 1200L))
        val singleGrouped = groupBoardRows(singleWindow, nowSec)
        assertEquals(1, singleGrouped.size)
        assertNull(singleGrouped[0].titleKey)
        assertNull(singleGrouped[0].clockHeading)

        // Imminent (<5m), near-term later, future hour (>=60m in new hour), and tomorrow rollover
        val multiHorizon =
            listOf(
                makeRow("now1", nowSec + 90L), // 14:11 -> Leaves now
                makeRow("soon1", nowSec + 900L), // 14:25 -> Later
                makeRow("soon2", nowSec + 3100L), // 15:01 (<60m, enters hour 15) -> stays in Later
                makeRow("same15", nowSec + 4200L), // 15:20 (still hour 15 -> never mid-hour split!)
                makeRow("hour16", nowSec + 7200L), // 16:10 (>=60m, hour 16) -> 16:00
                makeRow("tom", nowSec + 12L * 3600L), // 02:10 next day -> Tomorrow
            )
        val sections = groupBoardRows(multiHorizon, nowSec)
        assertEquals(4, sections.size)
        assertEquals("Leaves now", sections[0].titleKey)
        assertEquals(listOf("now1"), sections[0].rows.map { it.tripId })

        assertEquals("Later", sections[1].titleKey)
        assertEquals(listOf("soon1", "soon2", "same15"), sections[1].rows.map { it.tripId })

        assertEquals("16:00", sections[2].clockHeading)
        assertEquals(listOf("hour16"), sections[2].rows.map { it.tripId })

        assertEquals("Tomorrow", sections[3].titleKey)
        assertEquals(listOf("tom"), sections[3].rows.map { it.tripId })
    }

    @Test
    fun statusSemanticsCaptureEarlyExtraDisruptionSummaryAndOfflineErrors() = runBlocking {
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
        val earlyRow =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId("early")
                    .setServiceDate("2026-12-21")
                    .setSeq(1)
                    .setDep(880)
                    .setAimedDep(970)
                    .setLive(true)
                    .setQuayId("q7")
                    .setHeadsign("Bern")
                    .build(),
                q7,
            )
        assertEquals(2, earlyRow.earlyMin)
        assertEquals(0, earlyRow.lateMin)
        assertEquals(DepartureStatusKind.EARLY, earlyRow.statusKind())
        val spoken = departureDescription(BoardWords(emptyMap()), earlyRow, formatSwissTime(earlyRow.depSec), false)
        assertTrue(spoken.contains("−2 min early"))

        val extraRow =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId("extra")
                    .setServiceDate("2026-12-21")
                    .setSeq(1)
                    .setDep(1200)
                    .setLive(true)
                    .setQuayId("q7")
                    .setHeadsign("Replacement")
                    .build(),
                q7,
            )
        assertTrue(extraRow.isExtra)
        assertEquals(DepartureStatusKind.EXTRA, extraRow.statusKind())

        val platChangedRow = earlyRow.copy(key = "p", earlyMin = 0, platformChanged = true, lateMin = 6)
        val cancelledRow = earlyRow.copy(key = "c", cancelled = true, platformChanged = true, lateMin = 10)
        val summary = summarizeBoardDisruptions(listOf(earlyRow, platChangedRow, cancelledRow))
        assertEquals(1, summary.cancelledCount)
        assertEquals(1, summary.platformChangeCount)
        assertEquals(1, summary.majorDelayCount)

        val station = Place.newBuilder().setId("st:missing").setName("Ghost").build()
        val offlineSource =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                    throw KanteException(14, "offline")

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }
        val offlineCtrl = BoardSessionController(station, offlineSource, cache = BoardCache())
        offlineCtrl.loadBoard(silent = false, isOffline = true)
        assertEquals("No connection", offlineCtrl.uiState.error)
        assertTrue(offlineCtrl.uiState.isOffline)
    }

    @Test
    fun groupBoardRowsKeepsMidnightGraceImminentAndPreservesDstTransitions() {
        fun makeRow(id: String, depSec: Long) =
            toBoardRow(
                Departure.newBuilder()
                    .setTripId(id)
                    .setServiceDate("2026-12-22")
                    .setSeq(1)
                    .setDep(depSec.toInt())
                    .setHeadsign("Dest $id")
                    .build(),
                null,
            )

        // Midnight grace: 00:00:10 on 2026-12-22 with a 23:59:50 departure from 2026-12-21 (-20 s)
        val midnightNow = ZonedDateTime.of(2026, 12, 22, 0, 0, 10, 0, SWISS_ZONE).toEpochSecond()
        val graceRow = makeRow("grace", midnightNow - 20L)
        val soonRow = makeRow("soon", midnightNow + 12 * 60L)
        val hour1Row = makeRow("hour1", midnightNow + 75 * 60L)
        val tomorrowRow = makeRow("tom", ZonedDateTime.of(2026, 12, 23, 0, 5, 0, 0, SWISS_ZONE).toEpochSecond())

        val midnightSections = groupBoardRows(listOf(graceRow, soonRow, hour1Row, tomorrowRow), midnightNow)
        assertEquals(4, midnightSections.size)
        assertEquals(BoardGroupKind.IMMINENT, midnightSections[0].kind)
        assertEquals("Leaves now", midnightSections[0].titleKey)
        assertEquals(listOf("grace"), midnightSections[0].rows.map { it.tripId })
        assertEquals(BoardGroupKind.UPCOMING, midnightSections[1].kind)
        assertEquals("Later", midnightSections[1].titleKey)
        assertEquals(listOf("soon"), midnightSections[1].rows.map { it.tripId })
        assertEquals(BoardGroupKind.HOUR_BLOCK, midnightSections[2].kind)
        assertEquals("01:00", midnightSections[2].clockHeading)
        assertEquals(listOf("hour1"), midnightSections[2].rows.map { it.tripId })
        assertEquals(BoardGroupKind.NEXT_DAY, midnightSections[3].kind)
        assertEquals("Tomorrow", midnightSections[3].titleKey)
        assertEquals(listOf("tom"), midnightSections[3].rows.map { it.tripId })

        // Single midnight-grace row stays an untitled IMMINENT group, never NEXT_DAY with yesterday's ISO date
        val graceOnly = groupBoardRows(listOf(graceRow), midnightNow)
        assertEquals(1, graceOnly.size)
        assertEquals(BoardGroupKind.IMMINENT, graceOnly[0].kind)
        assertNull(graceOnly[0].titleKey)
        assertNull(graceOnly[0].clockHeading)

        // DST spring-forward (2026-03-29: 01:59 CET -> 03:00 CEST, 23-hour day)
        val springNow = ZonedDateTime.of(2026, 3, 29, 1, 30, 0, 0, SWISS_ZONE).toEpochSecond()
        val springSections =
            groupBoardRows(
                listOf(
                    makeRow("s1", springNow + 15 * 60L), // 01:45 CET
                    makeRow("s2", springNow + 40 * 60L), // 03:10 CEST (< 60m)
                    makeRow("s3", springNow + 75 * 60L), // 03:45 CEST (same hour as s2 -> stays in UPCOMING)
                    makeRow("s4", springNow + 100 * 60L), // 04:10 CEST -> 04:00 block
                    makeRow("s5", ZonedDateTime.of(2026, 3, 30, 0, 5, 0, 0, SWISS_ZONE).toEpochSecond()),
                ),
                springNow,
            )
        assertEquals(3, springSections.size)
        assertEquals(BoardGroupKind.UPCOMING, springSections[0].kind)
        assertEquals(listOf("s1", "s2", "s3"), springSections[0].rows.map { it.tripId })
        assertEquals("04:00", springSections[1].clockHeading)
        assertEquals(listOf("s4"), springSections[1].rows.map { it.tripId })
        assertEquals("Tomorrow", springSections[2].titleKey)
        assertEquals(listOf("s5"), springSections[2].rows.map { it.tripId })

        // DST fall-back (2026-10-25: 02:xx CEST repeats as 02:xx CET, 25-hour day)
        val fallNow = ZonedDateTime.of(2026, 10, 25, 1, 30, 0, 0, SWISS_ZONE).toEpochSecond()
        val fallSections =
            groupBoardRows(
                listOf(
                    makeRow("f1", fallNow + 40 * 60L), // 02:10 CEST (+02:00)
                    makeRow("f2", fallNow + 75 * 60L), // 02:45 CEST (+02:00, same physical hour)
                    makeRow("f3", fallNow + 105 * 60L), // 02:15 CET (+01:00, second physical 02:00 hour)
                    makeRow("f4", ZonedDateTime.of(2026, 10, 25, 23, 50, 0, 0, SWISS_ZONE).toEpochSecond()),
                    makeRow("f5", ZonedDateTime.of(2026, 10, 26, 0, 10, 0, 0, SWISS_ZONE).toEpochSecond()),
                ),
                fallNow,
            )
        assertEquals(4, fallSections.size)
        assertEquals(BoardGroupKind.UPCOMING, fallSections[0].kind)
        assertEquals(listOf("f1", "f2"), fallSections[0].rows.map { it.tripId })
        assertEquals("02:00", fallSections[1].clockHeading)
        assertEquals(listOf("f3"), fallSections[1].rows.map { it.tripId })
        assertEquals("23:00", fallSections[2].clockHeading)
        assertEquals(listOf("f4"), fallSections[2].rows.map { it.tripId })
        assertEquals("Tomorrow", fallSections[3].titleKey)
        assertEquals(listOf("f5"), fallSections[3].rows.map { it.tripId })

        // Repeated 02:00 hour blocks on fall-back day must have distinct section keys for LazyColumn
        val fallEarlyNow = ZonedDateTime.of(2026, 10, 25, 0, 30, 0, 0, SWISS_ZONE).toEpochSecond()
        val twoAmSections =
            groupBoardRows(
                listOf(
                    makeRow("cest", fallEarlyNow + 105 * 60L), // 02:15 CEST
                    makeRow("cet", fallEarlyNow + 165 * 60L), // 02:15 CET
                ),
                fallEarlyNow,
            )
        assertEquals(2, twoAmSections.size)
        assertEquals("02:00", twoAmSections[0].clockHeading)
        assertEquals("02:00", twoAmSections[1].clockHeading)
        assertTrue(twoAmSections[0].key != twoAmSections[1].key)
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun silentRefreshPreservesPagedTailDoesNotResurrectExhaustedPagesAndHandlesPageOverlap() =
        runTest(StandardTestDispatcher()) {
            val baseSec = 1_800_000_000L
            val stationA = Place.newBuilder().setId("st:A").setName("Bern").build()
            val stationB = Place.newBuilder().setId("st:B").setName("Olten").build()
            val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
            val q12 = Quay.newBuilder().setId("q12").setLabel("12").build()
            val ic = Line.newBuilder().setCategory("IC").setName("8").setMode(Mode.MODE_RAIL).build()

            fun dep(id: String, sec: Long, aimedSec: Long = sec, quayId: String = "q7") =
                Departure.newBuilder()
                    .setTripId(id)
                    .setServiceDate("2026-12-21")
                    .setSeq(1)
                    .setDep(sec.toInt())
                    .setAimedDep(aimedSec.toInt())
                    .setLive(true)
                    .setQuayId(quayId)
                    .setHeadsign("Zürich HB")
                    .setLine(ic)
                    .build()

            var primaryCall = 0
            val source =
                object : BoardDataSource {
                    override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                        if (request.station == stationB.id) {
                            return DeparturesResponse.newBuilder()
                                .setStation(stationB)
                                .setRealtime(true)
                                .addQuays(q7)
                                .addDepartures(dep("b-only", baseSec + 120L))
                                .build()
                        }
                        if (request.hasTime()) {
                            return DeparturesResponse.newBuilder()
                                .setRealtime(true)
                                .addQuays(q7)
                                .addQuays(q12)
                                .addAllDepartures(
                                    (0 until 5).map { idx -> dep("tail-$idx", baseSec + 6_200L + idx * 60L) },
                                )
                                .build()
                        }
                        val call = ++primaryCall
                        val deps =
                            if (call == 1) {
                                (0 until 100).map { idx -> dep("p-$idx", baseSec + idx * 60L) }
                            } else {
                                // Larger than previous allRows (110 > 105), includes a delayed train jumping past tail
                                // AND a fresher live update for tail-0 now inside Page 1.
                                buildList {
                                    repeat(108) { idx -> add(dep("p2-$idx", baseSec + 60L + idx * 50L)) }
                                    add(dep("tail-0", baseSec + 6_440L, aimedSec = baseSec + 6_200L, quayId = "q12"))
                                    add(dep("delayed-jump", baseSec + 9_000L, aimedSec = baseSec + 5_500L))
                                }
                            }
                        return DeparturesResponse.newBuilder()
                            .setStation(stationA)
                            .setRealtime(true)
                            .addQuays(q7)
                            .addQuays(q12)
                            .addAllDepartures(deps)
                            .build()
                    }

                    override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                    override suspend fun getFormation(request: FormationRequest): Formation =
                        Formation.getDefaultInstance()
                }

            val sharedCache = BoardCache()
            val ctrlA =
                BoardSessionController(
                    station = stationA,
                    dataSource = source,
                    cache = sharedCache,
                    clockMs = { testScheduler.currentTime + 1_000L },
                    engineNowMs = { baseSec * 1000L },
                )

            ctrlA.loadBoard(silent = false)
            assertEquals(100, ctrlA.uiState.allRows.size)
            assertTrue(ctrlA.uiState.hasMoreServerPages)

            // Load partial second page -> exhausts server pages
            assertTrue(ctrlA.loadLaterFromServer())
            assertEquals(105, ctrlA.uiState.allRows.size)
            assertFalse(ctrlA.uiState.hasMoreServerPages)

            // Silent refresh returns 110 rows (> 105), a delayed train past tail, and a fresher tail-0
            ctrlA.loadBoard(silent = true)
            assertFalse("Silent refresh must not resurrect exhausted pages", ctrlA.uiState.hasMoreServerPages)
            val idsAfterSilent = ctrlA.uiState.allRows.map { it.tripId }.toSet()
            assertTrue(
                idsAfterSilent.containsAll(listOf("tail-0", "tail-1", "tail-2", "tail-3", "tail-4", "delayed-jump")),
            )
            val updatedTail0 = ctrlA.uiState.allRows.first { it.tripId == "tail-0" }
            assertEquals("12", updatedTail0.platformLabel)
            assertEquals(4, updatedTail0.lateMin)

            // Place switch to Station B isolates pagination and rows cleanly
            ctrlA.cancelAll()
            val ctrlB =
                BoardSessionController(
                    station = stationB,
                    dataSource = source,
                    cache = sharedCache,
                    clockMs = { testScheduler.currentTime + 2_000L },
                    engineNowMs = { baseSec * 1000L },
                )
            ctrlB.loadBoard(silent = false)
            assertEquals(listOf("b-only"), ctrlB.uiState.allRows.map { it.tripId })
            assertFalse(ctrlB.uiState.hasMoreServerPages)

            // Delayed later page must not overwrite fresher rows from a silent refresh that landed first
            val laterGate = CompletableDeferred<Unit>()
            var overlapPrimaryCalls = 0
            val overlapSource =
                object : BoardDataSource {
                    override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                        if (request.hasTime()) {
                            laterGate.await()
                            return DeparturesResponse.newBuilder()
                                .setRealtime(true)
                                .addQuays(q7)
                                .addQuays(q12)
                                .addDepartures(dep("overlap", baseSec + 2_100L, quayId = "q7"))
                                .addDepartures(dep("brand-new-tail", baseSec + 3_000L, quayId = "q7"))
                                .build()
                        }
                        val call = ++overlapPrimaryCalls
                        val b =
                            DeparturesResponse.newBuilder()
                                .setStation(stationA)
                                .setRealtime(true)
                                .addQuays(q7)
                                .addQuays(q12)
                        b.addDepartures(dep("p0", baseSec + 100L, quayId = "q7"))
                        if (call >= 2) {
                            b.addDepartures(
                                dep("overlap", baseSec + 2_280L, aimedSec = baseSec + 2_100L, quayId = "q12"),
                            )
                        }
                        return b.build()
                    }

                    override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                    override suspend fun getFormation(request: FormationRequest): Formation =
                        Formation.getDefaultInstance()
                }
            val overlapCtrl =
                BoardSessionController(
                    station = stationA,
                    dataSource = overlapSource,
                    cache = BoardCache(),
                    clockMs = { testScheduler.currentTime + 3_000L },
                    engineNowMs = { baseSec * 1000L },
                )
            overlapCtrl.loadBoard(silent = false)
            val delayedLaterJob = overlapCtrl.launchLater(this, hasMoreLocal = false)
            runCurrent()
            // Fresh silent refresh finishes before delayed later page
            overlapCtrl.loadBoard(silent = true)
            laterGate.complete(Unit)
            delayedLaterJob?.join()
            val overlapRow = overlapCtrl.uiState.allRows.first { it.tripId == "overlap" }
            assertEquals("12", overlapRow.platformLabel)
            assertEquals(3, overlapRow.lateMin)
            assertTrue(overlapCtrl.uiState.allRows.any { it.tripId == "brand-new-tail" })
        }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun liveHeaderFlagRecoversWithLaterPagesAndDowngradesWithTheNextPrimaryAnswer() =
        runTest(StandardTestDispatcher()) {
            val baseSec = 1_800_000_000L
            val station = Place.newBuilder().setId("st:feed").setName("Bern").build()
            val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
            var primaryLive = false
            var laterLive = true
            var laterEmpty = false
            var failPrimary = false
            var failLater = true
            var laterGate: CompletableDeferred<Unit>? = null
            var laterPages = 0

            fun dep(id: String, sec: Long, live: Boolean) =
                Departure.newBuilder()
                    .setTripId(id)
                    .setServiceDate("2026-12-21")
                    .setSeq(1)
                    .setDep(sec.toInt())
                    .setAimedDep(sec.toInt())
                    .setLive(live)
                    .setQuayId("q7")
                    .setHeadsign("Zürich HB")
                    .build()

            val source =
                object : BoardDataSource {
                    override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                        val response = DeparturesResponse.newBuilder().addQuays(q7)
                        if (request.hasTime()) {
                            // What the engine knew when the page was asked, however late the answer arrives.
                            val live = laterLive
                            val empty = laterEmpty
                            laterGate?.await()
                            if (failLater) throw KanteException(14, "UNAVAILABLE")
                            if (!empty) response.addDepartures(dep("later-${++laterPages}", request.time + 59L, live))
                            return response.setRealtime(live).build()
                        }
                        if (failPrimary) throw KanteException(14, "UNAVAILABLE")
                        return response
                            .setStation(station)
                            .setRealtime(primaryLive)
                            .addDepartures(dep("p0", baseSec + 100L, primaryLive))
                            .addDepartures(dep("p1", baseSec + 200L, primaryLive))
                            .build()
                    }

                    override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                    override suspend fun getFormation(request: FormationRequest): Formation =
                        Formation.getDefaultInstance()
                }

            val controller =
                BoardSessionController(
                    station = station,
                    dataSource = source,
                    cache = BoardCache(),
                    clockMs = { 50_000L },
                    engineNowMs = { baseSec * 1000L },
                )
            fun ids() = controller.uiState.allRows.map { it.tripId }

            controller.loadBoard(silent = false)
            assertFalse(controller.uiState.realtime)

            // A failed page and a page with nothing to add leave the flag alone
            assertFalse(controller.loadLaterFromServer())
            assertFalse(controller.uiState.realtime)
            failLater = false
            laterEmpty = true
            assertTrue(controller.loadLaterFromServer())
            assertFalse(controller.uiState.realtime)

            // Live service returns with the next page: header and rows agree
            laterEmpty = false
            assertTrue(controller.loadLaterFromServer())
            assertTrue(controller.uiState.realtime)
            assertEquals(listOf("p0", "p1", "later-1"), ids())
            assertTrue(controller.uiState.allRows.last().live)

            // Offline refresh keeps rows and flag; the offline and stale state rank above it
            failPrimary = true
            controller.loadBoard(silent = true, isOffline = true)
            assertTrue(controller.uiState.realtime)
            assertTrue(controller.uiState.isOffline)
            assertNotNull(controller.uiState.staleSinceMs)
            assertEquals(listOf("p0", "p1", "later-1"), ids())

            // The next primary answer has no live data: the flag drops although the older paged row is preserved
            failPrimary = false
            controller.loadBoard(silent = true)
            assertFalse(controller.uiState.realtime)
            assertFalse(controller.uiState.isOffline)
            assertNull(controller.uiState.staleSinceMs)
            assertEquals(listOf("p0", "p1", "later-1"), ids())

            // A timetable-only page does not take live times away from the primary rows above it
            primaryLive = true
            controller.loadBoard(silent = true)
            assertTrue(controller.uiState.realtime)
            laterLive = false
            assertTrue(controller.loadLaterFromServer())
            assertTrue(controller.uiState.realtime)
            assertEquals(listOf("p0", "p1", "later-1", "later-2"), ids())

            // A page asked before a newer timetable-only answer cannot switch the flag back on
            primaryLive = false
            controller.loadBoard(silent = false)
            assertFalse(controller.uiState.realtime)
            laterLive = true
            laterGate = CompletableDeferred()
            val overtaken = controller.launchLater(this, hasMoreLocal = false)
            runCurrent()
            controller.loadBoard(silent = true)
            laterGate?.complete(Unit)
            overtaken?.join()
            assertFalse(controller.uiState.realtime)
            assertEquals(listOf("p0", "p1", "later-3"), ids())

            // A newer refresh that fails has said nothing, so the page still counts
            controller.loadBoard(silent = false)
            laterGate = CompletableDeferred()
            val unanswered = controller.launchLater(this, hasMoreLocal = false)
            runCurrent()
            failPrimary = true
            controller.loadBoard(silent = true)
            laterGate?.complete(Unit)
            unanswered?.join()
            assertTrue(controller.uiState.realtime)
            assertNotNull(controller.uiState.staleSinceMs)
        }

    @Test
    fun offlineStateTracksLiveConnectivityWithoutStaleCaptureOrHidingFreshRows() = runBlocking {
        val baseSec = 1_800_000_000L
        val station = Place.newBuilder().setId("st:net").setName("Bern").build()
        val q7 = Quay.newBuilder().setId("q7").setLabel("7").build()
        var fail = true
        var dropMidFlight = true
        lateinit var controller: BoardSessionController

        val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
                    if (fail) {
                        // Simulate connectivity dropping mid-request after the first loadBoard began
                        if (dropMidFlight) {
                            dropMidFlight = false
                            controller.setNetworkOffline(true)
                        }
                        throw KanteException(14, "UNAVAILABLE")
                    }
                    return DeparturesResponse.newBuilder()
                        .setStation(station)
                        .setRealtime(true)
                        .addQuays(q7)
                        .addDepartures(
                            Departure.newBuilder()
                                .setTripId("fresh-1")
                                .setServiceDate("2026-12-21")
                                .setSeq(1)
                                .setDep((baseSec + 300L).toInt())
                                .setAimedDep((baseSec + 300L).toInt())
                                .setLive(true)
                                .setQuayId("q7")
                                .setHeadsign("Zürich HB")
                                .build(),
                        )
                        .build()
                }

                override suspend fun getTrip(request: TripRequest): Trip = Trip.getDefaultInstance()

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        controller =
            BoardSessionController(
                station = station,
                dataSource = source,
                cache = BoardCache(),
                clockMs = { 50_000L },
                engineNowMs = { baseSec * 1000L },
            )

        // Started online, went offline mid-flight -> catch evaluates live offline state
        controller.loadBoard(silent = false)
        assertEquals("No connection", controller.uiState.error)
        assertTrue(controller.uiState.isOffline)

        // Reconnect clears stale offline flag; online failure reports truthful server error
        controller.setNetworkOffline(false)
        assertFalse(controller.uiState.isOffline)
        controller.loadBoard(silent = false)
        assertEquals("Departures could not be loaded.", controller.uiState.error)
        assertFalse(controller.uiState.isOffline)

        // Recover fresh rows, then drop connectivity -> fresh rows remain intact
        fail = false
        controller.loadBoard(silent = false)
        assertEquals(listOf("fresh-1"), controller.uiState.allRows.map { it.tripId })
        assertNull(controller.uiState.staleSinceMs)

        fail = true
        controller.setNetworkOffline(true)
        assertEquals(listOf("fresh-1"), controller.uiState.allRows.map { it.tripId })
        controller.loadBoard(silent = true)
        assertEquals(listOf("fresh-1"), controller.uiState.allRows.map { it.tripId })
        assertNotNull(controller.uiState.staleSinceMs)
        assertTrue(controller.uiState.isOffline)

        // Reconnect clears stale offline flag immediately even before next refresh succeeds
        controller.setNetworkOffline(false)
        assertFalse(controller.uiState.isOffline)
        assertEquals(listOf("fresh-1"), controller.uiState.allRows.map { it.tripId })
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun tripSessionControllerCancelsDisposedAndSupersededLoadsWithoutStaleCallbacks() =
        runTest(StandardTestDispatcher()) {
            val reqA = TripRequest.newBuilder().setId("trip-a").setDate("2026-12-21").build()
            val reqB = TripRequest.newBuilder().setId("trip-b").setDate("2026-12-21").build()
            val tripA = Trip.newBuilder().setTripId("trip-a").setServiceDate("2026-12-21").setHeadsign("Genève").build()
            val tripB1 =
                Trip.newBuilder().setTripId("trip-b").setServiceDate("2026-12-21").setHeadsign("Lugano Old").build()
            val tripB2 =
                Trip.newBuilder().setTripId("trip-b").setServiceDate("2026-12-21").setHeadsign("Lugano Fresh").build()

            val gateA = CompletableDeferred<Unit>()
            val gateB1 = CompletableDeferred<Unit>()
            var bCalls = 0
            val source =
                object : BoardDataSource {
                    override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                        DeparturesResponse.getDefaultInstance()

                    override suspend fun getTrip(request: TripRequest): Trip =
                        when (request.id) {
                            "trip-a" -> {
                                gateA.await()
                                tripA
                            }
                            else -> {
                                if (++bCalls == 1) {
                                    gateB1.await()
                                    tripB1
                                } else {
                                    tripB2
                                }
                            }
                        }

                    override suspend fun getFormation(request: FormationRequest): Formation =
                        Formation.getDefaultInstance()
                }

            val loadedHeadsigns = mutableListOf<String>()
            val ctrlA = TripSessionController(request = reqA, dataSource = source, clockMs = { 1_000L })
            val jobA = ctrlA.launchLoad(this, silent = false) { t, _ -> loadedHeadsigns += t.headsign }
            runCurrent()

            // Switch from Trip A to Trip B: dispose A before it resolves
            ctrlA.cancelAll()
            gateA.complete(Unit)
            jobA.join()
            assertNull(ctrlA.uiState.trip)
            assertTrue(loadedHeadsigns.isEmpty())

            // Superseded slow load #1 on Trip B must never overwrite or invoke onLoaded after load #2
            val ctrlB = TripSessionController(request = reqB, dataSource = source, clockMs = { 2_000L })
            val slowB = launch { ctrlB.loadTrip(silent = false) { t, _ -> loadedHeadsigns += t.headsign } }
            runCurrent()
            val freshB = launch { ctrlB.loadTrip(silent = false) { t, _ -> loadedHeadsigns += t.headsign } }
            runCurrent()
            freshB.join()
            gateB1.complete(Unit)
            slowB.join()

            assertEquals("Lugano Fresh", ctrlB.uiState.trip?.headsign)
            assertEquals(listOf("Lugano Fresh"), loadedHeadsigns)
        }

    @Test
    fun selectedFormationStopMovesOffAStopMarkedSkippedOnRefresh() = runBlocking {
        val nowSec = 1_800_000_000L
        val req = TripRequest.newBuilder().setId("ic-skip").setDate("2026-12-21").build()
        fun call(seq: Int, name: String, dep: Long, skipped: Boolean = false) =
            StopCall.newBuilder()
                .setSeq(seq)
                .setArr((dep - 60L).toInt())
                .setDep(dep.toInt())
                .setSkipped(skipped)
                .setQuay(Quay.newBuilder().setStationId("st:$seq").setStationName(name).setLabel("$seq"))
                .build()

        var version = 0
        val initial =
            Trip.newBuilder()
                .setTripId("ic-skip")
                .setServiceDate("2026-12-21")
                .setLine(Line.newBuilder().setCategory("IC").setName("IC1").setMode(Mode.MODE_RAIL))
                .addCalls(call(1, "Bern", nowSec - 120L))
                .addCalls(call(2, "Olten", nowSec + 600L))
                .addCalls(call(3, "Zürich HB", nowSec + 1_200L))
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(2)
                        .setDep((nowSec - 120L).toInt())
                        .setArr((nowSec + 540L).toInt())
                        .setT(nowSec.toInt()),
                )
                .build()
        val skippedOlten =
            initial
                .toBuilder()
                .setCalls(1, call(2, "Olten", nowSec + 600L, skipped = true))
                .setPosition(
                    Position.newBuilder()
                        .setState(PositionState.POSITION_STATE_BETWEEN)
                        .setSeq(1)
                        .setNextSeq(3)
                        .setDep((nowSec - 120L).toInt())
                        .setArr((nowSec + 1_140L).toInt())
                        .setT(nowSec.toInt()),
                )
                .build()

        val source =
            object : BoardDataSource {
                override suspend fun departures(request: DeparturesRequest): DeparturesResponse =
                    DeparturesResponse.getDefaultInstance()

                override suspend fun getTrip(request: TripRequest): Trip = if (version++ == 0) initial else skippedOlten

                override suspend fun getFormation(request: FormationRequest): Formation = Formation.getDefaultInstance()
            }

        val controller =
            TripSessionController(
                request = req,
                dataSource = source,
                clockMs = { nowSec * 1_000L },
                engineFromPhoneMs = { it },
            )
        controller.loadTrip(silent = false)
        controller.selectFormationStop(2)
        assertEquals(2, controller.uiState.selectedFormationSeq)

        controller.loadTrip(silent = true)
        assertEquals(3, controller.uiState.selectedFormationSeq)
    }

    @Test
    fun adaptiveDepartureRowEngagesOnNarrowViewportsLargeFontAndWidePlatforms() {
        assertTrue(
            shouldUseCompactDepartureRow(
                360f,
                1.3f,
                hasFollowAction = true,
                showPlatform = true,
                hasWidePlatform = true,
            ),
        )
        assertTrue(shouldUseCompactDepartureRow(360f, 1.3f, hasFollowAction = false, showPlatform = false))
        assertTrue(shouldUseCompactDepartureRow(360f, 1.0f, hasFollowAction = true, showPlatform = true))
        assertFalse(shouldUseCompactDepartureRow(360f, 1.0f, hasFollowAction = true, showPlatform = false))
        assertFalse(
            shouldUseCompactDepartureRow(
                412f,
                1.0f,
                hasFollowAction = true,
                showPlatform = true,
                hasWidePlatform = false,
            ),
        )
        assertTrue(
            shouldUseCompactDepartureRow(
                412f,
                1.0f,
                hasFollowAction = true,
                showPlatform = true,
                hasWidePlatform = true,
            ),
        )
        assertFalse(
            shouldUseCompactDepartureRow(
                600f,
                1.3f,
                hasFollowAction = true,
                showPlatform = true,
                hasWidePlatform = true,
            ),
        )
    }
}
