package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationTrain.Coach
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The boarding texts, the walk offer, the train's floor opened up, and names kept inside the view. */
class StationBoardingPolishTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val F
        get() = StationRouterTest.F

    private val order = listOf("A", "B", "C", "D", "E", "F", "G", "H")

    @Test
    fun sectorsThatFollowEachOtherAreARange() {
        assertEquals("C–H", StationTrain.sectorList(order, listOf("C", "D", "E", "F", "G", "H")))
        // given out of order, spelled differently or twice: still the platform's order
        assertEquals("C–E", StationTrain.sectorList(order, listOf("E", "c", "D", "C")))
        assertEquals("C–D", StationTrain.sectorList(order, listOf("C", "D")))
        assertEquals("C", StationTrain.sectorList(order, listOf("C")))
        assertEquals("", StationTrain.sectorList(order, emptyList()))
    }

    @Test
    fun bernEightUsesTheSameRangeAsTheDepartureBoardEvenWhenTheTrackIsReversed() {
        val backwards = order.asReversed()
        assertEquals("C–H", StationTrain.sectorList(backwards, listOf("H", "G", "F", "E", "D", "C")))
        assertEquals("C–D", StationTrain.sectorList(backwards, listOf("D", "C")))
        assertEquals("C, E", StationTrain.sectorList(backwards, listOf("E", "C")))
        assertEquals("B–A", StationTrain.sectorList(listOf("B", "A", "C"), listOf("A", "B")))
    }

    @Test
    fun gapsAndUnknownSectorsAreListed() {
        assertEquals("C, E", StationTrain.sectorList(order, listOf("E", "C")))
        // without the platform's order nothing is shortened to a range (no guessing from the letters)
        assertEquals("C, D", StationTrain.sectorList(emptyList(), listOf("C", "D")))
        assertEquals("C, D, X", StationTrain.sectorList(order, listOf("X", "C", "D")))
    }

    @Test
    fun walkOfferKeepsASectorYouChose() {
        val picks = listOf("A", "B", "C")
        // nothing chosen yet: the middle of the sectors to board in
        assertEquals("B", StationTrain.walkOffer(F, "1", picks, null))
        assertEquals("B", StationTrain.walkOffer(F, "1", picks, StationPoint.Platform("1")))
        // sector A chosen (one to board in): kept, no offer of B
        assertNull(StationTrain.walkOffer(F, "1", picks, StationPoint.Platform("1", sector = "A")))
        assertNull(StationTrain.walkOffer(F, "1", picks, StationPoint.Platform("1", sector = "b")))
        // a sector outside the ones to board in, or another platform: the offer stands
        assertEquals("A", StationTrain.walkOffer(F, "1", listOf("A", "B"), StationPoint.Platform("1", sector = "C")))
        assertEquals("B", StationTrain.walkOffer(F, "1", picks, StationPoint.Platform("2", sector = "A")))
        // sectors the model does not have: nothing to offer
        assertNull(StationTrain.walkOffer(F, "1", listOf("Q"), null))
        assertNull(StationTrain.walkOffer(F, "3", picks, null))
    }

    @Test
    fun coachCueNamesARangeInPlatformOrder() {
        val coaches =
            listOf(
                Coach(5, 2, listOf("A"), recommended = true),
                Coach(4, 2, listOf("B"), recommended = true),
                Coach(8, 1, listOf("C")),
            )
        val t = requireNotNull(StationTrain.layout(F, "1", coaches, listOf("A", "B", "C")))
        val cue = requireNotNull(StationTrain.boardingCue(t, null))
        assertEquals(listOf(5, 4), cue.numbers)
        val range = StationTrain.sectorRange(t, cue.sectors)
        assertEquals("A–B", range)
    }

    @Test
    fun namesOnlyWhollyInsideTheView() {
        assertTrue(labelFits(10f, 10f, 60f, 30f, 400f, 300f))
        assertTrue(labelFits(0f, 0f, 400f, 300f, 400f, 300f))
        // over the top (the screen's header), the sides or the bottom
        assertFalse(labelFits(10f, -4f, 60f, 16f, 400f, 300f))
        assertFalse(labelFits(-1f, 10f, 60f, 30f, 400f, 300f))
        assertFalse(labelFits(350f, 10f, 401f, 30f, 400f, 300f))
        assertFalse(labelFits(10f, 290f, 60f, 310f, 400f, 300f))
    }

    private fun state(): StationViewState {
        val s = StationViewState("8507000", CoroutineScope(Dispatchers.Unconfined), null, null, StationRouter.Prefs())
        s.train =
            requireNotNull(
                StationTrain.layout(
                    F,
                    "1",
                    listOf(Coach(5, 2, listOf("A"), recommended = true), Coach(8, 1, listOf("C"))),
                    listOf("A", "B", "C"),
                ),
            )
        return s
    }

    @Test
    fun focusingCoachesOpensTheTrainsFloor() {
        val s = state()
        val lv = s.train!!.level
        // nothing about the train yet
        assertNull(s.trainFloor)
        s.selectedCoach = 1
        assertEquals(lv, s.trainFloor!!, 1e-9)
        assertEquals(lv.toFloat(), s.focus.second, 1e-6f)
        // the floors below stay in view
        assertTrue(s.focus.first < -9999f)
        // framed by Show the train, without a coach chosen
        s.selectedCoach = null
        assertNull(s.trainFloor)
        s.frameOnTrain = true
        assertEquals(lv, s.trainFloor!!, 1e-9)
    }

    @Test
    fun allFloorsChosenByHandStays() {
        val s = state()
        s.selectedCoach = 1
        s.chooseFloor(null)
        assertTrue(s.allFloors)
        assertNull(s.trainFloor)
        s.selectedCoach = 0
        assertNull(s.trainFloor)
        assertTrue(s.focus.second > 9999f)
        // a floor chosen: that floor, and choosing one ends "all floors"
        s.chooseFloor(0.0)
        assertFalse(s.allFloors)
        assertEquals(Pair(0f, 0f), s.focus)
    }
}
