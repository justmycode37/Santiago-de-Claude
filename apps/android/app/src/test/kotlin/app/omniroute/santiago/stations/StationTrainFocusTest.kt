package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Your train on the made-up station (platform 1: sector signs A, B, C at x −40, 0, 40; track 1 at y 22): sector names
 * matched as the formation spells them, and the cue at the end of the walk.
 */
class StationTrainFocusTest {
    @get:org.junit.Rule val formationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    /** Ten coaches over A–C, all recommended (a long train: the cue must not name them all for one sector). */
    private fun longTrain(): StationTrain.Layout {
        val coaches =
            (1..9).map { i ->
                val sec =
                    when {
                        i <= 3 -> "A"
                        i <= 6 -> "B"
                        else -> "C"
                    }
                Coach(20 - i, 2, listOf(sec), recommended = true)
            }
        return requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
    }

    @Test
    fun sectorNamesMatchHoweverTheyAreSpelt() {
        assertEquals("E", StationTrain.sectorKey("E"))
        assertEquals("E", StationTrain.sectorKey(" e "))
        assertEquals("E", StationTrain.sectorKey("Sektor E"))
        assertEquals("E", StationTrain.sectorKey("Sector E"))
        assertEquals("E", StationTrain.sectorKey("7E"))
        assertEquals("AB", StationTrain.sectorKey("AB"))
        // not a sector of that form: kept (no guess at another sector)
        assertEquals("12", StationTrain.sectorKey("12"))
        // a formation saying "Sektor b" places its coach in the model's B
        val t =
            requireNotNull(
                StationTrain.layout(F, "1", listOf(Coach(5, 2, listOf("Sektor b"), recommended = true)), emptyList()),
            )
        assertEquals(1, t.cars.size)
        assertTrue(abs((t.cars[0].a.x + t.cars[0].b.x) / 2) < 20)
        // the sector to walk to is in the model's spelling
        assertEquals("B", StationTrain.targetSector(F, "1", listOf("sektor b")))
    }

    @Test
    fun theCueNamesTheCoachesOfTheSectorWalkedTo() {
        val t = longTrain()
        val cue = requireNotNull(StationTrain.boardingCue(t, "B"))
        assertTrue(cue.inSector)
        assertEquals(listOf("B"), cue.sectors)
        assertEquals(setOf(14, 15, 16), cue.numbers.toSet())
        // the same with the formation's spelling of the sector
        assertEquals(cue, StationTrain.boardingCue(t, "Sektor b"))
        // no sector: all of them, the sectors as a range in platform order
        val all = requireNotNull(StationTrain.boardingCue(t, null))
        assertFalse(all.inSector)
        assertEquals(9, all.numbers.size)
        val range = StationTrain.sectorRange(t, all.sectors)
        assertTrue(range == "A–C" || range == "C–A")
    }

    @Test
    fun withoutAPickInTheSectorTheOpenCoachesThereAreNamed() {
        val coaches =
            listOf(
                Coach(1, 2, listOf("A")),
                Coach(2, 2, listOf("B")),
                Coach(3, 2, listOf("B"), closed = true),
                Coach(4, 2, listOf("C")),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, emptyList()))
        val cue = requireNotNull(StationTrain.boardingCue(t, "B"))
        assertEquals(listOf(2), cue.numbers)
        assertFalse(cue.inSector)
        // nothing known to name
        val bare = requireNotNull(StationTrain.layout(F, "1", null, listOf("A", "B")))
        assertNull(StationTrain.boardingCue(bare, "A"))
    }

    @Test
    fun sectorsThatDoNotFollowEachOtherAreListed() {
        val t = longTrain()
        assertEquals("A, C", StationTrain.sectorRange(t, listOf("A", "C")))
        assertEquals("B", StationTrain.sectorRange(t, listOf("B")))
    }
}
