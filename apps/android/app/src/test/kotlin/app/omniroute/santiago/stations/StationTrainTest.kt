package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import java.io.File
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Placing a train by its sectors on the made-up station (platform 1: sector signs A, B, C at x −40, 0, 40; track 1 at y
 * 22).
 */
class StationTrainTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    @Test
    fun sectorsOfAPlatformAreReadInOrder() {
        assertEquals(listOf("A", "B", "C"), StationTrain.sectorNames(F, "1").sorted())
        // the order follows the platform from one end
        val names = StationTrain.sectorNames(F, "1")
        assertTrue(names == listOf("A", "B", "C") || names == listOf("C", "B", "A"))
    }

    @Test
    fun noSectorsNoTrain() {
        assertNull(StationTrain.layout(F, "3", listOf(Coach(1, 2, listOf("A"))), listOf("A")))
    }

    @Test
    fun aTrainWithoutAPlaceAndAStreetVehicleAreOnlyDrawn() {
        val stop = F.stops.first { it.isTrain && it.ref == "3" }
        val street = F.stops.first { !it.isTrain }
        val bus = StationTrain.Ride("bus", street.uic, street.ref, heading = 90.0)
        val rail = F.stops.first { it.isTrain && it.ref == "1" }
        val train = StationTrain.Ride("train", rail.uic, "1", coaches = listOf(Coach(7, 2)), sectors = listOf("A"))
        val both = StationTrain.others(F, null, null, listOf(bus, bus, train))
        // At one stop only the vehicle to board is drawn.
        assertEquals(listOf("bus", "train"), both.map { it.layout.kind })
        assertEquals(listOf(-1, -1), both.first().layout.cars.map { it.index })
        assertFalse(both.first().layout.offTrack)
        // A train whose place is known is not drawn twice.
        val own = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(7, 2, listOf("A"))), emptyList()))
        assertEquals(listOf("bus"), StationTrain.others(F, null, own, listOf(train, bus)).map { it.layout.kind })
        assertNull(StationTrain.layout(F, stop.ref, null, emptyList()))
    }

    @Test
    fun coachesStandOnTheTrackInTheirSectors() {
        val coaches =
            listOf(
                Coach(11, 1, listOf("A")),
                Coach(12, 2, listOf("A")),
                Coach(13, 2, listOf("B"), recommended = true),
                Coach(14, 2, listOf("B")),
                Coach(15, 2, listOf("C")),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
        assertFalse(t.offTrack)
        assertEquals(5, t.cars.size)
        // on track 1 (y 22), not on the platform's sector line (y 17)
        for (c in t.cars) {
            assertEquals(22.0, c.a.y, 0.01)
            assertEquals(22.0, c.b.y, 0.01)
        }
        // the platform is towards −y from the track
        assertTrue(t.side.y < -0.9)
        // coach 11 at the A end (x −40), coach 15 at the C end (x +40)
        val x = t.cars.associate { it.coach!!.number to (it.a.x + it.b.x) / 2 }
        assertTrue(x.getValue(11) < x.getValue(13) && x.getValue(13) < x.getValue(15))
        assertTrue(abs(x.getValue(13) - 0.0) < 20)
        // end to end at the usual length, one nose at either end
        for (c in t.cars) assertEquals(26.5, c.s1 - c.s0, 1e-6)
        assertTrue(t.cars.first().noseA && t.cars.last().noseB)
        assertEquals(2, t.cars.count { it.noseA || it.noseB })
    }

    @Test
    fun aFormationTheOtherWayRoundIsTurned() {
        val coaches = listOf(Coach(1, 2, listOf("C")), Coach(2, 2, listOf("B")), Coach(3, 2, listOf("A")))
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, emptyList()))
        val x = t.cars.associate { it.coach!!.number to (it.a.x + it.b.x) / 2 }
        assertTrue(x.getValue(1) > x.getValue(3))
    }

    @Test
    fun withoutCoachesTheTimetablesSectorsAreFilled() {
        val t = requireNotNull(StationTrain.layout(F, "1", null, listOf("A", "B")))
        assertTrue(t.cars.size >= 2)
        assertTrue(t.cars.all { it.coach == null })
        val lo = t.cars.minOf { minOf(it.a.x, it.b.x) }
        val hi = t.cars.maxOf { maxOf(it.a.x, it.b.x) }
        // sectors A and B: from the stretched end beyond A (−60) to halfway between B and C (+20)
        assertEquals(-60.0, lo, 0.5)
        assertEquals(20.0, hi, 0.5)
    }

    @Test
    fun unknownSectorsGiveSectorsButNoCars() {
        val t = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(1, 2, emptyList())), listOf("Z")))
        assertTrue(t.cars.isEmpty())
        assertEquals(3, t.sectors.size)
    }

    @Test
    fun theSectorToWalkToIsOneTheModelHas() {
        assertEquals("B", StationTrain.targetSector(F, "1", listOf("A", "B", "C")))
        assertEquals("C", StationTrain.targetSector(F, "1", listOf("C", "D")))
        assertNull(StationTrain.targetSector(F, "1", listOf("X")))
        assertNull(StationTrain.targetSector(F, "3", listOf("A")))
    }

    @Test
    fun platformNamesMatchByNumber() {
        assertTrue(StationTrain.samePlatform("7", "7A-D"))
        assertTrue(StationTrain.samePlatform("Gleis 7", "7"))
        assertFalse(StationTrain.samePlatform("7", "17"))
        assertFalse(StationTrain.samePlatform(null, "7"))
    }

    private fun real(key: String): Station3D.Model {
        fun text(name: String) = File("../../../data/stations3d/$name").readText()
        return StationScript.model(text("$key.js"), key, text("$key.solid.js"))
    }

    @Test
    fun onlyTrainsOnMetreGaugeAreNarrow() {
        for ((key, narrow, wide) in listOf(Triple("chur", "10", "8"), Triple("bern", "21", "7"))) {
            val model = real(key)
            for ((ref, expected) in listOf(narrow to true, wide to false)) {
                val train = StationTrain.layout(model, ref, null, emptyList(), approx = true)
                assertEquals("$key $ref", expected, requireNotNull(train).narrow)
            }
        }
    }

    @Test
    fun aTrainOfBernStandsWhereTheWayEnds() {
        val model = real("bern")
        val way =
            requireNotNull(
                model.rules.route(
                    StationRouter.Endpoint.Position(XY(-5.0, 18.0), 0.0),
                    StationRouter.Endpoint.Stop(StationRouter.StopRef("8507000", "8")),
                    StationRouter.Prefs(day = "2026-12-17"),
                    laid = true,
                ),
            )

        // The usual train stands where the way ends, until the real one is known.
        val usual = StationTrain.others(model, way, own = null, rides = emptyList()).first()
        assertTrue(usual.usual && !usual.arriving)
        assertTrue(StationTrain.samePlatform("8", usual.layout.ref))
        assertTrue(usual.layout.cars.sumOf { it.s1 - it.s0 } <= 4 * 26.5 + 1.0)
        val coaches = List(8) { Coach(it + 1, 2, listOf("ABCD".substring(it / 2, it / 2 + 1)), recommended = true) }
        val own = requireNotNull(StationTrain.layout(model, "8", coaches, listOf("A", "B", "C", "D")))
        val others = StationTrain.others(model, way, own, emptyList())
        assertTrue(others.none { StationTrain.samePlatform("8", it.layout.ref) })

        // The way goes into the nearest door of a coach to board, and to none of a train on another platform.
        val door = requireNotNull(StationTrain.doorway(own, way, selected = null))
        assertTrue((door.spot - way.points.last().xy).length < 12.0)
        val elsewhere = requireNotNull(StationTrain.layout(model, "7", coaches, listOf("A")))
        assertNull(StationTrain.doorway(elsewhere, way, null))
    }
}
