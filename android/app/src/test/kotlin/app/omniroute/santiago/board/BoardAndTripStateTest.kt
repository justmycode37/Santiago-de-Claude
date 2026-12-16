package app.omniroute.santiago.board

import app.omniroute.santiago.kante.KanteException
import kante.v1.Departure
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Formation
import kante.v1.FormationRequest
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Occupancy
import kante.v1.OccupancyLevel
import kante.v1.Position
import kante.v1.PositionState
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.QuayDepartures
import kante.v1.QuayNoun
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BoardAndTripStateTest {

    @Test
    fun mergeDeparturesDeduplicatesAndIncludesTopUps() {
        val q1 = Quay.newBuilder().setId("q1").setLabel("7").setNoun(QuayNoun.QUAY_NOUN_TRACK)
            .setAccess(QuayAccess.QUAY_ACCESS_AUTONOMOUS).build()
        val q2 = Quay.newBuilder().setId("q2").setLabel("12").setNoun(QuayNoun.QUAY_NOUN_TRACK)
            .setAccess(QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE).build()

        val dep1 = Departure.newBuilder()
            .setTripId("t1").setServiceDate("2026-12-16").setSeq(1)
            .setDep(2000).setAimedDep(1800).setLive(true).setQuayId("q1")
            .setHeadsign("Zürich HB")
            .setLine(Line.newBuilder().setCategory("IC").setName("IC1").setMode(Mode.MODE_RAIL))
            .build()
        val dep2 = Departure.newBuilder()
            .setTripId("t2").setServiceDate("2026-12-16").setSeq(1)
            .setDep(2500).setQuayId("q2").setPlannedLabel("7")
            .setHeadsign("Thun")
            .setLine(Line.newBuilder().setCategory("S").setName("S1").setMode(Mode.MODE_RAIL))
            .build()

        val response = DeparturesResponse.newBuilder()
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
        assertEquals(3, rows[0].lateMin) // floor((2000 - 1800) / 60) = 3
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

        val expired = toBoardRow(
            Departure.newBuilder().setTripId("old").setServiceDate("2026-12-16").setSeq(1)
                .setDep(900).setQuayId("q7").setHeadsign("Gone").build(),
            q7,
        )
        val on7 = toBoardRow(
            Departure.newBuilder().setTripId("stay").setServiceDate("2026-12-16").setSeq(1)
                .setDep(1100).setQuayId("q7").setHeadsign("Basel").build(),
            q7,
        )
        val movedFrom7To12 = toBoardRow(
            Departure.newBuilder().setTripId("moved").setServiceDate("2026-12-16").setSeq(1)
                .setDep(1200).setQuayId("q12").setPlannedLabel("7").setHeadsign("Brig").build(),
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
        val fake = object : BoardDataSource {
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
    fun buildStopItemsMarksPassedCurrentBetweenAndOccupancy() {
        val occ = Occupancy.newBuilder()
            .setFirst(OccupancyLevel.OCCUPANCY_LEVEL_LOW)
            .setSecond(OccupancyLevel.OCCUPANCY_LEVEL_HIGH)
            .build()
        val trip = Trip.newBuilder()
            .setTripId("ic8")
            .setServiceDate("2026-12-16")
            .setLine(Line.newBuilder().setCategory("IC").setName("IC8").setMode(Mode.MODE_RAIL))
            .addCalls(
                StopCall.newBuilder()
                    .setSeq(1).setDep(1000).setAimedDep(1000).setLive(true)
                    .setOccupancy(occ)
                    .setQuay(Quay.newBuilder().setStationId("st:Parentch:1:sloid:7000").setStationName("Bern").setLabel("7")),
            )
            .addCalls(
                StopCall.newBuilder()
                    .setSeq(2).setArr(1300).setDep(1360).setAimedDep(1240).setLive(true)
                    .setPlannedLabel("4")
                    .setQuay(Quay.newBuilder().setStationId("st:Parentch:1:sloid:3000").setStationName("Zürich HB").setLabel("31")),
            )
            .setPosition(
                Position.newBuilder()
                    .setState(PositionState.POSITION_STATE_BETWEEN)
                    .setSeq(1).setNextSeq(2).setDep(1000).setArr(1300).setFrac(0.5f).setT(1150),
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

        // occupancyForStop falls back to stop 1 when stop 2 has no occupancy
        val chosenOcc = occupancyForStop(trip, selectedSeq = 2)
        assertNotNull(chosenOcc)
        assertEquals(OccupancyLevel.OCCUPANCY_LEVEL_HIGH, chosenOcc!!.second)
    }

    @Test
    fun classifyRpcFailureMapsKanteExceptionCodes() {
        assertEquals(RpcFailureKind.NOT_FOUND, classifyRpcFailure(KanteException(3, "bad station")))
        assertEquals(RpcFailureKind.NOT_FOUND, classifyRpcFailure(KanteException(5, "not found")))
        assertEquals(RpcFailureKind.NO_KEY, classifyRpcFailure(KanteException(9, "no formation key")))
        assertEquals(RpcFailureKind.NO_KEY, classifyRpcFailure(KanteException(12, "unimplemented")))
        assertEquals(RpcFailureKind.TRANSIENT, classifyRpcFailure(KanteException(14, "unavailable")))
        assertEquals(RpcFailureKind.TRANSIENT, classifyRpcFailure(KanteException(4, "timeout")))
    }
}
