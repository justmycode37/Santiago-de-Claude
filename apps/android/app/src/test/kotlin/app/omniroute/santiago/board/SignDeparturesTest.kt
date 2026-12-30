package app.omniroute.santiago.board

import app.omniroute.santiago.indoor.SignMatch
import kante.v1.Departure
import kante.v1.DeparturesResponse
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Quay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SignDeparturesTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private val nowSec = 1_000_000L
    private val nowMs = 5_000_000L

    private val track7 =
        Quay.newBuilder()
            .setId("q7")
            .setLabel("7")
            .setStationId("st:ch:1:sloid:7000")
            .setSloid("ch:1:sloid:7000:3:7")
            .build()
    private val track9 =
        Quay.newBuilder()
            .setId("q9")
            .setLabel("9")
            .setStationId("st:ch:1:sloid:7000")
            .setSloid("ch:1:sloid:7000:4:9")
            .build()
    private val busStop =
        Quay.newBuilder()
            .setId("qb")
            .setLabel("B")
            .setStationId("st:ch:1:sloid:7001")
            .setSloid("ch:1:sloid:7001:0:B")
            .build()

    private fun dep(trip: String, quay: Quay, line: String, to: String, dep: Long, cancelled: Boolean = false) =
        Departure.newBuilder()
            .setTripId(trip)
            .setServiceDate("2026-12-16")
            .setSeq(1)
            .setQuayId(quay.id)
            .setDep(dep.toInt())
            .setHeadsign(to)
            .setCancelled(cancelled)
            .setLine(
                Line.newBuilder().setName(line).setCategory(line.takeWhile { it.isLetter() }).setMode(Mode.MODE_RAIL),
            )
            .build()

    private fun bernBoard(): DeparturesResponse =
        DeparturesResponse.newBuilder()
            .setStation(Place.newBuilder().setId("st:Parentch:1:sloid:7000").setName("Bern"))
            .addQuays(track7)
            .addQuays(track9)
            .addQuays(busStop)
            .addDepartures(dep("ic", track7, "IC1", "Zürich HB", nowSec + 300))
            .addDepartures(dep("s1", track9, "S1", "Thun", nowSec + 600))
            .addDepartures(dep("gone", track9, "S2", "Langnau", nowSec - 120))
            .addDepartures(dep("off", track7, "IR15", "Luzern", nowSec + 900, cancelled = true))
            .addDepartures(dep("bus", busStop, "10", "Ostermundigen", nowSec + 60))
            .build()

    private fun cacheWith(key: String, response: DeparturesResponse, atMs: Long = nowMs - 10_000L) =
        BoardCache().apply { put(key, response, mergeDepartures(response), atMs) }

    @Test
    fun givesTheStationsLiveDeparturesUnderAnyOfItsIds() {
        val cache = cacheWith("st:Parentch:1:sloid:7000", bernBoard())
        val expected =
            setOf(
                SignMatch.Departure("7", "IC 1", "Zürich HB"),
                SignMatch.Departure("9", "S1", "Thun"),
            )
        for (id in listOf("st:Parentch:1:sloid:7000", "st:ch:1:sloid:7000", "8507000", " 8507000 ")) {
            val got = cachedSignDepartures(id, cache, nowMs, nowSec)
            assertEquals(id, expected.map { it.platform to it.to }.toSet(), got.map { it.platform to it.to }.toSet())
        }
    }

    @Test
    fun leavesOutCancelledDepartedAndNeighbouringStops() {
        val got = cachedSignDepartures("8507000", cacheWith("st:Parentch:1:sloid:7000", bernBoard()), nowMs, nowSec)
        val tos = got.map { it.to }
        assertTrue("Luzern" !in tos) // cancelled
        assertTrue("Langnau" !in tos) // left two minutes ago
        assertTrue("Ostermundigen" !in tos) // another station's stop on the same board
        assertEquals(2, got.size)
    }

    @Test
    fun aDepartureJustDueStaysAsOnTheBoard() {
        val response =
            DeparturesResponse.newBuilder()
                .addQuays(track7)
                .addDepartures(dep("due", track7, "IC1", "Basel SBB", nowSec - 20))
                .build()
        val got = cachedSignDepartures("8507000", cacheWith("st:ch:1:sloid:7000", response), nowMs, nowSec)
        assertEquals(listOf("Basel SBB"), got.map { it.to })
    }

    @Test
    fun staleOrOtherStationsBoardsGiveNothing() {
        val stale = cacheWith("st:Parentch:1:sloid:7000", bernBoard(), atMs = nowMs - BOARD_RECENT_CACHE_MS)
        assertTrue(cachedSignDepartures("8507000", stale, nowMs, nowSec).isEmpty())
        val fresh = cacheWith("st:Parentch:1:sloid:7000", bernBoard())
        assertTrue(cachedSignDepartures("8503000", fresh, nowMs, nowSec).isEmpty())
        assertTrue(cachedSignDepartures("st:Parentch:1:sloid:3000", fresh, nowMs, nowSec).isEmpty())
        assertTrue(cachedSignDepartures("bern", fresh, nowMs, nowSec).isEmpty())
        assertTrue(cachedSignDepartures("", fresh, nowMs, nowSec).isEmpty())
    }

    @Test
    fun theNewestMatchingBoardWins() {
        val cache = cacheWith("st:Parentch:1:sloid:7000", bernBoard(), atMs = nowMs - 40_000L)
        val newer =
            DeparturesResponse.newBuilder()
                .addQuays(track7)
                .addDepartures(dep("new", track7, "EC7", "Milano Centrale", nowSec + 100))
                .build()
        cache.put("st:ch:1:sloid:7000", newer, mergeDepartures(newer), nowMs - 5_000L)
        assertEquals(listOf("Milano Centrale"), cachedSignDepartures("8507000", cache, nowMs, nowSec).map { it.to })
    }

    @Test
    fun aNonSwissIdMatchesOnlyItsOwnBoard() {
        val quay = Quay.newBuilder().setId("de1").setLabel("3").setStationId("de:08111:6115").build()
        val response =
            DeparturesResponse.newBuilder()
                .setStation(Place.newBuilder().setId("de:08111:6115"))
                .addQuays(quay)
                .addDepartures(dep("ice", quay, "ICE5", "Basel Bad Bf", nowSec + 400))
                .build()
        val cache = cacheWith("de:08111:6115", response)
        assertEquals(listOf("3"), cachedSignDepartures("de:08111:6115", cache, nowMs, nowSec).map { it.platform })
        assertTrue(cachedSignDepartures("de:08111:6116", cache, nowMs, nowSec).isEmpty())
    }
}
