package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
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
        assertEquals(listOf("bus", "train"), both.map { it.kind })
        assertEquals(listOf(-1, -1), both.first().cars.map { it.index })
        assertFalse(both.first().offTrack)
        assertTrue(StationTrain.mesh(F, both.first(), StationPalette.LIGHT).vertexCount > 0)
        // A train whose place is known is not drawn twice.
        val own = requireNotNull(StationTrain.layout(F, "1", listOf(Coach(7, 2, listOf("A"))), emptyList()))
        assertEquals(listOf("bus"), StationTrain.others(F, null, own, listOf(train, bus)).map { it.kind })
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
        for (c in t.cars) assertEquals(StationTrain.COACH_M, c.s1 - c.s0, 1e-6)
        assertTrue(t.cars.first().noseA && t.cars.last().noseB)
        assertEquals(2, t.cars.count { it.noseA || it.noseB })
        // the recommended coach's middle is near sector B
        val mid = requireNotNull(t.recommendedMid)
        assertTrue(abs(mid.x - x.getValue(13)) < 0.01)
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

    @Test
    fun meshAndLabelsAreOnThePlatformsLevel() {
        val coaches = listOf(Coach(11, 1, listOf("A")), Coach(12, 2, listOf("B"), recommended = true))
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, emptyList()))
        val m = StationTrain.mesh(F, t, StationPalette.LIGHT)
        assertTrue(m.vertexCount > 0)
        assertEquals(0, m.vertexCount % 3)
        // every vertex carries level 0 (the floor filter), opaque alpha, and spans from track-bed undercarriage to
        // arched roof
        var under = 0
        var body = 0
        var roof = 0
        for (i in 0 until m.vertexCount) {
            val o = i * MeshData.STRIDE
            assertEquals(1f, m.data[o + 9], 1e-5f)
            assertEquals(0f, m.data[o + 10], 0f)
            assertEquals(0f, m.data[o + 11], 0f)
            val y = m.data[o + 1]
            assertTrue("unexpected height $y", y in -1.10f..3.75f)
            if (y < -0.2f) under++
            if (y in 0.4f..2.8f) body++
            if (y > 3.4f) roof++
        }
        assertTrue(under > 0 && body > 0 && roof > 0)
        val labels = StationTrain.labels(F, t)
        assertEquals(setOf("A", "B", "C"), labels.filter { it.kind == "sector" }.map { it.text }.toSet())
        assertEquals(listOf("12"), labels.filter { it.kind == "coach-pick" }.map { it.text })
        assertNotNull(labels.firstOrNull { it.kind == "coach" && it.text == "11" })
    }

    @Test
    fun aTapOnAFloorFindsItForIAmHere() {
        // straight down on the underpass (level −1, x −6…6, y −30…30) at y = 0, between the platforms
        val c = StationCamera(0.0, -5.0, 0.0, 60.0, 0.0, 1.55)
        val ray = StationPick.ray(c, 100f, 100f, 200f, 200f)
        val hit = requireNotNull(StationPick.surface(F, ray, 1.0))
        assertEquals(-1.0, hit.level, 0.0)
        assertTrue(hit.refs.isEmpty())
        assertTrue(abs(hit.x) < 0.5 && abs(hit.y) < 0.5)
        // on platform 1/2 the surface is the platform, with its refs
        val p =
            requireNotNull(
                StationPick.surface(
                    F,
                    StationPick.ray(c.copy(targetY = 0.0, targetZ = -14.0), 100f, 100f, 200f, 200f),
                    1.0,
                ),
            )
        assertEquals(listOf("1", "2"), p.refs)
        assertEquals(0.0, p.level, 0.0)
    }
}
