package app.omniroute.santiago.journeys

import kante.v1.Choice
import kante.v1.CoverKind
import kante.v1.Covered
import kante.v1.Floor
import kante.v1.Journey
import kante.v1.Offer
import kante.v1.Outside
import kante.v1.OutsideWait
import kante.v1.PlanResponse
import kante.v1.StopCover
import org.junit.Assert.*
import org.junit.Test

class LessOutsideTest {
    @get:org.junit.Rule val sharedRules = app.omniroute.santiago.kante.SharedRules.use()

    private fun Journey.waiting(secs: Double, vararg waits: OutsideWait.Builder) =
        toBuilder().setOutside(Outside.newBuilder().setSecs(secs).addAllWaits(waits.map { it.build() })).build()

    private fun wait(ride: Int, secs: Int, cover: StopCover) =
        OutsideWait.newBuilder().setRide(ride).setSecs(secs).setCover(cover)

    private fun Journey.spans() = exposure(waiting(0.0))!!.spans

    // Four equal eastward segments starting at 47.37, 8.5 (protocol polyline, 7 places).
    private val eastward = "_ijof[_s~baD?_pR?_pR?_pR?_pR"

    private fun cover(from: Int, to: Int, kind: CoverKind) =
        Covered.newBuilder().setKind(kind).setFrom(from).setTo(to).build()

    @Test
    fun indoorArcadeStreetAndBelowStreet() {
        val leg =
            walk(0, 400) {
                setGeometry(eastward)
                addCovered(cover(0, 1, CoverKind.COVER_KIND_INDOORS))
                addCovered(cover(1, 2, CoverKind.COVER_KIND_ARCADE))
                for (level in listOf(0f, 0f, 0f, 0f, -1f)) addLevels(Floor.newBuilder().setLevel(level))
            }
        val spans = trip("walk", leg).spans()
        assertEquals(listOf(Cover.INDOOR, Cover.ROOF, Cover.OPEN, Cover.UNDER), spans.map { it.cover })
    }

    @Test
    fun mergesContiguousStretchesAndFallsBackForUnmappedWalks() {
        val covered =
            walk(0, 400) {
                setGeometry(eastward)
                addCovered(cover(2, 99, CoverKind.COVER_KIND_INDOORS))
            }
        val spans = trip("valid", covered).spans()
        assertEquals(listOf(Cover.OPEN, Cover.INDOOR), spans.map { it.cover })
        val guessed = covered.toBuilder().setWalk(covered.walk.toBuilder().setApproximate(true)).build()
        assertEquals(listOf(OutsideSpan(T.toDouble(), T + 400.0, Cover.OPEN)), trip("guessed", guessed).spans())
        val invalid = walk(0, 20) { setGeometry("invalid") }
        assertEquals(listOf(OutsideSpan(T.toDouble(), T + 20.0, Cover.OPEN)), trip("invalid", invalid).spans())
    }

    @Test
    fun theMinutesAndTheWaitsAreTheEngines() {
        val journey =
            trip("two", walk(0, 120), ride("A", 300, 900), walk(900, 60), ride("B", 1200, 1800))
                .waiting(
                    321.0,
                    wait(0, 180, StopCover.STOP_COVER_ROOF),
                    wait(1, 240, StopCover.STOP_COVER_UNDERGROUND).setRefugeS(100).setRefuge(false),
                )
        val outside = exposure(journey)!!
        assertEquals(321.0, outside.seconds, .01)
        assertEquals(
            mapOf(1 to StopWait(180, Cover.ROOF, null), 3 to StopWait(240, Cover.UNDER, null)),
            outside.beforeLeg,
        )
        assertEquals(OutsideSpan(T + 120.0, T + 300.0, Cover.ROOF), outside.spans[1])
    }

    @Test
    fun aWaitIndoorsIsDrawnWithTheWayThereAndBackAndAMinuteToBoard() {
        val journey =
            trip("one", walk(0, 60), ride("A", 660, 900))
                .waiting(240.0, wait(0, 600, StopCover.STOP_COVER_ROOF).setRefugeS(60).setRefuge(true))
        val outside = exposure(journey)!!
        assertEquals(StopWait(600, Cover.ROOF, 60), outside.beforeLeg[1])
        val drawn = outside.spans.drop(1).map { Triple((it.start - T).toInt(), (it.end - T).toInt(), it.cover) }
        assertEquals(
            listOf(
                Triple(60, 120, Cover.OPEN),
                Triple(120, 540, Cover.INDOOR),
                Triple(540, 600, Cover.OPEN),
                Triple(600, 660, Cover.ROOF),
            ),
            drawn,
        )
    }

    @Test
    fun nothingIsSaidThatIsNotKnown() {
        val journey = trip("one", walk(0, 60), ride("A", 660, 900))
        assertNull(journeyExposure(journey, lessOutside = true))
        val said = journey.waiting(60.0)
        assertEquals(60.0, journeyExposure(said, lessOutside = true)!!.seconds, .01)
        assertNull(journeyExposure(said, lessOutside = false))
    }

    @Test
    fun anotherTripInPlaceOfOneThatCannotBeMadeKeepsOneOutsideLess() {
        val gone = trip("gone", ride("X", 0, 600) { setCancelled(true) })
        val fastest = trip("fast", walk(0, 600), ride("A", 600, 1200))
        val closer = trip("close", walk(60, 120), ride("B", 180, 1380))
        val late = trip("late", walk(60, 60), ride("C", 120, 2000))
        fun plan(vararg outsideS: Pair<Journey, Int>) =
            offer(gone, *outsideS.map { it.first }.toTypedArray())
                .toBuilder()
                .setChoice(
                    Choice.newBuilder()
                        .addAllOffers(
                            outsideS.map { (j, s) -> Offer.newBuilder().setId(j.id).setOutsideMs(s * 1000).build() },
                        ),
                )
                .build()
        fun instead(plan: PlanResponse, lessOutside: Boolean) =
            findViableAlternative(plan, gone, T.toLong(), lessOutside = lessOutside)
        val all = plan(fastest to 600, closer to 120, late to 60)
        assertEquals(fastest, instead(all, false))
        assertEquals(closer, instead(all, true))
        assertEquals("no more than ten minutes later", fastest, instead(plan(fastest to 600, late to 60), true))
        assertEquals(
            "not known: the fastest",
            fastest,
            instead(offer(gone, fastest, closer).toBuilder().clearChoice().build(), true),
        )
    }
}
