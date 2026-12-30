package app.omniroute.santiago.map

import app.omniroute.santiago.kante.coord
import java.io.IOException
import kante.v1.BBox
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VehicleLineSearchTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()
    private val bern = coord(46.95, 7.44)

    private fun line(name: String, category: String, mode: Mode, company: String = "BERNMOBIL") =
        Line.newBuilder().setName(name).setCategory(category).setMode(mode).setOperator(company).build()

    private val tram9 = line("9", "T", Mode.MODE_TRAM)
    private val bus9 = line("9", "B", Mode.MODE_BUS)
    private val s9 = line("S9", "S", Mode.MODE_RAIL, "SBB")

    private fun query(value: String) = requireNotNull(vehicleLineQuery(value))

    private fun vehicle(id: String, line: Line, longitude: Double, headsign: String) =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-16")
            .setLine(line)
            .setPoint(coord(46.95, longitude))
            .setHeadsign(headsign)
            .build()

    @Test
    fun recognisesWholeRouteQueriesAcrossLanguagesWithoutTreatingPostcodesAsLines() {
        for (text in listOf("9", "Linie 9", "linie9", "Ligne 9", "linea9", "Nr. 9", "line 009")) {
            assertEquals(text, VehicleLineQuery(null, "", "9"), query(text))
        }
        for (text in listOf("Tram 9", "tram9", "T9", "Tram 09", "Tramway 9", "Straßenbahn 9")) {
            assertEquals(text, VehicleLineQuery(Mode.MODE_TRAM, "", "9"), query(text))
        }
        for (text in listOf("Bus 12", "bus12", "B12", "Postauto 12", "autobus12", "Car 12")) {
            assertEquals(text, VehicleLineQuery(Mode.MODE_BUS, "", "12"), query(text))
        }
        for (text in listOf("IC 8", "Ic8", "IC-08", "ic   8")) {
            assertEquals(text, VehicleLineQuery(null, "ic", "8"), query(text))
        }
        assertEquals(VehicleLineQuery(null, "s", "1"), query("s 1"))
        assertEquals(VehicleLineQuery(null, "n", "1"), query("N1"))
        assertEquals(VehicleLineQuery(Mode.MODE_BUS, "n", "1"), query("Bus N1"))
        assertEquals(VehicleLineQuery(Mode.MODE_RAIL, "", "3"), query("S-Bahn 3"))
        for (word in
            listOf(
                "Kramgasse 9",
                "3011",
                "Bern",
                "Bahnhofstrasse 12",
                "",
                "9 to Bern",
                "Tram",
                "St. Gallen",
                "Neuchâtel",
                "IC 888888",
                "a".repeat(90) + "11",
            )) {
            assertNull(word, vehicleLineQuery(word))
        }
    }

    @Test
    fun numericTramAndBusQueriesKeepRailAndNightServicesDistinct() {
        assertTrue(query("9").matches(tram9))
        assertTrue(query("9").matches(bus9))
        assertFalse(query("9").matches(s9))
        assertTrue(query("Tram 9").matches(tram9))
        assertFalse(query("Tram 9").matches(bus9))
        assertTrue(query("Zug 9").matches(s9))
        assertTrue(query("s9").matches(s9))
        val ic = line("IC 08", "IC", Mode.MODE_RAIL)
        assertTrue(query("IC 8").matches(ic))
        assertFalse(query("IR 8").matches(ic))
        for (cat in listOf("N", "B")) {
            val night = line("N1", cat, Mode.MODE_BUS)
            assertTrue(query("N1").matches(night))
            assertFalse(query("1").matches(night))
        }
    }

    @Test
    fun groupPriorityIsProximityAndTheTwoMostFrequentHeadsignsAreKept() {
        val near = vehicle("near", tram9, 7.441, "Wankdorf")
        val other = vehicle("b", tram9, 7.45, "Wabern")
        val oldest = vehicle("c", tram9, 7.46, "Wabern")
        val bus = vehicle("d", bus9, 7.4401, "Bümpliz")
        val vbz = vehicle("e", tram9.toBuilder().setOperator("VBZ").build(), 8.54, "Triemli")
        val groups =
            nearbyLines(
                query("9"),
                listOf(
                    vbz,
                    oldest,
                    other,
                    near,
                    bus,
                    other,
                    vehicle("f", s9, 7.44, "Biel"),
                ),
                bern,
            )
        assertEquals(listOf(bus9, tram9, vbz.line), groups.map { it.line })
        assertEquals(listOf(near, other, oldest), groups[1].vehicles)
        assertEquals(listOf("Wabern", "Wankdorf"), groups[1].headsigns)
        val many = List(8) { vehicle("$it", bus9.toBuilder().setOperator("Company $it").build(), 7.44 + it, "A") }
        assertEquals(4, nearbyLines(query("9"), many, bern).size)
    }

    @Test
    fun snapshotCacheIsSharedWhileTypingAndWiderSearchOnlyRunsIfNecessary() = runBlocking {
        val calls = mutableListOf<BBox>()
        var elapsed = 1_000L
        val town = lineSearchBox(bern)
        val region = lineSearchBox(bern, true)
        val lookup =
            VehicleLineLookup(now = { elapsed }) { box ->
                calls.add(box)
                val v = if (box == town) vehicle("T9", tram9, 7.44, "Wabern") else vehicle("S9", s9, 7.65, "Biel")
                VehiclesResponse.newBuilder().addVehicles(v).setT(calls.size + 100).build()
            }
        assertEquals(101, lookup.find(query("9"), bern).engineTime)
        assertEquals(listOf(town), calls)
        assertEquals(region, lookup.find(query("S9"), bern).box)
        assertEquals(listOf(town, region), calls)
        assertTrue(lookup.find(query("IC8"), bern).rows.isEmpty())
        assertEquals(101, lookup.find(query("Tram 9"), coord(46.949, 7.441)).engineTime)
        assertEquals(2, calls.size)
        elapsed += 20_000L
        assertEquals(103, lookup.find(query("9"), bern).engineTime)
        assertEquals(listOf(town, region, town), calls)
    }

    @Test
    fun failedTownRequestDoesNotFanOutAndAStaleSearchCannotPopulateTheCache() = runBlocking {
        val received = CompletableDeferred<Unit>()
        val never = CompletableDeferred<Unit>()
        var attempts = 0
        val lookup = VehicleLineLookup {
            attempts++
            when (attempts) {
                1 -> throw IOException("offline")
                2 -> {
                    received.complete(Unit)
                    never.await()
                }
            }
            VehiclesResponse.newBuilder().addVehicles(vehicle("T9", tram9, 7.44, "Wabern")).build()
        }
        val failure = runCatching { lookup.find(query("9"), bern) }.exceptionOrNull()
        assertTrue(failure is IOException)
        assertEquals(1, attempts)
        val stale = launch { lookup.find(query("9"), bern) }
        received.await()
        stale.cancelAndJoin()
        assertEquals(1, lookup.find(query("9"), bern).rows.size)
        assertEquals(3, attempts)
    }
}
