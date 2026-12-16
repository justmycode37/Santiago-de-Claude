package app.omniroute.santiago.journeys

import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.ChangeStop
import kante.v1.JourneyAlert
import kante.v1.OtherRide
import kante.v1.OtherWalk
import kante.v1.OtherWay
import kante.v1.WalkStep
import kante.v1.WalkKind
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class JourneyModelTest {
    @Test fun timetableUsesSwissLocalTimeEvenAtTheClockChange() {
        fun clock(iso: String) = swissTime(Instant.parse(iso).epochSecond.toInt())
        assertEquals("01:59", clock("2026-03-29T00:59:00Z"))
        assertEquals("03:00", clock("2026-03-29T01:00:00Z"))
        assertEquals("02:30", clock("2026-10-25T00:30:00Z"))
        assertEquals("02:30", clock("2026-10-25T01:30:00Z"))
        assertEquals("2027-01-01", swissDate(Instant.parse("2026-12-31T23:40:00Z").epochSecond.toInt()).toString())
    }

    @Test fun tightTimesNeverRoundUpAndHalfLevelsSurvive() {
        assertEquals("< 1 min", duration(22))
        assertEquals("1 h 05 min", duration(3900))
        assertEquals("2 h", duration(7200))
        assertEquals("55 s", exactDuration(55))
        assertEquals("1 min 29 s", exactDuration(89))
        assertEquals("1 min", exactDuration(90))
        assertEquals("1 min", exactDuration(119))
        assertEquals("-1", formatLevel(-1f))
        assertEquals("-1.5", formatLevel(-1.5f))
    }

    @Test fun liveDelaysRequireARealForecastAndAScheduledTime() {
        val stop = testCall("Bern", 2, dep = 200, arr = 120).toBuilder()
            .setDep(T + 320).setArr(T + 160).build()
        assertNull(stop.delay(true))
        val live = stop.toBuilder().setLive(true).build()
        assertEquals(2, live.delay(true))
        assertEquals(1, live.delay(false))
        assertNull(live.toBuilder().clearAimedArr().build().delay(false))
        assertNull(live.toBuilder().setSkipped(true).build().delay(true))
        assertEquals(T + 200, live.toBuilder().clearDep().build().departure)
        assertEquals(T + 120, live.toBuilder().clearArr().build().arrival)
    }

    @Test fun throughTrainsPreserveJoinsButOmitSkippedStopsAndEmptyWalks() {
        val first = ride("A", 0, 600) {
            addIntermediate(testCall("Skip", 2, dep = 200).toBuilder().setSkipped(true))
            addIntermediate(testCall("Visible", 3, dep = 300))
        }
        val next = ride("B", 640, 1000) {
            setStayOnBoard(true)
            setFrom(testCall("Join", 1, dep = 640))
        }
        val last = ride("C", 1200, 1500)
        val parts = trip("one", first, next, walk(1000, 0), last).parts()
        assertEquals(listOf(0, 3), parts.map { it.index })
        assertEquals(listOf(0, 1, 3), previewLegs(parts))
        val through = parts.first() as Part.Ride
        assertEquals(2, through.legs.size)
        assertEquals(T + 1000, through.to.arrival)
        val stops = through.intermediate()
        assertEquals(listOf("Visible", "Join"), stops.map { it.quay.stationName })
        assertEquals(T + 600, stops.last().arrival)
        assertEquals(T + 640, stops.last().departure)
        val change = transfers(parts).single()
        assertEquals(3, change.key)
        assertEquals(200, change.spare)
        val lift = walk(1000, 0) { addSteps(WalkStep.getDefaultInstance()) }
        assertEquals(listOf(0, 2, 3), trip("lift", first, next, lift, last).parts().map { it.index })
    }

    @Test fun transferSubtractsEachWalkAndUsesTheOfficialTimeWhereAvailable() {
        val parts = trip("one", ride("A", 0, 600),
            walk(600, 100) { setOfficialMinS(180) }, walk(700, 60), ride("B", 750, 1200)).parts()
        val transfer = transfers(parts).single()
        assertEquals(1, transfer.key)
        assertEquals(150, transfer.gap)
        assertEquals(-10, transfer.spare)
        assertEquals(180, transfer.officialSeconds)
    }

    @Test fun unknownPathsAndStairsNeverClaimStepFreeAccess() {
        val path = walk(0, 120) { setStepFree(true) }.walk
        assertTrue(path.confirmedStepFree)
        assertFalse(path.toBuilder().setNoStepFreeDoor(true).build().confirmedStepFree)
        assertFalse(path.toBuilder().setApproximate(true).build().confirmedStepFree)
        assertFalse(path.toBuilder().setApproxStart(1).build().confirmedStepFree)
        assertFalse(path.toBuilder().setUnmappedLevelChanges(1).build().confirmedStepFree)
        assertFalse(path.toBuilder().setStairsDown(1).build().confirmedStepFree)
    }

    @Test fun alertsAreSpokenOnceAtTheCorrectStep() {
        fun warning(leg: Int, text: String, kind: AlertKind = AlertKind.ALERT_KIND_OTHER) =
            JourneyAlert.newBuilder().setLeg(leg).setText(text).setKind(kind)
                .setSeverity(AlertSeverity.ALERT_SEVERITY_WARNING).build()
        val first = ride("A", 60, 500) {
            setFrom(testCall("Station", 1, dep = 60).toBuilder().setPlannedLabel("5")
                .setLive(true).setAimedDep(T))
        }
        val access = warning(0, "Entrance closed")
        val transfer = warning(2, "Footbridge closed")
        val other = warning(3, "No bicycle transport")
        val trip = trip("test", walk(0, 60, WalkKind.WALK_KIND_ACCESS), first, walk(500, 60),
            ride("B", 570, 800)).toBuilder()
            .addAlerts(access).addAlerts(warning(1, "Changed", AlertKind.ALERT_KIND_PLATFORM_CHANGE))
            .addAlerts(transfer).addAlerts(transfer).addAlerts(other)
            .addAlerts(warning(2, "Tight", AlertKind.ALERT_KIND_TIGHT_CHANGE))
            .addAlerts(warning(1, "Delayed", AlertKind.ALERT_KIND_DELAY)).build()
        assertEquals(transfer, trip.rowAlert(1))
        val alerts = trip.detailAlerts(trip.parts(), transfers(trip.parts()))
        assertEquals(listOf(other), alerts.top)
        assertEquals(mapOf(0 to listOf(access), 2 to listOf(transfer)), alerts.byWalk)
    }

    @Test fun otherWaysGroupDeparturesOnlyBetweenTheSameStops() {
        fun other(stop: String, dep: Int) = OtherWay.newBuilder().setDep(T + dep)
            .setRide(OtherRide.newBuilder().setLine(testLine()).setBoard(testCall("A", 1))
                .setAlight(testCall(stop, 3))).build()
        val first = other("B", 0)
        val later = other("B", 200)
        val other = other("C", 100)
        val foot = OtherWay.newBuilder().setWalk(OtherWalk.getDefaultInstance()).build()
        val groups = groupOtherWays(listOf(first, other, later, foot, OtherWay.getDefaultInstance()))
        assertEquals(listOf(listOf(first, later), listOf(other), listOf(foot)), groups)
    }

    @Test fun changeLadderKeepsFailuresWhenThereIsAChoice() {
        fun stop(name: String, spare: Int, planned: Boolean = false) =
            ChangeStop.newBuilder().setAlight(testCall(name, 1)).setBoard(testCall(name, 2))
                .setSpareS(spare).setPlanned(planned).setWalkS(60).build()
        val planned = stop("Here", 0, true)
        val tooLate = stop("Too late", -10)
        val other = stop("Alternative", 40)
        val ride = ride("A", 0, 100).ride.toBuilder()
        assertTrue(sharedStops(ride.addChangeStops(planned).addChangeStops(tooLate).build()).isEmpty())
        assertEquals(listOf(planned, tooLate, other), sharedStops(ride.addChangeStops(other).build()))
        val same = planned.toBuilder().setWalkS(0).build()
        assertEquals(listOf(same), sharedStops(ride.clearChangeStops().addChangeStops(same).build()))
    }
}
