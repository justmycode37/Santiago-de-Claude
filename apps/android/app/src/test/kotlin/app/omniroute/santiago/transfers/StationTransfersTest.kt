package app.omniroute.santiago.transfers

import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.asHeld
import app.omniroute.santiago.journeys.changesSaid
import app.omniroute.santiago.journeys.confirmedStepFree
import app.omniroute.santiago.journeys.hasStairs
import app.omniroute.santiago.journeys.missed
import app.omniroute.santiago.journeys.offer
import app.omniroute.santiago.journeys.parts
import app.omniroute.santiago.journeys.preferredJourney
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.transfers
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.decodePath
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationFixture
import app.omniroute.santiago.stations.StationPoint
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationScript
import app.omniroute.santiago.stations.StationViewState
import app.omniroute.santiago.stations.open
import java.io.IOException
import java.time.Instant
import kante.v1.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Real StationRouter on the station used in the web and native router tests. */
class StationTransfersTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    private val model = StationScript.model(StationFixture.SCRIPT)
    private val plain = PlanOptions.getDefaultInstance()
    private val stepFree = PlanOptions.newBuilder().setStairs(Stairs.STAIRS_NEVER).setTransferMarginS(60).build()
    private val rail = "0000001"
    private val bus = "0000002"
    private val keys = mapOf(rail to model.key, bus to model.key)
    private val stations = StationTransfers(keys) { model }

    private fun point(node: Int): Coord {
        val (lat, lon) = model.toLatLng(model.graph.nodes[node].xy)
        return coord(lat, lon)
    }

    private fun quay(label: String, id: String = rail, sector: String = ""): Quay =
        Quay.newBuilder()
            .setLabel(label)
            .setId("$id-$label")
            .setStationId(id)
            .setStationName("Sample station")
            .setSectors(sector)
            .setPos(
                point(
                    when (label) {
                        "3" -> 7
                        "A" -> 1
                        else -> 10
                    },
                ),
            )
            .build()

    private fun Quay.end() = WalkPoint.newBuilder().setName(stationName).setQuay(this).setPos(pos)

    private fun arrival(at: Quay) = ride("first", 0, 300) { setTo(to.toBuilder().setQuay(at)) }

    private fun departure(at: Quay, gap: Int = 300) =
        ride("second", 300 + gap, 1200) { setFrom(from.toBuilder().setQuay(at)) }

    private fun change(
        a: Quay = quay("3"),
        b: Quay = quay("1"),
        gap: Int = 300,
        seconds: Int = 12,
        /** What the engine says of it: it can be made as planned. */
        stands: Boolean = true,
    ): Journey =
        trip(
                "change",
                arrival(a),
                walk(300, seconds) {
                    setFrom(a.end())
                        .setTo(b.end())
                        .setOfficialMinS(90)
                        .setApproximate(true)
                        .setApproxStart(1)
                        .setGeometry("old")
                        .setClosedM(2)
                        .setStepFree(true)
                        .setStairsUp(21)
                        .addSteps(WalkStep.newBuilder().setText("Old directions"))
                        .addCovered(Covered.newBuilder().setFrom(0).setTo(17))
                },
                departure(b, gap),
            )
            .changesSaid(stands)

    @Test
    fun onlySurveyedEdgesPinTheWalkAlongThePlatform() = runBlocking {
        val atEnd = quay("3").toBuilder().setPos(point(15))
        suspend fun start() =
            decodePath(stations.refine(change(a = atEnd.build()), plain).getLegs(1).walk.geometry).first()
        assertEquals(point(7), start())
        atEnd.setPrecision(QuayPrecision.QUAY_PRECISION_EDGE)
        assertEquals(point(15), start())
        atEnd.setPos(point(7))
        assertEquals(point(7), start())
    }

    /** The 3D view and the timed walk of a journey go to the same spot. */
    @Test
    fun the3dWalkEndsWhereTheTimedWalkDoes() = runBlocking {
        fun start(e: StationRouter.Route) =
            e.points.first().let { p -> model.toLatLng(p.xy).let { coord(it.first, it.second) } }
        val quay = quay("3").toBuilder().setPos(point(15))
        suspend fun starts(): Pair<Coord, Coord> {
            val from = quay.build()
            val a = StationViewState.endpoint(model, from.stationPoint()!!, withUic = true)
            val b = StationViewState.endpoint(model, quay("1").stationPoint()!!, withUic = true)
            val walk = stations.refine(change(a = from), plain).getLegs(1).walk
            return start(model.rules.route(a, b, StationRouter.Prefs(day = "2026-12-16"))!!) to
                decodePath(walk.geometry).first()
        }
        // Only the platform's name is certain: the train can stand anywhere at it.
        for (precision in
            listOf(
                QuayPrecision.QUAY_PRECISION_EDGE_AT_STATION,
                QuayPrecision.QUAY_PRECISION_STATION,
                QuayPrecision.QUAY_PRECISION_UNSPECIFIED,
            )) {
            quay.setPrecision(precision)
            assertEquals(StationPoint.Platform("3", rail), quay.build().stationPoint())
            val (view, timed) = starts()
            assertTrue(view.withinMetres(timed, .2) && view.withinMetres(point(7), .2))
        }
        quay.setPrecision(QuayPrecision.QUAY_PRECISION_EDGE)
        val (view, timed) = starts()
        assertTrue(view.withinMetres(timed, .2) && view.withinMetres(point(15), .2))
        // Somebody who picks a sector does not mean that spot any more.
        val stop = quay.build().stationPoint() as StationPoint.Platform
        assertTrue(stop.spot != null && stop.inSector("B").spot == null)
    }

    /** Platform 3 is not in this model, and lies 15 m from the last way that is. */
    @Test
    fun aPlatformMissingFromTheModelIsReachedByStreet() = runBlocking {
        val without = model.copy(stops = model.stops.filter { it.ref != "3" }).open()
        fun at(x: Double) =
            without.toLatLng(app.omniroute.santiago.stations.XY(x, -14.0)).let { coord(it.first, it.second) }
        fun platform(x: Double, precision: QuayPrecision = QuayPrecision.QUAY_PRECISION_EDGE) =
            quay("3").toBuilder().setPos(at(x)).setPrecision(precision).setLevel(0f).build()
        val asked = mutableListOf<WalkRequest>()
        fun street(q: WalkRequest, level: Float): Walk {
            asked += q
            val (from, to) = listOf(q.from, q.to).map { if (it.hasQuay()) platform(-55.0).end().build() else it.end() }
            return Walk.newBuilder()
                .setFrom(from)
                .setTo(to)
                .setGeometry(encodePath(listOf(from.pos, to.pos)))
                .addAllLevels(List(2) { Floor.newBuilder().setLevel(level).build() })
                .setNetwork(Range.newBuilder().setTo(1))
                .setDistanceM(15)
                .setDurationS(12)
                .setStepFree(true)
                .addSteps(
                    WalkStep.newBuilder()
                        .setKind(WalkStepKind.WALK_STEP_KIND_DEPART)
                        .setText("Follow the platform")
                        .setTo(1)
                        .setDistM(15)
                        .setDurS(12),
                )
                .addSteps(WalkStep.newBuilder().setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE).setFrom(1).setTo(1))
                .build()
        }
        suspend fun walk(j: Journey, live: Boolean = false, level: Float = 0f) =
            StationTransfers(keys, StreetRequests(live) { street(it, level) }) { without }
                .refine(j, plain)
                .getLegs(1)
                .walk

        val far = change(a = platform(-55.0))
        val from = walk(far)
        val line = decodePath(from.geometry)
        assertEquals(listOf(at(-55.0), at(-40.0)), line.take(2))
        assertEquals(point(10), line.last())
        assertEquals("Follow the platform", from.getSteps(0).text)
        assertEquals(1, from.stepsList.count { it.kind == WalkStepKind.WALK_STEP_KIND_ARRIVE })
        assertEquals(from.levelsCount, line.size)
        val query = asked.single()
        assertEquals("$rail-3" to at(-40.0), query.from.quay to query.to.pos)
        assertTrue(query.to.exact)

        val to = walk(change(a = quay("1"), b = platform(-55.0)))
        assertEquals(listOf(at(-40.0), at(-55.0)), decodePath(to.geometry).takeLast(2))
        assertEquals(line.lastIndex, to.stepsList.last().to)
        assertEquals(from.durationS.toDouble(), to.durationS.toDouble(), 3.0)

        // Right beside a way nothing has to be asked.
        asked.clear()
        val near = walk(change(a = platform(-41.0)))
        assertTrue(asked.isEmpty() && near.durationS < from.durationS && near.durationS > 12)

        // The engine's walk stands where the way there is not proven.
        val old = far.getLegs(1).walk
        assertEquals("another floor", old, walk(far, level = -1f))
        assertEquals("not asked for on the way", old, walk(far, live = true))
        val offline = StationTransfers(keys, StreetRequests(false) { throw IOException() }) { without }
        assertEquals(old, offline.refine(far, plain).getLegs(1).walk)
        val vague = change(a = platform(-55.0, QuayPrecision.QUAY_PRECISION_EDGE_AT_STATION))
        assertEquals("only its name is known", vague.getLegs(1).walk, walk(vague))
    }

    private fun PlaceRef.end() = WalkPoint.newBuilder().setPos(pos).build()

    /** The survey counts Löwenstrasse's platforms at Zürich HB as floor −5. The signs and the engine say −4. */
    @Test
    fun aMeasuredWalkHasTheFloorsOfTheSigns() {
        val folder = java.io.File("../../../data/stations3d")
        val zurich =
            StationScript.model(
                java.io.File(folder, "zurich.js").readText(),
                "zurich",
                java.io.File(folder, "zurich.solid.js").readText(),
            )
        fun platform(ref: String) = StationRouter.Endpoint.Stop(StationRouter.StopRef("8503000", ref))
        val route = zurich.rules.route(platform("31"), platform("7"), StationRouter.Prefs(day = "2026-12-16"))!!
        assertEquals(-5.0, route.points.first().level, 0.0)
        val walk = stationWalk(zurich, route)!!
        assertEquals(-4f to 0f, walk.getLevels(0).level to walk.levelsList.last().level)
        assertEquals(-4f, walk.stepsList.first { it.level != it.toLevel }.level)
        assertEquals(-4f, walk.levelsList.minOf { it.level })
    }

    @Test
    fun aStayAtTheStationLeavesLessTimeForTheWalk() = runBlocking {
        val original = change(gap = 300)
        val limits = SaidChange.newBuilder().setStayS(260).setSpareS(28).setTightOverS(-80).setMissedOverS(40)
        val input = original.toBuilder().setSaid(original.said.toBuilder().setChanges(0, limits)).build()
        val refined = stations.refine(input, plain)
        assertEquals(-10, refined.getLegs(1).walk.slackS)
        assertTrue(refined.missed)
        assertEquals(AlertKind.ALERT_KIND_MISSED_CONNECTION, refined.alertsList.single().kind)
    }

    @Test
    fun changeUsesMeasuredPathAndKeptTimetable() = runBlocking {
        val input = change()
        val result = stations.refine(input, plain)
        val w = result.getLegs(1).walk
        assertEquals(50, w.durationS)
        assertEquals(T + 300, w.dep)
        assertEquals(T + 350, w.arr)
        assertEquals(250, w.slackS)
        assertEquals(90, w.officialMinS)
        assertEquals(50, result.walkS)
        assertEquals(w.distanceM, result.walkM)
        assertEquals(input.durationS, result.durationS)
        assertEquals(input.getLegs(0), result.getLegs(0))
        assertEquals(input.getLegs(2), result.getLegs(2))
        assertEquals(input.id, result.id)
        val vertices = decodePath(w.geometry)
        assertEquals(listOf(7, 4, 5, 6, 10).map(::point), vertices)
        assertEquals(listOf(0f, -1f, -1f, -1f, 0f), w.levelsList.map { it.level })
        assertEquals(vertices.lastIndex, w.network.to)
        assertTrue(w.stepsList.all { it.from in vertices.indices && it.to in it.from..vertices.lastIndex })
        assertEquals(WalkStepKind.WALK_STEP_KIND_STAIRS_DOWN, w.getSteps(0).kind)
        assertTrue(w.hasStairs)
        assertFalse(w.confirmedStepFree)
        assertEquals(0, w.stairsUp) // The model supplies no count of individual steps.
        assertEquals(5, w.climbM)
        assertEquals(5, w.descentM)
        assertFalse(w.approximate || w.hasApproxStart() || w.hasApproxEnd())
        assertEquals(0, w.coveredCount)
        assertEquals(0, w.closedM)
        assertSame(result, stations.refine(result, plain))
        // Asked of the engine again, it is asked with its own walk: the measured one never leaves the phone.
        assertFalse(input.hasHeld())
        val asked = result.asHeld(emptyMap()).getLegs(1).walk
        assertNotEquals(asked.durationS, result.getLegs(1).walk.durationS)
        assertEquals(input.getLegs(1).walk.let { it.durationS to it.distanceM }, asked.durationS to asked.distanceM)
    }

    /** docs/journeys.md, "Tight or missed": the measured walk takes 50 s. */
    @Test
    fun someSecondsTooShortOnlyByTheMeasuredWalkIsTight() = runBlocking {
        fun Journey.change() = transfers().single()
        fun Journey.kinds() = alertsList.map { it.kind }
        fun said(stands: Boolean) = change(gap = 40, seconds = 35, stands = stands)
        val tight = stations.refine(said(stands = true), plain)
        assertEquals(-10, tight.change().spare)
        assertFalse(tight.change().missed)
        assertEquals(listOf(AlertKind.ALERT_KIND_TIGHT_CHANGE), tight.kinds())
        assertSame("known the next time as well", tight, stations.refine(tight, plain))
        // The engine says that it does not stand, as with another platform than planned
        val late = stations.refine(said(stands = false), plain)
        assertTrue(late.change().missed)
        assertEquals(listOf(AlertKind.ALERT_KIND_MISSED_CONNECTION), late.kinds())
        // The engine has no walk here at all
        val none = said(stands = false).toBuilder().removeLegs(1).build()
        assertTrue(stations.refine(none, plain).change().missed)
    }

    @Test
    fun stepFreeRetimesTheLiftAndSeparatesActualFromRequestedMargin() = runBlocking {
        val result = stations.refine(change(gap = 142), stepFree)
        val w = result.getLegs(1).walk
        assertEquals(102, w.durationS)
        assertTrue(w.confirmedStepFree)
        assertEquals(1, w.lifts)
        assertEquals(WalkStepKind.WALK_STEP_KIND_LIFT, w.getSteps(0).kind)
        assertEquals(WalkStepKind.WALK_STEP_KIND_RAMP_UP, w.getSteps(2).kind)
        assertEquals("Take the lift down to the underpass", w.getSteps(0).text)
        val line = decodePath(w.geometry)
        assertEquals(line.first(), line[1]) // same XY, distinct floors
        assertEquals(-1f, w.getLevels(1).level)
        assertEquals(-.5f, w.getLevels(5).level)
        assertEquals(40, result.transfers().single().spare)
        assertEquals(-20, w.slackS)
        assertFalse(result.missed)
        assertEquals(AlertKind.ALERT_KIND_TIGHT_CHANGE, result.alertsList.single().kind)
        assertEquals(0, w.descentM) // in the lift
    }

    @Test
    fun unsupportedWheelchairPathNeverReplacesTheEngineWalk() = runBlocking {
        // In the fixture the only route without steps has a slope marked too steep.
        val input = change()
        val options = stepFree.toBuilder().setWheelchair(true).build()
        val result = stations.refine(input, options)
        assertEquals(input.legsList, result.legsList)
        val warning = result.alertsList.single()
        assertEquals(AlertSeverity.ALERT_SEVERITY_WARNING, warning.severity)
        assertTrue(warning.text.contains("No wheelchair route confirmed"))
        assertSame(result, stations.refine(result, options))
    }

    @Test
    fun aClosedStopKeepsTheEnginePathWithTheStationNotice() = runBlocking {
        val closed =
            model
                .copy(
                    stops =
                        model.stops.map {
                            if (it.ref == "3")
                                it.copy(closed = Station3D.Closure(until = "2028-01-01", note = "Platform 3 is closed"))
                            else it
                        },
                )
                .open()
        val original = change()
        val result = StationTransfers(keys) { closed }.refine(original, plain)
        assertEquals(original.legsList, result.legsList)
        assertTrue(result.alertsList.single().text.contains("Platform 3 is closed"))
    }

    @Test
    fun delayedArrivalChangesUnmodelledMarginsAndKeepsEngineDirections() = runBlocking {
        val old =
            change()
                .toBuilder()
                .setLegs(
                    0,
                    ride("first", 0, 620) {
                        setTo(to.toBuilder().setQuay(quay("3")))
                    },
                )
                .build()
        val router =
            StationTransfers(emptyMap()) {
                fail("no asset should be opened")
                null
            }
        val result = router.refine(old, stepFree)
        val w = result.getLegs(1).walk
        assertEquals(old.getLegs(1).walk.stepsList, w.stepsList)
        assertEquals(T + 620, w.dep)
        assertEquals(T + 632, w.arr)
        assertEquals(-92, w.slackS)
        assertTrue(result.missed)
        assertSame(result, router.refine(result, stepFree))
    }

    @Test
    fun preferCatchableJourneyAfterLongerLiftWalk() = runBlocking {
        val missed = change(gap = 75, seconds = 140, stands = false)
        val other = trip("other", ride("direct", 30, 1420))
        val choice = Choice.newBuilder().setBest(missed.id)
        val input = offer(missed, other).toBuilder().setChoice(choice).setEarlier("back").setLater("next").build()
        val rows = stations.refine(input, stepFree)
        assertTrue(rows.getJourneys(0).missed)
        assertEquals(-27, rows.getJourneys(0).transfers().single().spare)
        assertEquals(other, preferredJourney(rows))
        assertEquals("back" to "next", rows.earlier to rows.later)
    }

    @Test
    fun alertRefreshDoesNotRemoveUnrelatedAdvisories() = runBlocking {
        fun alert(kind: AlertKind, text: String) = JourneyAlert.newBuilder().setKind(kind).setText(text).setLeg(1)
        val original =
            change()
                .toBuilder()
                .addAlerts(alert(AlertKind.ALERT_KIND_OTHER, "Check the station notice"))
                .addAlerts(
                    alert(
                        AlertKind.ALERT_KIND_OTHER,
                        "Walking time for the change at Bern is estimated (path not mapped)",
                    ),
                )
                .addAlerts(alert(AlertKind.ALERT_KIND_MISSED_CONNECTION, "Missed"))
                .addAlerts(alert(AlertKind.ALERT_KIND_TIGHT_CHANGE, "Tight"))
                .addAlerts(alert(AlertKind.ALERT_KIND_DELAY, "Late").setLeg(0))
                .build()
        val result = stations.refine(original, plain)
        assertEquals(listOf("Check the station notice", "Late"), result.alertsList.map { it.text })
    }

    @Test
    fun actualTimeChangesWithLivePlatformAndDeparture() = runBlocking {
        val first = stations.refine(change(gap = 35, seconds = 100, stands = false), plain)
        assertTrue(first.missed)
        val different = first.toBuilder().setLegs(2, departure(quay("A", bus), 500)).build()
        val result = stations.refine(different, plain)
        val path = result.getLegs(1).walk
        assertEquals("A", path.to.quay.label)
        assertEquals(bus, path.to.quay.stationId)
        assertNotEquals(first.getLegs(1).walk.geometry, path.geometry)
        assertFalse(path.hasOfficialMinS())
        assertEquals("Bay A", path.stepsList.last().text)
        assertEquals(500 - path.durationS, path.slackS)
        assertFalse(result.missed)
    }

    @Test
    fun unachievableStepFreeMoveDoesNotOfferStairsOrOldPlatform() = runBlocking {
        val first = stations.refine(change(), stepFree)
        // The fixture's bay A only has a staircase down from the station square.
        val different = first.toBuilder().setLegs(2, departure(quay("A", bus), 500)).build()
        val result = stations.refine(different, stepFree)
        assertTrue(result.getLegs(1).walk.directionsUnavailable)
        assertEquals(PLATFORM_CHANGED, result.alertsList.single().text)
    }

    @Test
    fun aSectorChangeExpiresDirectionsWithoutClaimingAnotherPlatform() = runBlocking {
        val first = change(b = quay("X", "9999999", "B"))
        val shifted = first.toBuilder().setLegs(2, departure(quay("X", "9999999", "C"))).build()
        val result = stations.refine(shifted, plain)
        assertTrue(result.getLegs(1).walk.directionsUnavailable)
        assertFalse(result.alertsList.any { it.text == PLATFORM_CHANGED })
    }

    @Test
    fun aMoveToThePlatformOfTheOtherRideLeavesNothingToWalk() = runBlocking {
        val asked = mutableListOf<WalkRequest>()
        val transfers =
            StationTransfers(emptyMap(), StreetRequests(liveOnly = true) { asked.add(it).let { error("offline") } }) {
                null
            }
        fun edge(label: String) =
            quay(label, "9999999").toBuilder().setPrecision(QuayPrecision.QUAY_PRECISION_EDGE).build()
        val first = change(edge("3"), edge("1"))
        val met = first.toBuilder().setLegs(0, arrival(edge("1"))).build()
        val result = transfers.refine(met, plain)
        val w = result.getLegs(1).walk
        assertEquals(listOf(0, 0, 0), listOf(w.durationS, w.distanceM, w.stepsCount))
        assertFalse(w.directionsUnavailable)
        assertEquals(edge("1"), w.from.quay)
        assertTrue(result.alertsList.isEmpty())
        assertEquals(300, result.transfers().single().spare)
        assertSame(result, transfers.refine(result, plain))
        assertTrue("nothing is routed for it", asked.isEmpty())
        // Two platforms known by their station's place alone are not one.
        val coarse = quay("2", "9999999").toBuilder().setPrecision(QuayPrecision.QUAY_PRECISION_STATION).build()
        val apart = first.toBuilder().setLegs(0, arrival(coarse)).build()
        assertTrue(transfers.refine(apart, plain).getLegs(1).walk.directionsUnavailable)
        // Where the engine had no walk, none is put in.
        val planned = departure(edge("1")).ride
        val moved = planned.toBuilder().setFrom(planned.from.toBuilder().setPlannedLabel("3"))
        val direct = trip("no-walk", arrival(edge("1")), Leg.newBuilder().setRide(moved).build())
        assertSame(direct, transfers.refine(direct, plain))
    }

    @Test
    fun liveMoveOffTheGraphCannotRetainOldDirections() = runBlocking {
        val first = stations.refine(change(), plain)
        val shifted = first.toBuilder().setLegs(2, departure(quay("X", "9999999"))).build()
        val result = stations.refine(shifted, plain)
        val path = result.getLegs(1).walk
        assertEquals("X", path.to.quay.label)
        assertTrue(path.directionsUnavailable)
        assertFalse(path.stepFree || path.hasSlackS() || path.hasOfficialMinS() || path.hasNetwork())
        assertEquals(0, path.levelsCount)
        assertEquals(PLATFORM_CHANGED, result.alertsList.single().text)
        assertTrue(result.transfers().single().missingPath)
        assertSame(result, stations.refine(result, plain))
        val restored = stations.refine(result.toBuilder().setLegs(2, departure(quay("1"))).build(), plain)
        assertEquals(
            first,
            restored
                .toBuilder()
                .setLegs(
                    1,
                    restored.getLegs(1).toBuilder().setWalk(restored.getLegs(1).walk.toBuilder().setOfficialMinS(90)),
                )
                .build(),
        )
    }

    @Test
    fun sameGraphSupportsRailToBusButNeverSimilarNamesElsewhere() = runBlocking {
        val result = stations.refine(change(b = quay("A", bus)), plain)
        assertEquals("Bay A", result.getLegs(1).walk.stepsList.last().text)
        val foreign = change(b = quay("A", "9999999"))
        assertSame(foreign, stations.refine(foreign, plain))
        val wrongUic = change(b = quay("A", rail))
        assertSame(wrongUic, stations.refine(wrongUic, plain))
    }

    @Test
    fun viewerReceivesEachBoardingPointsOwnUicAndSector() {
        val train = quay("1", rail, "B")
        val other = quay("A", bus)
        assertEquals(StationPoint.Platform("1", rail, "B"), train.stationPoint())
        assertEquals(StationPoint.Platform("A", bus, null), other.stationPoint())
        assertTrue(model.hasEndpoint(train))
        assertTrue(model.hasEndpoint(other))
        assertFalse(model.hasEndpoint(quay("A", rail)))
        assertFalse(model.hasEndpoint(quay("A", "9999999")))
        assertFalse(model.hasEndpoint(quay("ZZ", bus)))
    }

    @Test
    fun unnumberedBayNeedsAnUnambiguousTimetablePointOnTheRightFloor() = runBlocking {
        val measured = model.stops.single { it.ref == "A" }.let { it.copy(ref = "", at = it.xy) }
        val stops = model.stops.filterNot { it.ref == "A" } + measured
        val unnumbered = model.copy(stops = stops).open()
        val router = StationTransfers(keys) { unnumbered }
        val bay =
            quay("", bus)
                .toBuilder()
                .setPos(point(1))
                .setLevel(0f)
                .setPrecision(QuayPrecision.QUAY_PRECISION_EDGE)
                .build()
        assertTrue(unnumbered.hasEndpoint(bay))
        assertEquals(0.0, (bay.stationPoint() as StationPoint.Coordinate).number)
        val noFloor = bay.toBuilder().clearLevel().build().stationPoint() as StationPoint.Coordinate
        assertNull(noFloor.number)
        assertEquals(bus, noFloor.uic)
        assertEquals(bay.stationName, noFloor.label)
        assertNull(bay.toBuilder().setPrecision(QuayPrecision.QUAY_PRECISION_STATION).build().stationPoint())
        val input = change(b = bay)
        val result = router.refine(input, plain)
        val w = result.getLegs(1).walk
        assertTrue(w.durationS > 12 && !w.approximate)
        assertEquals(point(1), decodePath(w.geometry).last())
        assertEquals(bay, w.to.quay)
        assertSame(result, router.refine(result, plain))
        for (unknown in
            listOf(
                bay.toBuilder().setLevel(1f),
                bay.toBuilder().setPos(point(0)),
                bay.toBuilder().setPrecision(QuayPrecision.QUAY_PRECISION_STATION),
                bay.toBuilder().setStationId(rail),
            )) {
            val old = change(b = unknown.build())
            assertSame(old, router.refine(old, plain))
        }
        val ambiguous = unnumbered.copy(stops = stops + measured.copy(node = 0)).open()
        assertFalse(ambiguous.hasEndpoint(bay))
        assertSame(input, StationTransfers(keys) { ambiguous }.refine(input, plain))
        val relocation = result.toBuilder().setLegs(2, departure(bay.toBuilder().setPos(point(0)).build())).build()
        val moved = router.refine(relocation, plain)
        assertTrue(moved.getLegs(1).walk.directionsUnavailable)
        assertEquals(point(0), moved.getLegs(1).walk.to.pos)
    }

    @Test
    fun actualSectorChangesDurationAndDirection() = runBlocking {
        val b = stations.refine(change(b = quay("1", sector = "B")), plain)
        val c = stations.refine(change(b = quay("1", sector = "C")), plain)
        assertEquals(57, b.walkS)
        assertEquals(73, c.walkS)
        assertEquals("Platform 1, sector C", c.getLegs(1).walk.stepsList.last().text)
    }

    @Test
    fun changingSectorsOnTheSamePlatformCanStillRequireAWalk() = runBlocking {
        val start = quay("1", sector = "A")
        val end = quay("1", sector = "C")
        val result = stations.refine(change(start, end, gap = 30, seconds = 100, stands = false), plain)
        val w = result.getLegs(1).walk
        assertEquals(80, w.distanceM)
        assertTrue(result.missed)
        assertFalse(w.hasStairs)
        assertEquals("Platform 1, sector C", w.stepsList.last().text)
    }

    @Test
    fun walkNotesSayWhenAPlatformSectorIsNotKnown() = runBlocking {
        val unknown = stations.refine(change(b = quay("1", sector = "Z")), plain)
        assertTrue(unknown.alertsList.any { "exact platform sector" in it.text })
        val assumed = stations.refine(change(a = quay("1"), b = quay("3")), plain)
        assertTrue(assumed.alertsList.any { "measured from" in it.text && "sector" in it.text })
        assertSame(assumed, stations.refine(assumed, plain))
    }

    @Test
    fun anOmittedPlatformTransferIsInsertedWithoutDroppingOrMisplacingAlerts() = runBlocking {
        val input =
            trip("no-walk", arrival(quay("3")), departure(quay("1")))
                .toBuilder()
                .addAlerts(JourneyAlert.newBuilder().setLeg(1).setKind(AlertKind.ALERT_KIND_DELAY).setText("Late"))
                .build()
        val output = stations.refine(input, plain)
        assertEquals(3, output.legsCount)
        assertEquals(2, output.alertsList.single().leg)
        assertEquals(50, output.getLegs(1).walk.durationS)
        assertSame(output, stations.refine(output, plain))
        val through =
            input
                .toBuilder()
                .setLegs(
                    1,
                    Leg.newBuilder().setRide(input.getLegs(1).ride.toBuilder().setStayOnBoard(true)),
                )
                .build()
        assertSame(through, stations.refine(through, plain))
    }

    @Test
    fun activeTrackingPreservesIndicesAndAlreadyWalkedLegs() = runBlocking {
        val direct = trip("no-walk", arrival(quay("3")), departure(quay("1")))
        assertSame(direct, stations.refine(direct, plain, allowInsert = false))
        val old = change()
        assertSame(old, stations.refine(old, plain, allowInsert = false, firstLeg = 2))
        val active = stations.refine(old, plain, allowInsert = false, firstLeg = 1)
        assertEquals(50, active.getLegs(1).walk.durationS)
        assertEquals(old.getLegs(0), active.getLegs(0))
        assertEquals(old.legsCount, active.legsCount)
    }

    @Test
    fun useKnownEntranceAndRetainTimeAtFirstPlatform() = runBlocking {
        val square = WalkPoint.newBuilder().setName("Station square").setPos(point(0))
        val input =
            trip(
                "access",
                walk(140, 100, WalkKind.WALK_KIND_ACCESS) {
                    setFrom(square).setTo(quay("1").end())
                },
                departure(quay("1"), 0),
            )
        val output = stations.refine(input, plain)
        assertEquals(59, output.walkS)
        assertEquals(T + 240 - 59, output.dep)
        assertEquals(60, output.getLegs(0).walk.slackS)
        assertEquals(output.arr - output.dep, output.durationS)
        assertEquals(point(0), decodePath(output.getLegs(0).walk.geometry).first())
        val section = requireNotNull(model.stationSection(output.getLegs(0).walk))
        assertEquals("Station square", (section.from as StationPoint.Coordinate).label)
        assertEquals(StationPoint.Platform("1", rail), section.to)
    }

    @Test
    fun aPinOverAnIndoorPathWithoutAFloorIsNotAStationEntrance() = runBlocking {
        fun from(level: Float?) =
            trip(
                "access",
                walk(140, 100, WalkKind.WALK_KIND_ACCESS) {
                    setFrom(WalkPoint.newBuilder().setName("Inside").setPos(point(9))).setTo(quay("1").end())
                    if (level != null) {
                        setGeometry(encodePath(listOf(point(9), point(10))))
                        addLevels(Floor.newBuilder().setLevel(level))
                        addLevels(Floor.newBuilder().setLevel(0f))
                    }
                },
                departure(quay("1"), 0),
            )
        val unknown = from(null)
        assertSame(unknown, stations.refine(unknown, plain))
        val absent = from(8f)
        assertSame(absent, stations.refine(absent, plain))
        val known = from(0f)
        assertNotSame(known, stations.refine(known, plain))
    }

    @Test
    fun lastWalkAffectsJourneyArrivalButUnmappedExitStaysAsPlanned() = runBlocking {
        val end = WalkPoint.newBuilder().setName("Square").setPos(point(0))
        val old =
            trip(
                "egress",
                arrival(quay("1")),
                walk(300, 120, WalkKind.WALK_KIND_EGRESS) {
                    setFrom(quay("1").end()).setTo(end)
                },
            )
        val output = stations.refine(old, plain)
        assertNotEquals(old.arr, output.arr)
        assertEquals(T + 300 + output.walkS, output.arr)
        assertEquals(point(0), decodePath(output.getLegs(1).walk.geometry).last())
        val far =
            old.toBuilder()
                .setLegs(
                    1,
                    walk(300, 120, WalkKind.WALK_KIND_EGRESS) {
                        setFrom(quay("1").end()).setTo(end.setPos(coord(46.949, 7.441)))
                    },
                )
                .build()
        assertSame(far, stations.refine(far, plain))
    }

    private val outside = coord(46.9475, 7.4391)

    /**
     * One complete street instruction reaches the known station entrance. The engine's original final stretch from
     * there to platform 1 is 70 s.
     */
    private fun street(incoming: Boolean, at: Coord = point(0), floor: Float = 0f): Journey {
        val platform = quay("1")
        val building = WalkPoint.newBuilder().setName("Museum").setPos(outside)
        val vertices = listOf(outside, at, point(10)).let { if (incoming) it else it.reversed() }
        val street =
            WalkStep.newBuilder()
                .setText("Walk 110 m along Main Street")
                .setName("Main Street")
                .setDurS(90)
                .setDistM(110)
                .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
        val original =
            WalkStep.newBuilder()
                .setText("Old platform route")
                .setDurS(70)
                .setDistM(93)
                .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
        val leg =
            walk(
                if (incoming) 80 else 300,
                160,
                if (incoming) WalkKind.WALK_KIND_ACCESS else WalkKind.WALK_KIND_EGRESS,
            ) {
                setFrom(if (incoming) building else platform.end())
                setTo(if (incoming) platform.end() else building)
                setDistanceM(203).setGeometry(encodePath(vertices)).setStepFree(true)
                setNetwork(Range.newBuilder().setFrom(0).setTo(2))
                addAllLevels(listOf(0f, floor, 0f).map { Floor.newBuilder().setLevel(it).build() })
                addSteps((if (incoming) street else original).setFrom(0).setTo(1))
                addSteps((if (incoming) original else street).setFrom(1).setTo(2))
                addCovered(Covered.newBuilder().setFrom(0).setTo(2).setKind(CoverKind.COVER_KIND_PASSAGE))
                val door = WalkDoor.newBuilder().setAddr("Main Street 3").setPos(outside)
                if (incoming) setStartDoor(door) else setDoor(door)
            }
        return if (incoming) trip("access", leg, departure(platform, 0)) else trip("egress", arrival(platform), leg)
    }

    @Test
    fun entrancePreservesStreetDoorAndRoofWithStableIndices() = runBlocking {
        val result = stations.refine(street(true), plain)
        val w = result.getLegs(0).walk
        assertEquals(90 + 59, w.durationS)
        assertEquals(110 + 61, w.distanceM)
        assertEquals(T + 240, w.arr)
        assertEquals(T + 240 - w.durationS, result.dep)
        val path = decodePath(w.geometry)
        assertEquals(outside, path[0])
        assertEquals(point(0), path[1])
        assertEquals(point(10), path.last())
        assertEquals(path.size, w.levelsCount)
        assertEquals("Main Street 3", w.startDoor.addr)
        assertEquals("Walk 110 m along Main Street", w.getSteps(0).text)
        assertEquals("Take the stairs down to the underpass", w.getSteps(1).text)
        assertEquals(1, w.getSteps(1).from)
        assertEquals(1, w.getCovered(0).to)
        assertEquals(
            StationSection(rail, StationPoint.Entrance("Station square"), StationPoint.Platform("1", rail)),
            model.stationSection(w),
        )
        assertSame(result, stations.refine(result, plain))
    }

    @Test
    fun exitPreservesFinalDestinationAndRebasesRoofAndInstructions() = runBlocking {
        val result = stations.refine(street(false), plain)
        val w = result.getLegs(1).walk
        val path = decodePath(w.geometry)
        assertTrue(path.size > 3)
        assertEquals(point(10), path.first())
        assertEquals(point(0), path[path.lastIndex - 1])
        assertEquals(outside, path.last())
        assertEquals("Main Street 3", w.door.addr)
        assertEquals(path.lastIndex - 1, w.getCovered(0).from)
        assertEquals(path.lastIndex, w.getCovered(0).to)
        assertEquals(path.lastIndex, w.network.to)
        assertEquals(path.lastIndex, w.stepsList.last().to)
        assertEquals("Main Street", w.stepsList.last().name)
        assertFalse(w.stepsList.any { it.text == "Old platform route" })
        assertEquals(T + 300 + w.durationS, result.arr)
        assertEquals(
            StationSection(rail, StationPoint.Platform("1", rail), StationPoint.Entrance("Station square")),
            model.stationSection(w),
        )
        assertSame(result, stations.refine(result, plain))
    }

    @Test
    fun neverSpliceAcrossUnmappedDistanceOrAnotherFloor() = runBlocking {
        for (input in listOf(street(true, floor = -1f), street(false, at = point(4)))) {
            assertSame(input, stations.refine(input, plain))
            assertNull(model.stationSection(input.legsList.first { it.hasWalk() }.walk))
        }
    }

    @Test
    fun stepFreeWalkDoesNotOpenStairOnlySection() {
        val bay = quay("A", bus)
        val base =
            Walk.newBuilder()
                .setKind(WalkKind.WALK_KIND_ACCESS)
                .setDep(T)
                .setDistanceM(40)
                .setDurationS(35)
                .setFrom(WalkPoint.newBuilder().setName("Underpass").setPos(point(4)))
                .setTo(bay.end())
                .setGeometry(encodePath(listOf(point(4), point(1))))
                .setNetwork(Range.newBuilder().setFrom(0).setTo(1))
                .addLevels(Floor.newBuilder().setLevel(-1f))
                .addLevels(Floor.newBuilder().setLevel(0f))
        assertNotNull(model.stationSection(base.clone().setStepFree(false).build()))
        assertNull(model.stationSection(base.clone().setStepFree(true).build()))
    }

    @Test
    fun invalidGraphsMissingAssetsAndCancelledJobs() = runBlocking {
        val original = change()
        for (loader in
            listOf<suspend (String) -> Station3D.Model?>(
                { null },
                { throw IOException() },
                { model.copy(levels = emptyList()).open() },
                { model.copy(levels = model.levels.filterNot { it.id < 0.0 }).open() },
                { model.copy(key = "other").open() },
            )) assertSame(original, StationTransfers(keys, load = loader).refine(original, plain))
        assertThrows(CancellationException::class.java) {
            runBlocking { StationTransfers(keys) { throw CancellationException() }.refine(original, plain) }
        }
        Unit
    }

    @Test
    fun noPlatformNoGraphAndSamePlatformPreserveOriginal() = runBlocking {
        for (input in listOf(change(b = quay("–")), change(b = quay("3")), change(b = quay("99")))) {
            assertSame(input, stations.refine(input, plain))
        }
        val direct = trip("street", walk(10, 120, WalkKind.WALK_KIND_DIRECT))
        assertSame(direct, stations.refine(direct, plain))
    }

    @Test
    fun closuresUseTheLocalTravelDayAndRoutingSettings() {
        val x = stepFree.toBuilder().setEscalators(false).setWalkSpeed(1f).setWheelchair(true).build()
        val p = x.stationPrefs(Instant.parse("2026-12-08T23:30:00Z").epochSecond.toInt())
        assertEquals("2026-12-09", p.day)
        assertEquals(3.6, p.walkKmh, .001)
        assertTrue(p.stepFree && p.fewerStairs && p.noEscalators && p.wheelchair)
        val defaults = plain.stationPrefs(T)
        assertFalse(defaults.stepFree || defaults.fewerStairs || defaults.noEscalators || defaults.wheelchair)
        assertEquals(4.7, defaults.walkKmh, .0001)
        val avoid = plain.toBuilder().setStairs(Stairs.STAIRS_AVOID).setWalkSpeed(1.111f).build().stationPrefs(T)
        assertTrue(avoid.fewerStairs)
        assertFalse(avoid.stepFree || avoid.noEscalators)
        assertEquals(4.0, avoid.walkKmh, .0001)
        val wheelchair = plain.toBuilder().setWheelchair(true).setWalkSpeed(1.306f).build().stationPrefs(T)
        assertTrue(wheelchair.stepFree && wheelchair.fewerStairs && wheelchair.noEscalators)
        assertEquals(4.7, wheelchair.walkKmh, .0001)
        assertEquals(40, walkLimit(100.5, 200.0, change = true, marginS = 60))
        assertEquals(100, walkLimit(100.5, 200.0, change = false, marginS = 60))
        assertNull(walkLimit(100.5, 200.0, change = false, marginS = 60, finalWalk = true))
    }

    @Test
    fun geometryRoundTripPreservesRepeatedPointsAndSignedDeltas() {
        val vertices =
            listOf(coord(46.951, 7.44), point(3), point(4), point(4), coord(-42.0, 172.03), coord(20.0, -166.0))
        assertEquals(vertices, decodePath(encodePath(vertices)))
    }

    @Test
    fun unmodelledWalksSkipNeedlessRulesAndAvoidDuplicateUicLookups() = runBlocking {
        suspend fun count(block: suspend () -> Unit): Map<String, Int> {
            val counts = mutableMapOf<String, Int>()
            val previous = checkNotNull(Rules.forTests)
            Rules.forTests = { question ->
                val obj = JSONObject(question)
                val crate = obj.keys().next()
                val action = obj.optJSONObject(crate)?.keys()?.next() ?: "call"
                counts.merge("$crate.$action", 1, Int::plus)
                counts.merge("crate:$crate", 1, Int::plus)
                previous(question)
            }
            try {
                block()
            } finally {
                Rules.forTests = previous
            }
            return counts
        }
        val q1 = quay("4", "9999999").toBuilder().clearPos().build()
        val q2 = quay("5", "9999999").toBuilder().clearPos().build()
        val unmodelled =
            trip(
                "u",
                arrival(q1),
                walk(300, 60) {
                    setFrom(WalkPoint.newBuilder().setName("Stop").setQuay(q1).setPos(point(7)))
                        .setTo(WalkPoint.newBuilder().setName("Stop").setQuay(q2).setPos(point(10)))
                },
                departure(q2),
            )
        var loads = 0
        val withKeys = count {
            assertSame(
                unmodelled,
                StationTransfers(keys) {
                        loads++
                        model
                    }
                    .refine(unmodelled, plain),
            )
        }
        assertEquals(0, loads)
        assertEquals(0, withKeys["crate:preferences"] ?: 0)
        assertEquals(0, withKeys["station.transfer"] ?: 0)
        assertEquals(2, withKeys["identity.uic"] ?: 0)
        assertEquals(1, withKeys["timeline.moved"] ?: 0)

        val empty = count { assertSame(unmodelled, StationTransfers(emptyMap()) { model }.refine(unmodelled, plain)) }
        assertEquals(0, empty["crate:preferences"] ?: 0)
        assertEquals(0, empty["station.transfer"] ?: 0)
        assertEquals(0, empty["identity.uic"] ?: 0)
        assertEquals(1, empty["timeline.moved"] ?: 0)

        val mixed = change(a = quay("3", rail), b = quay("9", "9999999"))
        val mixedCounts = count {
            StationTransfers(keys) {
                    loads++
                    model
                }
                .refine(mixed, plain)
        }
        assertEquals(1, loads)
        assertEquals(1, mixedCounts["crate:preferences"] ?: 0)
        assertEquals(1, mixedCounts["station.transfer"] ?: 0)
        assertEquals(2, mixedCounts["identity.uic"] ?: 0)
    }
}
