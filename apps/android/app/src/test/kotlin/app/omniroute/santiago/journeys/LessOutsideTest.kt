package app.omniroute.santiago.journeys

import kante.v1.CoverKind
import kante.v1.Covered
import kante.v1.Floor
import kante.v1.Mode
import kante.v1.PlanRequest
import kante.v1.WalkKind
import org.junit.Assert.*
import org.junit.Test

class LessOutsideTest {
    private val shelters = parseShelters("10 0:1751r43,i,1:1o42;5 A:1:2u;985 0:1r;1000 0:1r60;1000 0:1u")

    @Test
    fun resolvesStationDeltasAndEachQuaySuffix() {
        assertEquals(Shelter(Cover.ROOF, 43), shelters["10:0:1751"])
        assertEquals(Shelter(Cover.INDOOR, null), shelters["10"])
        assertEquals(Shelter(Cover.OPEN, 42), shelters["10:1:1"])
        assertEquals(Shelter(Cover.UNDER, null), shelters["15:A:1:2"])
        assertEquals(Shelter(Cover.ROOF, 60), shelters["2000:0:1"])
        assertNull(shelters["9999"])
    }

    // Four equal eastward segments starting at 47.37, 8.5 (protocol polyline, 7 places).
    private val eastward = "_ijof[_s~baD?_pR?_pR?_pR?_pR"

    private fun cover(from: Int, to: Int, kind: CoverKind) =
        Covered.newBuilder().setKind(kind).setFrom(from).setTo(to).build()

    @Test
    fun weightsIndoorArcadeStreetAndBelowStreetByLength() {
        val leg =
            walk(0, 400) {
                setGeometry(eastward)
                addCovered(cover(0, 1, CoverKind.COVER_KIND_INDOORS))
                addCovered(cover(1, 2, CoverKind.COVER_KIND_ARCADE))
                for (level in listOf(0f, 0f, 0f, 0f, -1f)) addLevels(Floor.newBuilder().setLevel(level))
            }
        val outside = exposure(trip("walk", leg))
        assertEquals(listOf(Cover.INDOOR, Cover.ROOF, Cover.OPEN, Cover.UNDER), outside.spans.map { it.cover })
        assertEquals(200.0, outside.seconds, .01)
        assertEquals(175.0, outside.cost, .01)
    }

    @Test
    fun mergesContiguousStretchesAndFallsBackForUnmappedWalks() {
        val covered =
            walk(0, 400) {
                setGeometry(eastward)
                addCovered(cover(2, 99, CoverKind.COVER_KIND_INDOORS))
            }
        val outside = exposure(trip("valid", covered))
        assertEquals(listOf(Cover.OPEN, Cover.INDOOR), outside.spans.map { it.cover })
        assertEquals(200.0, outside.seconds, .01)
        val guessed = covered.toBuilder().setWalk(covered.walk.toBuilder().setApproximate(true)).build()
        assertEquals(400.0, exposure(trip("guessed", guessed)).seconds, .01)
        val invalid = walk(0, 20) { setGeometry("invalid") }
        assertEquals(20.0, exposure(trip("invalid", invalid)).cost, .01)
    }

    @Test
    fun standingVehicleStationWideShelterAndUnknownStops() {
        val access = walk(0, 120, WalkKind.WALK_KIND_ACCESS)
        fun waitAt(quay: String, at: Int? = null) =
            exposure(trip("one", access, ride("A", 300, 900, quay, vehicleAt = at)), shelters)
        assertEquals(StopWait(180, Cover.ROOF, null), waitAt("1000:0:1").beforeLeg[1])
        assertEquals(210.0, waitAt("1000:0:1").cost, .01)
        assertEquals(80, waitAt("1000:0:1", 200).beforeLeg[1]?.seconds)
        assertEquals(120.0, waitAt("10:0:99").seconds, .01)
        assertEquals(300.0, waitAt("unknown").cost, .01)
        assertEquals(0.0, waitAt("unknown").riskSeconds, .01)
    }

    @Test
    fun indoorRefugeIncludesTheReturnWalkAndOneMinuteToBoard() {
        fun route(dep: Int) = exposure(trip("one", walk(0, 60), ride("A", dep, 900, "2000:0:1")), shelters)
        val long = route(660)
        assertEquals(StopWait(600, Cover.ROOF, 60), long.beforeLeg[1])
        assertEquals(240.0, long.seconds, .01)
        assertEquals(210.0, long.cost, .01)
        val inside = long.spans.single { it.cover == Cover.INDOOR }
        assertEquals(420.0, inside.end - inside.start, .01)
        val short = route(200)
        assertNull(short.beforeLeg[1]?.indoorWalk)
        assertEquals(200.0, short.seconds, .01)
    }

    @Test
    fun tightTransfersCostMoreAndWaitingUndergroundWeighsLess() {
        val first = ride("A", 0, 600)
        val change = walk(600, 60)
        val tight = exposure(trip("tight", first, change, ride("B", 660, 1200, "4000:0:1")), shelters)
        assertEquals(.49 * 450, tight.riskSeconds, .01)
        assertEquals(tight.riskSeconds, tight.riskCost, .01)
        val easy = exposure(trip("easy", first, change, ride("C", 960, 1200, "3000:0:1")), shelters)
        assertEquals(.06 * 450, easy.riskSeconds, .01)
        assertEquals(.25 * easy.riskSeconds, easy.riskCost, .01)
        val train = ride("S", 660, 1200) { setLine(testLine(Mode.MODE_RAIL, "S")) }
        assertEquals(.49 * 900, exposure(trip("rail", first, change, train)).riskSeconds, .01)
    }

    @Test
    fun lessOutsideConsidersAlternativesWithinTenMinutes() {
        val previous = JourneyData.knownShelters
        try {
            JourneyData.setShelters(shelters)
            checkRankingWithKnownShelters()
        } finally {
            JourneyData.setShelters(previous)
        }
    }

    private fun checkRankingWithKnownShelters() {
        val fastest = trip("fast", walk(0, 600), ride("A", 600, 1200))
        val closer = trip("close", walk(60, 120), ride("B", 180, 1380))
        val late = trip("late", walk(60, 60), ride("C", 120, 2000))
        val plan = offer(fastest, closer, late)
        assertEquals(fastest, preferredJourney(plan))
        assertEquals(closer, preferredJourney(plan, lessOutside = true))
        assertEquals(fastest, preferredJourney(offer(fastest, late), lessOutside = true))
        val laterStart = trip("later", walk(300, 600), ride("D", 900, 1500))
        val earlierStart = trip("earlier", walk(120, 120), ride("E", 240, 1500))
        val arrive = offer(laterStart, earlierStart)
        assertEquals(laterStart, preferredJourney(arrive, arriveBy = true))
        assertEquals(earlierStart, preferredJourney(arrive, arriveBy = true, lessOutside = true))
        val warm = preparePlan(arrive, PlanRequest.newBuilder().setArriveBy(true).build(), true)
        assertEquals(listOf(earlierStart, laterStart), warm.journeysList)
    }
}
