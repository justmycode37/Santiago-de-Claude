package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.TimelineWire
import java.time.Instant
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.ChangeLevel
import kante.v1.ChangeStop
import kante.v1.Compass
import kante.v1.HeldJourney
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.Leg
import kante.v1.OtherRide
import kante.v1.OtherWalk
import kante.v1.OtherWay
import kante.v1.PlaceRef
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.QuaySide
import kante.v1.RideLeg
import kante.v1.SaidChange
import kante.v1.SideOf
import kante.v1.StationWalk
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Via
import kante.v1.WalkDoor
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kante.v1.Wheelchair
import org.junit.Assert.*
import org.junit.Test

class JourneyModelTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    @Test
    fun aMeasuredStationWalkKeepsThePlannedAllowance() {
        val change =
            SaidChange.newBuilder()
                .setLevel(ChangeLevel.CHANGE_LEVEL_OK)
                .setSpareS(30)
                .setTightOverS(90)
                .setStationWalk(StationWalk.newBuilder().setDurationS(191).setSpareS(19))
        val plan =
            trip("station", ride("a", 0, 600), walk(600, 180), ride("b", 810, 1200))
                .toBuilder()
                .setSaid(word().addChanges(change))
                .build()
        val transfer = plan.transfers().single()
        assertEquals(19, transfer.spare)
        assertFalse(transfer.missed)
        val ends = plan.laid()!!.steps[1].ends
        val way = Journey.Way.newBuilder().setStep(1).setEnds(ends).setStation(true).setWalk(walk(600, 200).walk)
        val local = plan.going(listOf(way.build())).relaid(asPlanned)
        assertEquals(10, local.transfers().single().spare)
    }

    @Test
    fun timetableUsesSwissLocalTimeEvenAtTheClockChange() {
        fun clock(iso: String) = swissTime(Instant.parse(iso).epochSecond.toInt())
        assertEquals("01:59", clock("2026-03-29T00:59:00Z"))
        assertEquals("03:00", clock("2026-03-29T01:00:00Z"))
        assertEquals("02:30", clock("2026-10-25T00:30:00Z"))
        assertEquals("02:30", clock("2026-10-25T01:30:00Z"))
        assertEquals("2027-01-01", swissDate(Instant.parse("2026-12-31T23:40:00Z").epochSecond.toInt()).toString())
    }

    @Test
    fun tightTimesNeverRoundUpAndHalfLevelsSurvive() {
        assertEquals("1 min", duration(22))
        assertEquals("1 h 05 min", duration(3900))
        assertEquals("2 h", duration(7200))
        assertEquals("55 s", exactDuration(55))
        assertEquals("1 min 29 s", exactDuration(89))
        assertEquals("1 min", exactDuration(90))
        assertEquals("1 min", exactDuration(119))
        assertEquals("-1", formatLevel(-1f))
        assertEquals("-1.5", formatLevel(-1.5f))
    }

    @Test
    fun liveDelaysRequireARealForecastAndAScheduledTime() {
        val stop =
            testCall("Bern", 2, dep = 12 * 60, arr = 120).toBuilder().setDep(T + 20 * 60 + 30).setArr(T + 160).build()
        assertNull(stop.delay(true))
        val live = stop.toBuilder().setLive(true).build()
        assertEquals(8, live.delay(true))
        assertEquals(0, live.delay(false))
        assertNull(live.toBuilder().clearAimedArr().build().delay(false))
        assertNull(live.toBuilder().setSkipped(true).build().delay(true))
        assertEquals(T + 12 * 60, live.toBuilder().clearDep().build().departure)
        assertEquals(T + 120, live.toBuilder().clearArr().build().arrival)
    }

    @Test
    fun throughTrainsPreserveJoinsButOmitSkippedStopsAndEmptyWalks() {
        val first =
            ride("A", 0, 600) {
                addIntermediate(testCall("Skip", 2, dep = 200).toBuilder().setSkipped(true))
                addIntermediate(testCall("Visible", 3, dep = 300))
            }
        val next =
            ride("B", 640, 1000) {
                setStayOnBoard(true)
                setFrom(testCall("Join", 1, dep = 640))
            }
        val last = ride("C", 1200, 1500)
        val journey = trip("one", first, next, walk(1000, 0), last)
        val parts = journey.parts()
        assertEquals(listOf(0, 3), parts.map { it.index })
        assertEquals(listOf(0, 1, 3), previewLegs(parts))
        val through = parts.first() as Part.Ride
        assertEquals(2, through.legs.size)
        assertEquals(T + 1000, through.to.arrival)
        val stops = through.intermediate()
        assertEquals(listOf("Visible", "Join"), stops.map { it.quay.stationName })
        assertEquals(T + 600, stops.last().arrival)
        assertEquals(T + 640, stops.last().departure)
        val change = journey.transfers().single()
        assertEquals(3, change.key)
        assertEquals(200, change.spare)
        val lift = walk(1000, 0) { addSteps(WalkStep.getDefaultInstance()) }
        assertEquals(listOf(0, 2, 3), trip("lift", first, next, lift, last).parts().map { it.index })
    }

    @Test
    fun onlyAStopOneStillGetsOnOrOffAtMakesATripImpossible() {
        fun stop(name: String, out: Boolean = false) =
            StopCall.newBuilder().setSkipped(out).setQuay(Quay.newBuilder().setStationName(name)).build()
        fun ride(from: StopCall, to: StopCall, stay: Boolean = false, aboard: Boolean = false) =
            Leg.newBuilder()
                .setRide(RideLeg.newBuilder().setFrom(from).setTo(to).setStayOnBoard(stay).setOnboard(aboard))
                .build()
        fun trip(vararg legs: Leg) = Journey.newBuilder().addAllLegs(legs.toList()).build()

        assertEquals("Thun", trip(ride(stop("Bern"), stop("Thun", out = true))).leftOut?.second)
        assertEquals("Bern", trip(ride(stop("Bern", out = true), stop("Thun"))).leftOut?.second)
        assertEquals(
            "on it already",
            null,
            trip(ride(stop("Bern", out = true), stop("Thun"), aboard = true)).leftOut?.second,
        )
        assertEquals(
            "where one stays on board",
            null,
            trip(
                    ride(stop("Bern"), stop("Spiez", out = true)),
                    ride(stop("Spiez", out = true), stop("Brig"), stay = true),
                )
                .leftOut
                ?.second,
        )
    }

    @Test
    fun nobodyIsToSetOutWhereTheTrainNoLongerStops() {
        val out = trip("out", ride("a", 60, 600) { setTo(to.toBuilder().setSkipped(true)) })
        assertEquals(
            JourneyCannotStartReason.LEFT_OUT,
            journeyCannotStartReason(out, out.transfers(), T.toLong()),
        )
        val other = trip("other", ride("b", 120, 700))
        assertEquals("another one is offered instead", other, findViableAlternative(offer(out, other), out, T.toLong()))
        assertNull("and never such a one", findViableAlternative(offer(out, other), other, T.toLong()))
    }

    @Test
    fun whereTheTripWasAskedToGoThrough() {
        fun at(station: String, vararg legs: Leg) =
            trip("via", *legs)
                .toBuilder()
                .addVia(Via.newBuilder().setPlace(PlaceRef.newBuilder().setId(station)).setStayS(600))
                .build()
        fun Journey.rides() = parts().filterIsInstance<Part.Ride>()
        fun StopCall.Builder.station(id: String) = setQuay(quay.toBuilder().setStationId(id))
        val first =
            ride("a", 60, 600) {
                setTo(to.toBuilder().station("st:1"))
                    .addIntermediate(testCall("Between", 2, dep = 200, arr = 190).toBuilder().station("st:2"))
            }
        val second = ride("b", 1500, 1900)
        val change = at("st:1", first, second)
        assertEquals(Stopover("To", 600), change.rides()[0].via)
        assertEquals("the stay is no time to spare", 300, change.transfers().single().spare)
        val passing = at("st:2", first, second)
        assertEquals("Between", passing.rides()[0].via!!.passing!!.quay.stationName)
        assertEquals("one stays on it", 900, passing.transfers().single().spare)
        assertTrue(at("st:9", first, second).rides().all { it.via == null })
    }

    /**
     * The engine warns of a change that is a second too short; the trip must not be "Missed" at its top and "Tight" at
     * the change.
     */
    @Test
    fun theEnginesWarningDoesNotOverruleTheTimes() {
        fun warned(room: Int) =
            trip("warned", ride("a", 0, 600), walk(600, 180), ride("b", 600 + room, 1200))
                .toBuilder()
                .addAlerts(JourneyAlert.newBuilder().setKind(AlertKind.ALERT_KIND_MISSED_CONNECTION).setLeg(1))
                .build()
                .changesSaid(stand = room >= 140)
        assertFalse(warned(140).missed)
        assertTrue(warned(100).missed)
        // Of the last change the way is not known: there it is the engine's word alone.
        fun two(last: ChangeLevel) =
            trip(
                    "two",
                    ride("a", 0, 600),
                    walk(600, 180),
                    ride("b", 740, 1200),
                    walk(1200, 60) { setApproximate(true).setDistanceM(0) },
                    ride("c", 1500, 1900),
                )
                .toBuilder()
                .addAlerts(JourneyAlert.newBuilder().setKind(AlertKind.ALERT_KIND_MISSED_CONNECTION).setLeg(1))
                .setSaid(
                    word()
                        .addChanges(SaidChange.newBuilder().setLevel(ChangeLevel.CHANGE_LEVEL_OK).setSpareS(0))
                        .addChanges(SaidChange.newBuilder().setSpareS(0).setLevel(last)),
                )
                .build()
        fun last(level: ChangeLevel) = two(level).transfers().last()
        assertTrue(last(ChangeLevel.CHANGE_LEVEL_OK).missingPath)
        assertFalse(two(ChangeLevel.CHANGE_LEVEL_OK).missed)
        assertEquals(SpareLevel.TIGHT, last(ChangeLevel.CHANGE_LEVEL_TIGHT).level())
        assertTrue(two(ChangeLevel.CHANGE_LEVEL_MISSED).missed)
    }

    @Test
    fun someSecondsTooShortAreMissedOnlyByTheEnginesWord() {
        fun late(kind: WalkKind, stands: Boolean) =
            trip(
                    "via",
                    ride("a", 0, 600),
                    walk(600, 60) { setKind(kind) },
                    walk(660, 60) {
                        setKind(if (kind == WalkKind.WALK_KIND_TO_VIA) WalkKind.WALK_KIND_FROM_VIA else kind)
                    },
                    ride("b", 700, 1200),
                )
                .changesSaid(stands, spare = -20)
                .transfers()
                .single()
        assertEquals(-20, late(WalkKind.WALK_KIND_TRANSFER, true).spare)
        assertFalse(late(WalkKind.WALK_KIND_TRANSFER, true).missed)
        assertTrue("too late for the ride on from the place", late(WalkKind.WALK_KIND_TO_VIA, false).missed)
    }

    /** 60 s are left. By way of a place one stays at, the engine holds that for enough; else not. */
    @Test
    fun aChangeIsTightFromWhereTheEngineSays() {
        fun change(tightOverS: Int, marginS: Int) =
            trip("tight", ride("a", 0, 600), walk(600, 100), ride("b", 760, 1200))
                .toBuilder()
                .setSaid(
                    word()
                        .addChanges(
                            SaidChange.newBuilder()
                                .setLevel(
                                    if (tightOverS < 100) ChangeLevel.CHANGE_LEVEL_TIGHT
                                    else ChangeLevel.CHANGE_LEVEL_OK,
                                )
                                .setSpareS(60)
                                .setTightOverS(tightOverS),
                        ),
                )
                .build()
                .transfers()
                .single()
                .level(marginS)
        assertEquals(SpareLevel.TIGHT, change(40, 0))
        assertEquals(SpareLevel.OK, change(160, 0))
        assertEquals("less than one wants for each change", SpareLevel.TIGHT, change(160, 61))
    }

    @Test
    fun arrivalAndDelayAreTheEngines() {
        val steps = trip("steps", ride("a", 0, 610), walk(610, 20))
        fun said(free: Int?) =
            steps
                .toBuilder()
                .setSaid(
                    word().setArrive(T + 610).apply { if (free != null) setFreeAt(T + free) },
                )
                .build()
        assertEquals("some steps are no walk", T + 610, said(null).shownArr)
        assertEquals(Math.floorDiv(T + 660, 60) * 60, said(610).shownArr)
        val planned = said(null)
        val way = Journey.Way.newBuilder().setStep(1).setEnds(planned.laid()!!.steps[1].ends).setStation(true)
        val longer = planned.going(listOf(way.setWalk(walk(610, 170).walk).build())).relaid(asPlanned)
        assertEquals("but a longer way as we measured it", Math.floorDiv(T + 810, 60) * 60, longer.shownArr)
        val live = ride("a", 60, 600) { setFrom(from.toBuilder().setAimedDep(T + 60).setLive(true)) }
        val known = trip("late", live)
        assertEquals("on time", 0, known.startDelay())
        assertNull("nothing said yet", known.toBuilder().clearSaid().build().startDelay())
    }

    @Test
    fun transferSubtractsEachWalkAndUsesTheOfficialTimeWhereAvailable() {
        val transfer =
            trip(
                    "one",
                    ride("A", 0, 600),
                    walk(600, 100) { setOfficialMinS(180) },
                    walk(700, 60),
                    ride("B", 750, 1200),
                )
                .transfers()
                .single()
        assertEquals(1, transfer.key)
        assertEquals(150, transfer.gap)
        assertEquals(-10, transfer.spare)
        assertEquals(180, transfer.officialSeconds)
    }

    @Test
    fun unknownPathsAndStairsNeverClaimStepFreeAccess() {
        val path = walk(0, 120) { setStepFree(true).addSteps(WalkStep.newBuilder().setText("Walk straight")) }.walk
        assertTrue(path.confirmedStepFree)
        assertFalse(path.toBuilder().clearSteps().build().confirmedStepFree)
        assertFalse(path.toBuilder().setNoStepFreeDoor(true).build().confirmedStepFree)
        assertFalse(path.toBuilder().setApproximate(true).build().confirmedStepFree)
        assertFalse(path.toBuilder().setApproxStart(1).build().confirmedStepFree)
        assertFalse(path.toBuilder().setUnmappedLevelChanges(1).build().confirmedStepFree)
        assertFalse(path.toBuilder().setStairsDown(1).build().confirmedStepFree)
        assertFalse(
            path
                .toBuilder()
                .addSteps(
                    WalkStep.newBuilder().setKind(WalkStepKind.WALK_STEP_KIND_ESCALATOR_UP),
                )
                .build()
                .confirmedStepFree,
        )
        assertFalse(path.toBuilder().setClosedM(10).build().confirmedStepFree)
    }

    @Test
    fun accessNoticeSeparatesUnknownAccessFromHelpAndKnownBarriers() {
        fun board(access: QuayAccess, onboard: Boolean = false) =
            ride("test", 180, 300) {
                setOnboard(onboard)
                setFrom(from.toBuilder().setQuay(from.quay.toBuilder().setAccess(access)))
            }
        val free = board(QuayAccess.QUAY_ACCESS_AUTONOMOUS)
        val unknown = board(QuayAccess.QUAY_ACCESS_UNSPECIFIED)
        val book = board(QuayAccess.QUAY_ACCESS_ASSISTED_ON_NOTICE)
        val assisted = board(QuayAccess.QUAY_ACCESS_ASSISTED)
        val barrier = board(QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE)
        val guessed = walk(0, 120, WalkKind.WALK_KIND_ACCESS) { setApproximate(true) }
        val stairs = walk(0, 120, WalkKind.WALK_KIND_ACCESS) { setStairsDown(3) }
        assertNull(trip("free", free).parts().accessNotice())
        assertNull(trip("riding", board(QuayAccess.QUAY_ACCESS_ASSISTED, true)).parts().accessNotice())
        assertEquals(
            AccessNotice(AccessIssue.BOARDING_UNKNOWN, "From"),
            trip("unknown", unknown).parts().accessNotice(),
        )
        assertEquals(AccessIssue.WALK_UNKNOWN, trip("guess", guessed, unknown).parts().accessNotice()?.issue)
        assertEquals(AccessIssue.BOOK, trip("book", guessed, book).parts().accessNotice()?.issue)
        assertEquals(AccessIssue.STAFF, trip("staff", assisted).parts().accessNotice()?.issue)
        assertEquals(AccessIssue.STEPS, trip("stairs", stairs, book).parts().accessNotice()?.issue)
        assertEquals(AccessIssue.INACCESSIBLE, trip("blocked", guessed, barrier).parts().accessNotice()?.issue)
        assertTrue(AccessIssue.BOARDING_UNKNOWN.uncertain)
        assertFalse(AccessIssue.BOARDING_UNKNOWN.severe)
        assertTrue(AccessIssue.STEPS.severe)
    }

    @Test
    fun aStepFreePathDoesNotConfirmAnInaccessibleDoor() {
        val lobby =
            walk(0, 90, WalkKind.WALK_KIND_ACCESS) {
                setGeometry("street").setStepFree(true)
                setStartDoor(WalkDoor.newBuilder().setWheelchair(Wheelchair.WHEELCHAIR_LIMITED))
            }
        val destination =
            walk(0, 90, WalkKind.WALK_KIND_EGRESS) {
                setGeometry("street").setStepFree(true)
                setDoor(WalkDoor.newBuilder().setWheelchair(Wheelchair.WHEELCHAIR_NO))
            }
        assertFalse(lobby.walk.confirmedStepFree)
        assertFalse(destination.walk.confirmedStepFree)
        assertEquals(AccessIssue.DOOR_LIMITED, trip("start", lobby).parts().accessNotice()?.issue)
        assertEquals(AccessIssue.DOOR_BLOCKED, trip("end", destination).parts().accessNotice()?.issue)
        assertFalse(AccessIssue.DOOR_LIMITED.severe)
        assertTrue(AccessIssue.DOOR_BLOCKED.severe)
    }

    @Test
    fun livePreviewKeepsItsPlaceOnlyWhileTheSamePathIsAvailable() {
        fun parts(start: Int, geometry: String?) =
            trip(
                    "preview",
                    ride("a", 0, start),
                    walk(start, 60) {
                        if (geometry == null) setApproximate(true).clearDistanceM() else setGeometry(geometry)
                    },
                    ride("b", 900, 1300),
                )
                .parts()
        val old = parts(300, "pathA")
        val missing = parts(330, null)
        assertEquals(listOf(0, 1, 2), previewLegs(old))
        assertEquals(listOf(0, 2), previewLegs(missing))
        assertEquals(previewPaths(old), previewPaths(parts(330, "pathA")))
        assertNotEquals(previewPaths(old), previewPaths(parts(330, "pathB")))
        assertNotEquals(previewPaths(old), previewPaths(missing))
    }

    @Test
    fun boardingCueUsesTheFirstServedStopAndNeverAnObsoleteBearing() {
        val input =
            ride("line", 0, 720) {
                    setTowards("First").setBearing(350f)
                    addIntermediate(testCall("First", 2, 100, 90))
                    addIntermediate(testCall("Second", 3, 250, 240))
                }
                .ride
        assertEquals(BoardingDirection("First", 350f), input.boardingDirection())
        assertEquals("north", compassName(350f))
        assertEquals("south-west", compassName(235f))
        val skipped =
            input.toBuilder().setIntermediate(0, input.getIntermediate(0).toBuilder().setSkipped(true)).build()
        assertEquals(BoardingDirection("Second", null), skipped.boardingDirection())
        assertNull(input.toBuilder().setCancelled(true).build().boardingDirection())
        assertNull(input.toBuilder().setOnboard(true).build().boardingDirection())
    }

    @Test
    fun throughServiceGroupsOnlyTheSameLineAndKeepsOriginalLegIndices() {
        val journey =
            trip(
                "through",
                walk(0, 45, WalkKind.WALK_KIND_ACCESS),
                ride("first", 60, 180) {
                    setHeadsign("Town")
                    addIntermediate(testCall("First", 2, 120, 110))
                },
                ride("continue", 200, 360) { setStayOnBoard(true).setHeadsign("Town") },
                ride("turn", 380, 540) {
                    setStayOnBoard(true).setHeadsign("Station")
                    addIntermediate(testCall("Last", 2, 420, 410))
                },
            )
        val part = journey.parts().filterIsInstance<Part.Ride>().single()
        val sections = part.sections()
        assertEquals(listOf(1, 3), sections.map { it.index })
        assertEquals(listOf("first", "continue"), sections.first().legs.map { it.tripId })
        assertEquals(listOf("First", "From"), sections.first().intermediate().map { it.quay.stationName })
        assertEquals(T + 180, sections.first().intermediate().last().arrival)
        assertEquals(listOf("Last"), sections.last().intermediate().map { it.quay.stationName })
        assertTrue(journey.transfers().isEmpty())
    }

    @Test
    fun alertsAreSpokenOnceAtTheCorrectStep() {
        fun warning(leg: Int, text: String, kind: AlertKind = AlertKind.ALERT_KIND_OTHER) =
            JourneyAlert.newBuilder()
                .setLeg(leg)
                .setText(text)
                .setKind(kind)
                .setSeverity(AlertSeverity.ALERT_SEVERITY_WARNING)
                .build()
        val first =
            ride("A", 60, 500) {
                setFrom(
                    testCall("Station", 1, dep = 60)
                        .toBuilder()
                        .setPlannedLabel("5")
                        .setLive(true)
                        .setAimedDep(T)
                        .apply {
                            setQuay(quay.toBuilder().setLabel("6"))
                        },
                )
            }
        val access = warning(0, "Entrance closed")
        val transfer = warning(2, "Footbridge closed")
        val other = warning(3, "No bicycle transport")
        val trip =
            trip(
                    "test",
                    walk(0, 60, WalkKind.WALK_KIND_ACCESS),
                    first,
                    walk(500, 60),
                    ride("B", 570, 800),
                )
                .toBuilder()
                .addAlerts(access)
                .addAlerts(warning(1, "Changed", AlertKind.ALERT_KIND_PLATFORM_CHANGE))
                .addAlerts(transfer)
                .addAlerts(transfer)
                .addAlerts(other)
                .addAlerts(warning(2, "Tight", AlertKind.ALERT_KIND_TIGHT_CHANGE))
                .addAlerts(warning(1, "Delayed", AlertKind.ALERT_KIND_DELAY))
                .build()
        assertEquals(transfer, trip.rowAlert(1))
        val alerts = trip.detailAlerts(trip.parts(), trip.transfers())
        assertEquals(listOf(other), alerts.top)
        assertEquals(mapOf(0 to listOf(access), 2 to listOf(transfer)), alerts.byWalk)
    }

    @Test
    fun otherWaysGroupDeparturesOnlyBetweenTheSameStops() {
        fun other(stop: String, dep: Int) =
            OtherWay.newBuilder()
                .setDep(T + dep)
                .setRide(
                    OtherRide.newBuilder().setLine(testLine()).setBoard(testCall("A", 1)).setAlight(testCall(stop, 3)),
                )
                .build()
        val first = other("B", 0)
        val later = other("B", 200)
        val other = other("C", 100)
        val foot = OtherWay.newBuilder().setWalk(OtherWalk.getDefaultInstance()).build()
        val groups = groupOtherWays(listOf(first, other, later, foot, OtherWay.getDefaultInstance()))
        assertEquals(listOf(listOf(first, later), listOf(other), listOf(foot)), groups)
    }

    @Test
    fun changeLadderKeepsFailuresWhenThereIsAChoice() {
        fun stop(name: String, spare: Int, planned: Boolean = false) =
            ChangeStop.newBuilder()
                .setAlight(testCall(name, 1))
                .setBoard(testCall(name, 2))
                .setSpareS(spare)
                .setPlanned(planned)
                .setWalkS(60)
                .build()
        val planned = stop("Here", 0, true)
        val tooLate = stop("Too late", -10)
        val other = stop("Alternative", 40)
        val ride = ride("A", 0, 100).ride.toBuilder()
        assertTrue(sharedStops(ride.addChangeStops(planned).addChangeStops(tooLate).build()).isEmpty())
        assertEquals(listOf(planned, tooLate, other), sharedStops(ride.addChangeStops(other).build()))
        val same = planned.toBuilder().setWalkS(0).build()
        assertEquals(listOf(same), sharedStops(ride.clearChangeStops().addChangeStops(same).build()))
    }

    @Test
    fun quaySideAndArriveStepsLocalizeAcrossSwissLanguages() {
        val streetSide =
            QuaySide.newBuilder()
                .setSide(Compass.COMPASS_N)
                .setOf(SideOf.SIDE_OF_ROAD)
                .setStreet("Bahnhofplatz")
                .setText("north side of Bahnhofplatz")
                .build()
        assertEquals("Côté nord de Bahnhofplatz", formatQuaySide(streetSide, "fr"))
        assertEquals("Nordseite von Bahnhofplatz", formatQuaySide(streetSide, "de"))
        assertEquals("Lato nord di Bahnhofplatz", formatQuaySide(streetSide, "it"))
        assertEquals("North side of Bahnhofplatz", formatQuaySide(streetSide, "en"))

        val tramGeneric = QuaySide.newBuilder().setText("east side of the tram tracks").build()
        assertEquals("Côté est des voies du tram", formatQuaySide(tramGeneric, "fr"))
        assertEquals("Ostseite der Tramgleise", formatQuaySide(tramGeneric, "de"))
        assertEquals("Lato est dei binari del tram", formatQuaySide(tramGeneric, "it"))

        val squarePlace =
            QuaySide.newBuilder()
                .setSide(Compass.COMPASS_W)
                .setOf(SideOf.SIDE_OF_TRAM_TRACK)
                .setStreet("Bärenplatz")
                .setText("on Bärenplatz, west side of the tram tracks")
                .build()
        assertEquals("Sur Bärenplatz, côté ouest des voies du tram", formatQuaySide(squarePlace, "fr"))
        assertEquals("Auf Bärenplatz, Westseite der Tramgleise", formatQuaySide(squarePlace, "de"))
        assertEquals("Su Bärenplatz, lato ovest dei binari del tram", formatQuaySide(squarePlace, "it"))

        assertEquals(
            "Arrivée à Voie 7, secteur A–D — Côté nord de Bahnhofplatz (niveau −1)",
            formatArriveStepText(
                "Arrive at platform 7, sector A–D — north side of Bahnhofplatz (level −1)",
                "fr",
                {
                    mapOf(
                        "Platform" to "Voie",
                        "Arrive at {1}" to "Arrivée à {1}",
                        "sector" to "secteur",
                        "Level {1}" to "Niveau {1}",
                    )[it] ?: it
                },
            ),
        )
        assertEquals("Arrivée à l’arrêt Bern, Bahnhof", formatArriveStepText("Arrive at the stop Bern, Bahnhof", "fr"))
        assertEquals("Arrivée à l’entrée principale", formatArriveStepText("Arrive at the main entrance", "fr"))
        assertEquals(
            "Ankunft beim Eingang, Neuengasse 1",
            formatArriveStepText("Arrive at the entrance, Neuengasse 1", "de"),
        )
    }

    /** The released version keeps a card with its rides as they ran, and what the engine is to be asked with. */
    @Test
    fun whatTheReleasedVersionKeptStillOpens() {
        val planned = trip("one", walk(-180, 120, WalkKind.WALK_KIND_ACCESS), ride("train", 0, 600))
        val late =
            planned.getLegs(1).ride.let { r ->
                val from = r.from.toBuilder().setDep(T + 300).setLive(true)
                r.toBuilder().setFrom(from).setTo(r.to.toBuilder().setArr(T + 900).setLive(true)).build()
            }
        val kept =
            Journey.newBuilder()
                .setDep(T + 120)
                .setArr(T + 900)
                .setSaid(word(1).setLeave(T + 120))
                .setHeld(askedOf(planned))
                .addLegs(walk(120, 120, WalkKind.WALK_KIND_ACCESS))
                .addLegs(Leg.newBuilder().setRide(late))
                .build()
        val card = kept.relaid(asPlanned)
        assertEquals(T + 300 to T + 900, card.getLegs(1).ride.let { it.from.dep to it.to.arr })
        assertEquals(kept.said, card.said)
        val asked = askedOf(card)
        assertEquals(kept.said, asked.said)
        assertEquals(listOf(T, T + 300), asked.getLegs(1).ride.let { listOf(it.dep, it.lastDep) })
        // A followed one has its plan in it too, and what was heard.
        val news = Trip.newBuilder().setTripId("train").setServiceDate(late.serviceDate).addCalls(late.from)
        val known =
            Journey.Known.newBuilder().setPlan(planned).addHeard(Journey.Heard.newBuilder().setTrip(news).setAt(1.0))
        val followed = kept.toBuilder().setKnown(known).build().relaid(asPlanned)
        assertEquals(listOf(T + 300, T + 600), followed.getLegs(1).ride.let { listOf(it.from.dep, it.to.arr) })
        assertEquals(planned.legsList, followed.plan.legsList)
    }

    private fun askedOf(journey: Journey): HeldJourney =
        asked(
                TimelineWire.ask(TimelineWire.Ask(journeys = listOf(journey.told()), whole = true))!!
                    .requests[0]
                    .question,
            )
            .single()
}
